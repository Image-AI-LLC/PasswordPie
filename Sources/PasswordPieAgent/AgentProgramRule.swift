import CryptoKit
import Darwin
import Foundation

// The program rule of a standing permission (docs/AGENTS.md, "Standing permissions"): a grant names what the command
// runs, not "whatever the agent runs next".
//
// - The program is the resolved first word. A launcher this file reads (a shell, an interpreter, `env`, `xcrun`, `make`,
//   a package manager's `run`, `npx`, `uv run`) is bound with what it runs.
// - A script whose content is bound (SHA-256) may be given other arguments: the project's own scripts, and the script a
//   shell or an interpreter runs. Everything else is bound with its arguments too, so a program this file does not know
//   (`tsx -e …`, `git -c alias.x=!sh …`) is granted for exactly that command and nothing else.
// - Every program file outside the system's protected folders is bound by its identity on disk (device, inode, size,
//   change time): replacing or editing it asks again.
// - Inline code, launchers that run other code in ways read nowhere here, and commands started with variables that
//   make programs load other code never get a standing permission: they ask every time.
// - The values of the variables that decide which programs and settings a command finds (PATH, the proxy and
//   certificate variables, git's, every plain line of an `.env.pp`…) are bound too, as SHA-256: the same command started
//   with another PATH asks again. HOME must be the owner's home folder.

/// What the app read of the tool's environment, from the kernel: every name, and a SHA-256 of the value of each variable
/// a standing permission is bound to (`AgentProgramRule.bindsValue`). No value is kept.
public struct AgentEnvironment: Equatable, Sendable {
    /// Every name in the block, as often as it appears.
    public var names: [String]
    /// SHA-256 (hex) of the value of each bound variable, by name.
    public var digests: [String: String]
    /// The bound variables that are in the block more than once: which value a program takes is its own choice, so a
    /// command started that way asks every time.
    public var repeated: [String]

    public init(names: [String] = [], digests: [String: String] = [:], repeated: [String] = []) {
        self.names = names
        self.digests = digests
        self.repeated = repeated
    }

    /// From the entries of an environment block, in its order.
    public init(entries: [(name: String, value: String)]) {
        self.init()
        for entry in entries { add(name: entry.name, value: Array(entry.value.utf8)) }
    }

    public init(_ variables: [String: String]) {
        self.init(entries: variables.keys.sorted().map { ($0, variables[$0] ?? "") })
    }

    /// One entry of the block. The value's bytes are hashed as they are and not kept.
    public mutating func add(name: String, value: some Sequence<UInt8>) {
        names.append(name)
        guard AgentProgramRule.bindsValue(name) else { return }
        if digests[name] != nil {
            if !repeated.contains(name) { repeated.append(name) }
            return
        }
        digests[name] = Self.digest(bytes: value)
    }

    /// SHA-256 of a value, in hex: what a binding keeps of it.
    public static func digest(_ value: String) -> String { digest(bytes: value.utf8) }

    static func digest(bytes: some Sequence<UInt8>) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }

    /// An environment with nothing of note: the owner's home folder and the system's PATH. What a caller made without
    /// one has (tests); the app always passes what it read from the kernel.
    public static var ordinary: AgentEnvironment {
        AgentEnvironment(["HOME": AgentProgramRule.home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
    }
}

/// What a binding covers and what it does not, in words for the approval window.
public struct AgentProgramScope: Codable, Equatable, Sendable {
    /// What must stay the same, one after the other: "npm", "the content of package.json", "the value of PATH".
    public var bound: [String]
    public var notBound: String

    public init(bound: [String], notBound: String) {
        self.bound = bound
        self.notBound = notBound
    }

    /// "A standing permission is bound to npm, the content of package.json, npm's settings files, the arguments and the
    /// value of PATH. Not bound: the scripts package.json runs, and their files."
    public var text: String {
        let list = bound.count > 1 ? bound.dropLast().joined(separator: ", ") + " and " + (bound.last ?? "") : bound.first ?? ""
        return "A standing permission is bound to \(list). Not bound: \(notBound)."
    }
}

/// What a standing permission binds a command to. Two commands are the same program when `key` is equal.
public struct AgentProgramBinding: Codable, Equatable, Sendable {
    /// The resolved path of the first word (symbolic links followed).
    public var program: String
    /// What the launchers in the chain run, and the arguments when they are bound: each adds its part.
    public var targets: [String]
    /// What is bound of each file, by resolved path: "sha256:<hex>" for a script's content, "file:<dev>:<inode>:<size>:
    /// <change time>" for a program's identity on disk.
    public var contents: [String: String]
    /// How the owner sees it: "Scripts/release-direct.sh", "xcrun notarytool", "npm run deploy".
    public var display: String
    /// SHA-256 of the value of each bound variable the command inherits (`AgentEnvironment.digests`), by name. Nil in a
    /// grant made before values were bound, which then covers nothing.
    public var environment: [String: String]?
    /// The same for each plain line of the command's `.env.pp` files.
    public var added: [String: String]?
    /// What is bound and what is not, for the approval window.
    public var scope: AgentProgramScope?

    public init(
        program: String, targets: [String] = [], contents: [String: String] = [:], display: String, environment: [String: String]? = nil,
        added: [String: String]? = nil, scope: AgentProgramScope? = nil
    ) {
        self.program = program
        self.targets = targets
        self.contents = contents
        self.display = display
        self.environment = environment
        self.added = added
        self.scope = scope
    }

    /// What has to be equal for a grant to cover a command: the program, what it runs, the files' contents and the
    /// variables' values. The display text and the scope's words are not part of it. Each part is written with its
    /// length, so no argument or name can be read as another part.
    public var key: String {
        func list(_ items: [String]) -> String { "\(items.count)[" + items.map { "\($0.utf8.count):\($0)" }.joined() + "]" }
        func pairs(_ map: [String: String]?) -> String {
            guard let map else { return "-" }
            return list(map.keys.sorted().flatMap { [$0, map[$0] ?? ""] })
        }
        return list([program]) + list(targets) + pairs(contents) + pairs(environment) + pairs(added)
    }
}

public enum AgentProgramVerdict: Equatable, Sendable {
    /// The command can be covered by a standing permission bound to this.
    case bound(AgentProgramBinding)
    /// It asks every time. The reason is shown under the window's lasting-choice button.
    case asksEveryTime(String)
}

public enum AgentProgramRule {
    /// Shells: `sh script` is bound to the script; `sh -c` is inline code.
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "mksh", "fish", "tcsh", "csh", "yash"]
    /// Interpreters read here: the first argument must be the script (or `-m module` for Python).
    static let interpreters: Set<String> = ["python", "ruby", "perl", "node", "php", "lua", "osascript", "rscript", "tclsh"]
    /// Launchers and programs that run other code in ways this file does not read: they ask every time rather than guess.
    static let unknownLaunchers: Set<String> = [
        "xargs", "sudo", "doas", "nohup", "nice", "time", "timeout", "gtimeout", "caffeinate", "script", "arch", "exec",
        "command", "builtin", "open", "watch", "entr", "parallel", "find", "busybox", "java", "javaw", "jshell", "dotnet",
        "go", "cargo", "swift", "swiftc", "deno", "pwsh", "nu", "elvish", "xonsh", "awk", "gawk", "mawk", "nawk",
        "expect", "wish", "tmux", "screen", "ssh", "launchctl", "su", "login", "pnpx", "julia", "irb", "r", "lldb", "gdb",
        "brew", "pipx", "gradle", "mvn", "rake", "bundle", "poetry", "pipenv", "hatch", "pdm", "rye", "pixi", "conda",
        "mamba", "tox", "nox", "just", "task", "direnv", "mise", "asdf", "devbox", "nix", "nix-shell", "docker",
        "podman", "kubectl",
    ]
    /// Variables that make a program load other code. A command started with one set never gets a standing permission:
    /// a granted script would run whatever the variable points at, with the secret in its environment.
    public static let codeLoadingVariables: Set<String> = [
        "BASH_ENV", "ENV", "ZDOTDIR", "SHELLOPTS", "BASHOPTS", "PS4", "PROMPT_COMMAND",
        "NODE_OPTIONS", "NODE_PATH", "BUN_OPTIONS",
        "PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "PYTHONINSPECT", "PYTHONUSERBASE", "PYTHONEXECUTABLE",
        "PERL5OPT", "PERL5LIB", "PERLLIB", "PERL5DB", "RUBYOPT", "RUBYLIB",
        "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS",
        "DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT", "MAKEFLAGS", "MFLAGS", "MAKEFILES", "GNUMAKEFLAGS",
        "PHPRC", "PHP_INI_SCAN_DIR",
        // They name a program git, ssh or zsh runs, or settings git reads before the repository's own.
        "PROMPT4", "GIT_SSH_COMMAND", "GIT_SSH", "GIT_CONFIG_COUNT", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_PARAMETERS",
        "GIT_EXEC_PATH", "GIT_ASKPASS", "SSH_ASKPASS",
    ]
    /// Set to nothing, these turn the program they name off, and agent hosts start their commands that way
    /// (`GIT_ASKPASS=`): only then are they not refused. The empty value is bound like any other.
    static let harmlessWhenEmpty: Set<String> = ["GIT_ASKPASS", "SSH_ASKPASS"]
    /// Variables whose value is bound (as SHA-256) when they are set: they decide which programs a command finds, where
    /// it reads its settings, and which servers and certificates it trusts. With every `GIT_` variable and every name
    /// ending in `_BASE_URL` or containing `_ENDPOINT` (`bindsValue`).
    static let valueBoundVariables: Set<String> = [
        "PATH", "HOME", "SHELL", "XDG_CONFIG_HOME", "TMPDIR", "VIRTUAL_ENV",
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
        "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS", "CURL_CA_BUNDLE", "REQUESTS_CA_BUNDLE", "NODE_TLS_REJECT_UNAUTHORIZED",
        "SSH_ASKPASS",
    ]
    /// Shell options that change nothing about which code runs, by the name `-o` takes and by letter.
    static let harmlessShellOptions: Set<String> = ["errexit", "nounset", "pipefail", "xtrace", "noglob", "noclobber", "verbose"]
    static let harmlessShellLetters: Set<Character> = ["e", "u", "x", "f", "v"]
    /// The shells whose `-o` takes an option's name. fish's takes a file and csh has none.
    static let shellsWithNamedOptions: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "mksh", "yash"]
    /// Folders macOS protects (System Integrity Protection): a program there is not bound by its identity on disk.
    static let systemFolders = ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/System/"]
    /// Folders of a project that hold other people's code: a script there is bound with its arguments.
    static let dependencyFolders: Set<String> = ["node_modules", ".venv", "venv", "vendor", "Pods", ".tox", "site-packages", "__pypackages__"]
    /// Package managers' settings that can change what `run` runs.
    static let packageManagerSettings = [".npmrc", ".yarnrc", ".yarnrc.yml", ".pnpmfile.cjs", "bunfig.toml"]
    /// Apple's tools found by xcrun that are given different arguments each time (a release's file): bound by name.
    static let xcrunTools: Set<String> = ["notarytool", "stapler", "altool"]

    /// True for a variable that makes programs load other code.
    public static func isCodeLoading(_ name: String) -> Bool {
        if codeLoadingVariables.contains(name) { return true }
        let lower = name.lowercased()
        return name.hasPrefix("DYLD_") || name.hasPrefix("LD_") || name.hasPrefix("BASH_FUNC_") || lower.hasPrefix("npm_config_")
            || name.hasPrefix("YARN_") || name.hasPrefix("LUA_INIT") || name.hasPrefix("GIT_CONFIG_KEY_") || name.hasPrefix("GIT_CONFIG_VALUE_")
    }

    /// True for a variable whose value a standing permission is bound to. Only a name of letters, digits and `_`: no
    /// program reads another under these names.
    public static func bindsValue(_ name: String) -> Bool {
        guard AgentEnvFile.isVariableName(name) else { return false }
        if valueBoundVariables.contains(name) || name.hasPrefix("GIT_") { return true }
        let upper = name.uppercased()
        return upper.hasSuffix("_BASE_URL") || upper.contains("_ENDPOINT")
    }

    /// The owner's home folder as the system's user database has it, whatever HOME says.
    public static let home: String = {
        guard let entry = getpwuid(getuid()), let folder = entry.pointee.pw_dir else { return NSHomeDirectory() }
        return String(cString: folder)
    }()

    /// A variable that makes programs load other code, as it is set: `GIT_ASKPASS=` names no program.
    static func refuses(_ name: String, digest: String?) -> Bool {
        isCodeLoading(name) && !(harmlessWhenEmpty.contains(name) && digest == AgentEnvironment.digest(""))
    }

    /// The binding for a `use` request, or why it asks every time.
    /// - `program`: the tool's resolved first word; `argv`: the command as typed.
    /// - `cwd`: the tool's working folder read from the kernel; `project`: its project.
    /// - `environment`: the tool's own environment, read from the kernel; nil when it could not be read.
    /// - `added`: what the tool sets in the command's environment besides the secrets (an `.env.pp`'s plain lines), each
    ///   name with the SHA-256 of its value; nil when the request did not say.
    /// - `home`: the owner's home folder.
    public static func bind(
        program: String?, argv: [String], cwd: String, project: String, environment: AgentEnvironment?, added: [String: String]?,
        home: String = AgentProgramRule.home
    ) -> AgentProgramVerdict {
        guard let environment, let added, added.keys.allSatisfy(AgentEnvFile.isVariableName) else {
            return .asksEveryTime("The command's environment could not be read.")
        }
        if let variable = environment.repeated.first {
            return .asksEveryTime("\(variable) is set twice in the command's environment.")
        }
        let refused = environment.names.first { refuses($0, digest: environment.digests[$0]) } ?? added.keys.sorted().first { refuses($0, digest: added[$0]) }
        if let refused { return .asksEveryTime("Started with \(refused) set, which makes programs load other code.") }
        if added["PATH"] != nil { return .asksEveryTime("The command's PATH is set by its .env.pp.") }
        // Shells, git, npm and the rest read their settings from HOME: elsewhere, a granted command runs another's.
        if added["HOME"] != nil { return .asksEveryTime("The command's HOME is set by its .env.pp.") }
        guard environment.digests["HOME"] == AgentEnvironment.digest(home) else {
            return .asksEveryTime("The command's HOME is not your home folder, where programs read their settings.")
        }
        guard let program, program.hasPrefix("/"), let first = argv.first, !first.isEmpty else {
            return .asksEveryTime("There is no command to bind it to.")
        }
        // The tool found `program` from the first word; it must be that word's program, read again here.
        let typedName = (first as NSString).lastPathComponent
        if first.contains("/") {
            guard realPath(absolute(first, cwd: cwd)) == realPath(program) else { return .asksEveryTime("The command's program could not be checked.") }
        } else {
            guard (program as NSString).lastPathComponent == first else { return .asksEveryTime("The command's program could not be checked.") }
        }
        guard let resolved = realPath(program), isRegularFile(resolved) else { return .asksEveryTime("The command's program could not be read.") }
        let context = Context(cwd: realPath(cwd) ?? cwd, project: realPath(project) ?? project, home: home)
        let verdict = context.bind(path: resolved, typed: absolute(program, cwd: cwd), typedName: typedName, arguments: Array(argv.dropFirst()), depth: 0)
        guard case .bound(var binding) = verdict else { return verdict }
        binding.environment = environment.digests
        binding.added = added
        if let variables = variablesText(inherited: environment.digests, added: added) { binding.scope?.bound.append(variables) }
        return .bound(binding)
    }

    /// A name as the window's line may show it: one word of ordinary file-name characters. Any other name (a space, a
    /// bracket, a colon…) is said in general words, so that no file or tool name can read as part of the sentence.
    static func word(_ name: String, or general: String) -> String {
        let ordinary = name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._/~+@-".unicodeScalars.contains(scalar))
        }
        return !name.isEmpty && name.count <= 120 && ordinary ? name : general
    }

    /// "the value of PATH", "the values of PATH and 3 more variables": HOME is not counted, it is always the same.
    static func variablesText(inherited: [String: String], added: [String: String]) -> String? {
        let others = Set(inherited.keys).union(added.keys).subtracting(["PATH", "HOME"]).count
        let more = others == 1 ? "1 more variable" : "\(others) more variables"
        if inherited["PATH"] != nil { return others == 0 ? "the value of PATH" : "the values of PATH and \(more)" }
        return others == 0 ? nil : others == 1 ? "the value of 1 variable" : "the values of \(others) variables"
    }

    /// "python3.12" → "python", "python3-intel64" → "python", "tsx" → "node", "-zsh" → "zsh".
    static func family(_ name: String) -> String {
        var lower = name.lowercased()
        while lower.hasPrefix("-") { lower.removeFirst() }
        if ["tsx", "ts-node", "esno", "esr"].contains(lower) { return "node" }
        for base in ["python", "pypy", "ruby", "perl", "node", "php", "lua"] where lower.hasPrefix(base) {
            return base == "pypy" ? "python" : base
        }
        return lower
    }

    static func absolute(_ path: String, cwd: String) -> String {
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: cwd).appendingPathComponent(path)
        return url.standardizedFileURL.path
    }

    /// The path with every symbolic link followed, or nil when it does not exist.
    static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// SHA-256 of a file's bytes, read in pieces. Nil when it cannot be read.
    public static func sha256(ofFile path: String) -> String? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0 { return nil }
            if count == 0 { break }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A file's identity on disk: device, inode, size and change time. Editing or replacing it changes one of them, and
    /// the change time cannot be set back.
    static func identity(ofFile path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return "file:\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
    }

    private struct Context {
        var cwd: String
        var project: String
        var home: String

        func inProject(_ path: String) -> Bool { path.hasPrefix(project == "/" ? "/" : project + "/") }

        /// The project's own script (`#!` first), not one in a folder of other people's code. A compiled program in the
        /// project is not one: its arguments are bound.
        func isProjectScript(_ path: String) -> Bool {
            guard inProject(path) else { return false }
            guard !path.dropFirst(project.count + 1).split(separator: "/").dropLast().contains(where: { dependencyFolders.contains(String($0)) }) else {
                return false
            }
            guard let handle = FileHandle(forReadingAtPath: path) else { return false }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: 2)) == Data("#!".utf8)
        }

        /// "Scripts/a.sh" inside the project, "~/bin/x" in the home folder, else the path.
        func shown(_ path: String) -> String {
            if inProject(path) { return String(path.dropFirst(project.count + 1)) }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        }

        /// A file the command runs, resolved against the working folder, with its content bound.
        func script(_ word: String) -> (path: String, hash: String)? {
            guard let path = realPath(absolute(word, cwd: cwd)), isRegularFile(path), let hash = sha256(ofFile: path) else { return nil }
            return (path, "sha256:" + hash)
        }

        /// The program at `path` (resolved; `typed` before links were followed) run with `arguments`. `typedName` is the
        /// first word as typed, so a link named `deploy` to `/bin/sh` is read as `sh`.
        func bind(path: String, typed: String, typedName: String, arguments: [String], depth: Int) -> AgentProgramVerdict {
            guard depth < 4 else { return .asksEveryTime("The command starts too many launchers to follow.") }
            let names = [family((path as NSString).lastPathComponent), family(typedName)]
            func any(_ set: Set<String>) -> String? { names.first(where: set.contains) }
            var binding = AgentProgramBinding(program: path, display: shown(path))
            // A virtual environment's `python` is a link to the shared one: which link was run is bound too.
            if typed != path { binding.targets.append("typed:" + typed) }
            if inProject(path) {
                guard let hash = sha256(ofFile: path) else { return .asksEveryTime("The command's program could not be read.") }
                binding.contents[path] = "sha256:" + hash
            } else if !systemFolders.contains(where: path.hasPrefix) {
                guard let identity = identity(ofFile: path) else { return .asksEveryTime("The command's program could not be read.") }
                binding.contents[path] = identity
            }
            if let shell = any(shells) { return self.shell(shell, binding, arguments) }
            if let interpreter = any(interpreters) { return self.interpreter(interpreter, binding, arguments) }
            if names.contains("env") { return env(binding, arguments, depth: depth) }
            if names.contains("xcrun") { return xcrun(binding, arguments, depth: depth) }
            if names.contains("make") || names.contains("gmake") { return make(binding, arguments) }
            if let manager = names.first(where: { ["npm", "pnpm", "yarn", "bun"].contains($0) }) { return packageScript(manager, binding, arguments) }
            if names.contains("npx") || names.contains("bunx") || names.contains("uvx") { return npx(binding, arguments) }
            if names.contains("uv") { return uv(binding, arguments, depth: depth) }
            if let unknown = any(unknownLaunchers) {
                return .asksEveryTime("\(unknown) runs other programs in ways PasswordPie does not read.")
            }
            // The project's own script may be given other arguments: its content is bound. Anything else is bound with
            // its arguments, so it covers that command and nothing else.
            if isProjectScript(path) {
                return .bound(scoped(binding, bound: [content(path)], notBound: "its arguments and the files it runs"))
            }
            return .bound(scoped(withArguments(binding, arguments), bound: ["this exact command", binding.contents[path] == nil ? "the program's path" : "the program's file"], notBound: "the files it reads or runs"))
        }

        /// "the content of Scripts/a.sh", for the window's line.
        private func content(_ path: String) -> String { "the content of " + AgentProgramRule.word(shown(path), or: "that file") }

        /// Says what `binding` covers and what it leaves out. The variables are added to `bound` at the end.
        private func scoped(_ binding: AgentProgramBinding, bound: [String], notBound: String) -> AgentProgramBinding {
            var next = binding
            next.scope = AgentProgramScope(bound: bound, notBound: notBound)
            return next
        }

        private static let inline = "Inline code asks every time."

        private func withArguments(_ binding: AgentProgramBinding, _ arguments: [String]) -> AgentProgramBinding {
            var next = binding
            next.targets.append("arguments:" + arguments.joined(separator: "\u{0}"))
            if !arguments.isEmpty { next.display += " " + arguments.joined(separator: " ") }
            return next
        }

        /// Adds what a launcher runs to `binding`.
        private func adding(_ binding: AgentProgramBinding, target: String, display: String, file: (path: String, hash: String)? = nil) -> AgentProgramBinding {
            var next = binding
            next.targets.append(target)
            if let file { next.contents[file.path] = file.hash }
            next.display = display
            return next
        }

        private func shell(_ name: String, _ binding: AgentProgramBinding, _ arguments: [String]) -> AgentProgramVerdict {
            let harmlessLong: Set<String> = ["--norc", "--noprofile", "--posix", "--no-config", "--private", "--noediting"]
            // fish's letters are its own: -N is --no-config and -P is --private; its -f and -o take a value.
            let harmlessLetters: Set<Character> = name == "fish" ? ["N", "P"] : harmlessShellLetters
            var options: Set<String> = []
            var index = 0
            while index < arguments.count {
                let argument = arguments[index]
                if argument == "--" { index += 1; break }
                if argument == "-" { return .asksEveryTime(Self.inline) }
                guard argument.count > 1, argument.hasPrefix("-") || argument.hasPrefix("+") else { break }
                if argument.hasPrefix("--") {
                    if argument == "--command" || argument.hasPrefix("--command=") || argument.hasPrefix("--init-command") { return .asksEveryTime(Self.inline) }
                    guard harmlessLong.contains(argument) else { return .asksEveryTime("\(name) \(argument) is not read by PasswordPie.") }
                    options.insert(argument)
                    index += 1
                    continue
                }
                let sign = argument.prefix(1)
                let letters = Array(argument.dropFirst())
                if letters.contains("c") || letters.contains("C") || letters.contains("s") { return .asksEveryTime(Self.inline) }
                if letters.contains("i") { return .asksEveryTime("An interactive shell asks every time.") }
                // A login shell runs the owner's profile files first, which are not bound.
                if letters.contains("l") { return .asksEveryTime("A login shell asks every time.") }
                for (offset, letter) in letters.enumerated() {
                    if letter == "o", shellsWithNamedOptions.contains(name) {
                        // `-o pipefail`, `-eo pipefail`: the option's name is the next word, and it is read. By name a
                        // shell can be made a login or interactive one, or one that reads its code from standard input.
                        guard offset == letters.count - 1, index + 1 < arguments.count else {
                            return .asksEveryTime("\(name) \(argument) is not read by PasswordPie.")
                        }
                        let option = arguments[index + 1]
                        guard harmlessShellOptions.contains(option) else {
                            return .asksEveryTime("\(name) \(sign)o \(option) is not a shell option PasswordPie reads.")
                        }
                        options.insert("\(sign)o \(option)")
                        index += 1
                        continue
                    }
                    // Any other letter may take the next word for itself in one shell or another, and the script would
                    // then be a different word than the one read here.
                    guard harmlessLetters.contains(letter) else { return .asksEveryTime("\(name) \(sign)\(letter) is not read by PasswordPie.") }
                    options.insert("\(sign)\(letter)")
                }
                index += 1
            }
            guard index < arguments.count else { return .asksEveryTime(Self.inline) }
            guard let file = script(arguments[index]) else { return .asksEveryTime("The script \(arguments[index]) could not be read.") }
            var bound = adding(binding, target: file.path, display: "\(name) \(shown(file.path))", file: file)
            // The options are part of the command: `sh -e a.sh` is not `sh a.sh`.
            bound.targets.append("options:" + options.sorted().joined(separator: "\u{0}"))
            return .bound(scoped(bound, bound: [name, "its options", content(file.path)], notBound: "the script's arguments and the files it runs"))
        }

        private func interpreter(_ name: String, _ binding: AgentProgramBinding, _ arguments: [String]) -> AgentProgramVerdict {
            let inlineFlags: [String: Set<String>] = [
                "python": ["-c"], "ruby": ["-e"], "perl": ["-e", "-E"], "node": ["-e", "--eval", "-p", "--print"], "php": ["-r"],
                "lua": ["-e"], "osascript": ["-e"], "rscript": ["-e"], "tclsh": [],
            ]
            // Flags that change nothing about which code runs.
            let harmless: [String: Set<String>] = [
                "python": ["-u", "-B", "-I", "-E", "-s", "-S", "-O", "-OO", "-q"], "node": ["--no-warnings", "--enable-source-maps"],
                "ruby": ["-w", "-W"], "perl": ["-w", "-W", "-T"],
            ]
            let shownName = (binding.program as NSString).lastPathComponent
            var index = 0
            while index < arguments.count {
                let argument = arguments[index]
                guard argument.hasPrefix("-") else { break }
                if argument == "-" || (inlineFlags[name] ?? []).contains(where: { argument == $0 || (argument.hasPrefix($0) && $0.count == 2 && !argument.hasPrefix("--")) }) {
                    return .asksEveryTime(Self.inline)
                }
                if name == "python", argument == "-m", index + 1 < arguments.count {
                    // Only a module that is a file in the working folder can be bound by its content; one found in the
                    // interpreter's packages can be swapped without a trace here.
                    let module = arguments[index + 1]
                    guard !module.contains("."), let file = script(module + ".py") else {
                        return .asksEveryTime("python -m \(module) runs a module PasswordPie cannot bind by its content.")
                    }
                    let bound = adding(binding, target: "-m \(module)", display: "\(shownName) -m \(module)", file: file)
                    return .bound(scoped(bound, bound: [AgentProgramRule.word(shownName, or: "the interpreter"), content(file.path)], notBound: "its arguments and the files it imports or runs"))
                }
                guard (harmless[name] ?? []).contains(argument) else { return .asksEveryTime("\(name) \(argument) is not read by PasswordPie.") }
                index += 1
            }
            guard index < arguments.count else { return .asksEveryTime(Self.inline) }
            guard let file = script(arguments[index]) else { return .asksEveryTime("The script \(arguments[index]) could not be read.") }
            var bound = adding(binding, target: file.path, display: "\(shownName) \(shown(file.path))", file: file)
            // A script from other people's code (node_modules…) is bound with its arguments, as an unknown program is.
            if inProject(file.path), !isProjectScript(file.path) {
                bound = withArguments(bound, Array(arguments.dropFirst(index + 1)))
                return .bound(scoped(bound, bound: [AgentProgramRule.word(shownName, or: "the interpreter"), content(file.path), "its arguments"], notBound: "the files it imports or runs"))
            }
            return .bound(scoped(bound, bound: [AgentProgramRule.word(shownName, or: "the interpreter"), content(file.path)], notBound: "its arguments and the files it imports or runs"))
        }

        /// The rest of the command after `env` or `uv run`, from its first word. A bare name would be looked up later on a
        /// PATH this file does not see, so only a path is read.
        private func next(_ binding: AgentProgramBinding, launcher: String, bound launcherBound: [String], rest: [String], depth: Int) -> AgentProgramVerdict {
            guard let word = rest.first, !word.isEmpty else { return .asksEveryTime("There is no command to bind it to.") }
            guard word.contains("/") else { return .asksEveryTime("\(launcher) \(word) finds \(word) on a PATH PasswordPie does not read.") }
            let typed = absolute(word, cwd: cwd)
            guard let path = realPath(typed), isRegularFile(path) else { return .asksEveryTime("\(word) could not be read.") }
            let inner = bind(path: path, typed: typed, typedName: (word as NSString).lastPathComponent, arguments: Array(rest.dropFirst()), depth: depth + 1)
            guard case .bound(let found) = inner else { return inner }
            var combined = binding
            combined.targets.append(found.program)
            combined.targets += found.targets
            combined.contents.merge(found.contents) { $1 }
            combined.display = "\(launcher) \(found.display)"
            // The launcher comes first in the line, with what of it is in the key; the inner command's words are its own.
            combined.scope = found.scope.map { AgentProgramScope(bound: launcherBound + $0.bound, notBound: $0.notBound) }
            return .bound(combined)
        }

        private func env(_ binding: AgentProgramBinding, _ arguments: [String], depth: Int) -> AgentProgramVerdict {
            var index = 0
            while index < arguments.count {
                let argument = arguments[index]
                if argument == "-i" || argument == "-" || argument == "--ignore-environment" || argument == "-v" { index += 1; continue }
                if argument == "-u" { index += 2; continue }
                if argument.hasPrefix("--unset=") { index += 1; continue }
                if argument.hasPrefix("-") { return .asksEveryTime("env \(argument) is not read by PasswordPie.") }
                if let equals = argument.firstIndex(of: "="), equals != argument.startIndex {
                    let name = String(argument[..<equals])
                    if name == "PATH" || isCodeLoading(name) { return .asksEveryTime("env sets \(name), which changes what runs.") }
                    if name == "HOME", argument[argument.index(after: equals)...] != home {
                        return .asksEveryTime("env sets HOME to a folder that is not your home folder, where programs read their settings.")
                    }
                    index += 1
                    continue
                }
                break
            }
            // The variables env sets are part of the command.
            var bound = binding
            bound.targets.append("env:" + arguments.prefix(index).joined(separator: "\u{0}"))
            return next(bound, launcher: "env", bound: ["env", "its options and the variables it sets"], rest: Array(arguments.dropFirst(index)), depth: depth)
        }

        private func xcrun(_ binding: AgentProgramBinding, _ arguments: [String], depth: Int) -> AgentProgramVerdict {
            var index = 0
            var sdk: String?
            while index < arguments.count {
                let argument = arguments[index]
                if ["--sdk", "-sdk"].contains(argument), index + 1 < arguments.count {
                    // An SDK by name is Apple's; one by path can be anyone's.
                    guard !arguments[index + 1].contains("/") else { return .asksEveryTime("xcrun --sdk with a path asks every time.") }
                    sdk = arguments[index + 1]
                    index += 2
                    continue
                }
                if ["-l", "--log", "-v", "--verbose", "-n", "--no-cache", "-r", "--run"].contains(argument) { index += 1; continue }
                if argument.hasPrefix("-") { return .asksEveryTime("xcrun \(argument) is not read by PasswordPie.") }
                break
            }
            guard index < arguments.count else { return .asksEveryTime("There is no command to bind it to.") }
            let tool = arguments[index]
            guard !tool.contains("/") else { return next(binding, launcher: "xcrun", bound: ["xcrun"], rest: Array(arguments.dropFirst(index)), depth: depth) }
            let family = AgentProgramRule.family(tool)
            if shells.contains(family) || interpreters.contains(family) || unknownLaunchers.contains(family) {
                return .asksEveryTime("xcrun \(tool) runs other code in ways PasswordPie does not read.")
            }
            let bound = adding(binding, target: "tool:\(tool) sdk:\(sdk ?? "")", display: "xcrun \(tool)")
            let named = AgentProgramRule.word(tool, or: "").isEmpty ? "the tool's name" : "the tool's name (\(tool))"
            // Apple's release tools take a different file each time; any other tool is bound with its arguments.
            if xcrunTools.contains(tool) {
                return .bound(scoped(bound, bound: ["xcrun", named], notBound: "its arguments and the files they name"))
            }
            return .bound(scoped(withArguments(bound, Array(arguments.dropFirst(index + 1))), bound: ["xcrun", named, "its arguments"], notBound: "the files it reads or runs"))
        }

        private func make(_ binding: AgentProgramBinding, _ arguments: [String]) -> AgentProgramVerdict {
            var makefiles: [String] = []
            var targets: [String] = []
            var index = 0
            let harmless: Set<String> = ["-s", "--silent", "-k", "--keep-going", "-B", "--always-make", "-n", "--dry-run", "--no-print-directory", "-w", "-q"]
            while index < arguments.count {
                let argument = arguments[index]
                if argument == "-f" || argument == "--file" || argument == "--makefile" {
                    guard index + 1 < arguments.count else { return .asksEveryTime("make -f names no file.") }
                    makefiles.append(arguments[index + 1])
                    index += 2
                    continue
                }
                if argument == "-j" || argument == "--jobs" {
                    index += (index + 1 < arguments.count && Int(arguments[index + 1]) != nil) ? 2 : 1
                    continue
                }
                if argument.hasPrefix("-j"), Int(argument.dropFirst(2)) != nil { index += 1; continue }
                if harmless.contains(argument) { index += 1; continue }
                if argument.hasPrefix("-") { return .asksEveryTime("make \(argument) is not read by PasswordPie.") }
                if argument.contains("=") { return .asksEveryTime("make with a variable on the command line asks every time.") }
                targets.append(argument)
                index += 1
            }
            var files: [(path: String, hash: String)] = []
            if makefiles.isEmpty {
                guard let file = ["GNUmakefile", "makefile", "Makefile"].lazy.compactMap({ self.script($0) }).first else {
                    return .asksEveryTime("There is no Makefile to bind it to.")
                }
                files = [file]
            } else {
                // Every file given with -f is read.
                for name in makefiles {
                    guard let file = script(name) else { return .asksEveryTime("The makefile \(name) could not be read.") }
                    files.append(file)
                }
            }
            // A makefile that includes another reads a file not bound here: it asks rather than follow includes.
            for file in files {
                let text = (try? String(contentsOfFile: file.path, encoding: .utf8)) ?? ""
                let includes = text.split(whereSeparator: \.isNewline).contains { line in
                    let word = line.drop { $0 == " " || $0 == "\t" }.prefix { !$0.isWhitespace }
                    return ["include", "-include", "sinclude"].contains(String(word))
                }
                if includes { return .asksEveryTime("The makefile includes another file, which PasswordPie does not bind.") }
            }
            var bound = binding
            for file in files {
                bound.targets.append(file.path)
                bound.contents[file.path] = file.hash
            }
            bound.targets.append("targets:" + targets.joined(separator: " "))
            bound.display = "make" + (targets.isEmpty ? "" : " " + targets.joined(separator: " "))
            let names = files.map { AgentProgramRule.word(shown($0.path), or: "") }
            let shownFiles = names.contains("") ? "the content of its makefiles" : "the content of " + names.joined(separator: ", ")
            return .bound(scoped(bound, bound: ["make", shownFiles, "the targets"], notBound: "the files its recipes run"))
        }

        /// The package manager's settings files in the working folder, the project and the home folder, bound present or
        /// absent: creating one later changes the binding.
        private func settings(_ binding: AgentProgramBinding) -> AgentProgramBinding {
            var bound = binding
            for folder in Set([cwd, project, FileManager.default.homeDirectoryForCurrentUser.path]) {
                for name in packageManagerSettings {
                    let path = folder + "/" + name
                    bound.contents[path] = script(path)?.hash ?? "absent"
                }
            }
            return bound
        }

        /// `npm run deploy`, `pnpm run deploy`, `yarn run deploy`, `bun run deploy`: bound to the package's `package.json`
        /// and the package manager's settings, with the arguments after the script's name. `bun run file.ts` and
        /// `bun file.ts` are a script. Other forms ask.
        private func packageScript(_ manager: String, _ binding: AgentProgramBinding, _ arguments: [String]) -> AgentProgramVerdict {
            func bunScript(_ file: (path: String, hash: String), display: String) -> AgentProgramVerdict {
                .bound(scoped(
                    adding(binding, target: file.path, display: display, file: file),
                    bound: ["bun", content(file.path)], notBound: "its arguments and the files it imports or runs"
                ))
            }
            if manager == "bun", let first = arguments.first, !first.hasPrefix("-"), first != "run", let file = script(first) {
                return bunScript(file, display: "bun \(shown(file.path))")
            }
            guard arguments.count >= 2, arguments[0] == "run" || (manager == "npm" && arguments[0] == "run-script") else {
                return .asksEveryTime("Only \(manager) run <script> can be bound to a program.")
            }
            let name = arguments[1]
            guard !name.hasPrefix("-") else { return .asksEveryTime("\(manager) run \(name) is not read by PasswordPie.") }
            if manager == "bun", name.contains("."), let file = script(name) {
                return bunScript(file, display: "bun run \(shown(file.path))")
            }
            guard let package = script("package.json") else { return .asksEveryTime("There is no package.json in the working folder.") }
            let bound = settings(adding(binding, target: "run \(name)", display: "\(manager) run \(name)", file: package))
            return .bound(scoped(
                withArguments(bound, Array(arguments.dropFirst(2))),
                bound: [manager, "the content of package.json", "\(manager)'s settings files", "the arguments"], notBound: "the scripts package.json runs, and their files"
            ))
        }

        /// `npx wrangler deploy`: bound to the package's name and the arguments, as typed.
        private func npx(_ binding: AgentProgramBinding, _ arguments: [String]) -> AgentProgramVerdict {
            let launcher = (binding.program as NSString).lastPathComponent
            var index = 0
            while index < arguments.count, ["-y", "--yes", "--no", "-q", "--quiet"].contains(arguments[index]) { index += 1 }
            guard index < arguments.count else { return .asksEveryTime("There is no command to bind it to.") }
            let package = arguments[index]
            if package.hasPrefix("-") {
                return ["-c", "--call"].contains(package) ? .asksEveryTime(Self.inline) : .asksEveryTime("\(launcher) \(package) is not read by PasswordPie.")
            }
            let bound = settings(adding(binding, target: package, display: "\(launcher) \(package)"))
            return .bound(scoped(
                withArguments(bound, Array(arguments.dropFirst(index + 1))),
                bound: [AgentProgramRule.word(launcher, or: "the launcher"), "the package's name", "its settings files", "the arguments"],
                notBound: "the package's code"
            ))
        }

        private func uv(_ binding: AgentProgramBinding, _ arguments: [String], depth: Int) -> AgentProgramVerdict {
            guard arguments.first == "run", arguments.count >= 2, !arguments[1].hasPrefix("-") else {
                return .asksEveryTime("Only uv run <command> with no options can be bound to a program.")
            }
            let rest = Array(arguments.dropFirst())
            if rest[0].hasSuffix(".py"), let file = script(rest[0]) {
                return .bound(scoped(
                    adding(binding, target: file.path, display: "uv run \(shown(file.path))", file: file),
                    bound: ["uv", content(file.path)], notBound: "its arguments and the files it imports or runs"
                ))
            }
            return next(binding, launcher: "uv run", bound: ["uv"], rest: rest, depth: depth)
        }
    }
}
