import Darwin
import Foundation
import Security

// Who is asking. The socket peer is always PasswordPie's own command-line tool, which any program can start, so the app
// looks further itself, from the kernel: the tool's working folder (the project), and its parents up to launchd, each with
// its executable, start time and code signature. Nothing in a request is taken for any of this. See docs/AGENTS.md,
// "Who is asking".

/// One process of the chain, as the activity log keeps it.
public struct AgentProcess: Codable, Equatable, Sendable {
    public var pid: Int32
    /// Microseconds since 1970. With the pid, it names this process and not a later one that got the same pid.
    public var startTime: UInt64
    public var path: String
    /// What the agent is called: a known agent's name, the script an interpreter runs, or the executable's name.
    public var name: String
    /// Signing team and identifier, when the code signature is valid. A platform binary has an identifier and no team.
    public var team: String?
    public var identifier: String?
    /// The organisation named in the signing certificate ("Anthropic PBC"), or "Apple" for a platform binary.
    public var signer: String?
    /// For a program that runs another program's code (`node`, `python3`, `osascript`): the executable's own name. Its
    /// signature says who built the interpreter, not what it runs, so it is never shown or counted as the agent's.
    public var interpreter: String?
    /// An interpreter's main script, every link followed. Nil when the app could not tell what the interpreter runs: a
    /// word before the script that is not on the short list of options that load no code, a variable in its
    /// environment that loads code, no script, one named by a relative path, or a file that is not there.
    public var script: String?
    /// On the list of known agent hosts (`AgentHosts`). An interpreter is one only through its script.
    public var isKnownHost: Bool

    /// `isKnownHost` left out: worked out from the signing identifier and the executable's name, which never makes an
    /// interpreter one.
    public init(
        pid: Int32, startTime: UInt64, path: String, name: String, team: String? = nil, identifier: String? = nil, signer: String? = nil,
        interpreter: String? = nil, script: String? = nil, isKnownHost: Bool? = nil
    ) {
        self.pid = pid
        self.startTime = startTime
        self.path = path
        self.name = name
        self.team = team
        self.identifier = identifier
        self.signer = signer
        self.interpreter = interpreter
        self.script = script
        self.isKnownHost = isKnownHost ?? (interpreter == nil && AgentHosts.knownProgram(team: team, identifier: identifier, path: path) != nil)
    }

    public var isSigned: Bool { identifier != nil && (team != nil || signer == "Apple") }

    /// "signed by Anthropic PBC"; "not signed: /usr/local/bin/mytool" when the app cannot tell one program from another;
    /// for an interpreter "runs on node: /opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js", never the
    /// interpreter's own signature.
    public var signatureText: String {
        if let interpreter { return script.map { "runs on \(interpreter): \($0)" } ?? "runs on \(interpreter), script not known" }
        if isSigned, let signer { return "signed by \(signer)" }
        if isSigned, let team { return "signed by team \(team)" }
        return "not signed: \(path)"
    }

    /// What a standing permission binds to: the signing team and identifier, or the executable path when unsigned; for
    /// an interpreter, that and its script's path, so another script on the same interpreter is another agent. Not the
    /// script's content: an agent's own update keeps its permissions.
    public var identity: String {
        let program: String
        if isSigned, let identifier { program = "\(team ?? "apple"):\(identifier)" } else { program = "path:\(path)" }
        guard interpreter != nil else { return program }
        return "\(program) script:\(script ?? "")"
    }

    /// Whether a permission that outlives the agent session can be bound to this program: a known agent host, or a
    /// program with a valid signature of its own (Developer ID, App Store or Apple's). An unsigned or ad hoc signed
    /// program is one path among many, and an interpreter's signature is not its script's.
    public var holdsLongGrants: Bool { isKnownHost || (isSigned && interpreter == nil) }
}

public struct AgentCaller: Equatable, Sendable {
    /// The `passwordpie` process on the other end of the socket.
    public var cli: AgentProcess
    /// Its parents, nearest first, up to launchd.
    public var chain: [AgentProcess]
    /// The agent: the nearest known agent host in the chain, else the first that is not a shell, terminal or launcher.
    public var agent: AgentProcess?
    /// What one prompt at a time, the rate limit and session-long permissions count by: the agent process (pid and start
    /// time), or when no known agent host is in the chain, the tool's POSIX session.
    public var sessionKey: String
    /// The tool's working folder, read from the kernel.
    public var cwd: String
    /// The nearest folder above `cwd` (or `cwd` itself) holding `.git`, else `cwd`.
    public var project: String

    /// The terminal app the chain passes through, if any.
    public var terminal: AgentProcess?
    /// The tool's environment, read from the kernel: every name, and a SHA-256 of the value of each variable a standing
    /// permission is bound to (`PATH`, the proxy variables…). The command inherits it. No value is kept. Nil when it
    /// could not be read: no standing permission is used then.
    public var environment: AgentEnvironment?

    public init(
        cli: AgentProcess, chain: [AgentProcess], agent: AgentProcess?, terminal: AgentProcess? = nil, sessionKey: String, cwd: String,
        project: String, environment: AgentEnvironment? = .ordinary
    ) {
        self.cli = cli
        self.chain = chain
        self.agent = agent
        self.terminal = terminal
        self.sessionKey = sessionKey
        self.cwd = cwd
        self.project = project
        self.environment = environment
    }

    /// The agent's name; with no agent in the chain, "A command in Terminal" (or "A program").
    public var agentName: String {
        if let agent { return agent.name }
        if let terminal { return "A command in \(terminal.name)" }
        return "A program"
    }

    public var signatureText: String { agent?.signatureText ?? "no agent found" }

    /// Whether a standing permission longer than the session may be offered to this caller, and used by it. Without an
    /// agent it could not be bound to one; see `AgentProcess.holdsLongGrants`.
    public var holdsLongGrants: Bool { agent?.holdsLongGrants ?? false }
}

/// Agent programs the app knows by name, and what is not an agent (shells, terminals, multiplexers).
public enum AgentHosts {
    /// Signing identifier → name.
    public static let byIdentifier: [String: String] = [
        "com.anthropic.claude-code": "Claude Code",
        "com.anthropic.claudefordesktop": "Claude",
        "com.openai.codex": "Codex",
        "com.openai.chat": "ChatGPT",
        "com.todesktop.230313mzl4w4u92": "Grok Build",
        "com.exafunction.windsurf": "Windsurf",
        "dev.zed.Zed": "Zed",
        "com.google.antigravity": "Antigravity",
        "com.google.antigravity-ide": "Antigravity",
    ]

    /// Executable (or script) name → name. For agents that run unsigned, or on an interpreter.
    public static let byName: [String: String] = [
        "claude": "Claude Code",
        "codex": "Codex",
        "grok": "Grok Build",
        "grok-build": "Grok Build",
        "cursor-agent": "Grok Build",
        "cursor": "Grok Build",
        "gemini": "Gemini CLI",
        "agy": "Antigravity",
        "antigravity": "Antigravity",
        "aider": "Aider",
        "goose": "Goose",
        "opencode": "opencode",
        "amp": "Amp",
        "droid": "Droid",
        "copilot": "GitHub Copilot CLI",
        "qwen": "Qwen Code",
        "crush": "Crush",
        "openhands": "OpenHands",
    ]

    /// Programs that run another program's code, by family ("python3.12" is "python"). An agent on one is told by its
    /// script; the interpreter's own path and signature are the same for everything that runs on it.
    public static let interpreters = [
        "node", "bun", "deno", "python", "pypy", "ruby", "perl", "php", "lua", "osascript", "tclsh", "rscript", "java", "swift-frontend", "swift",
    ]

    /// The options an interpreter may be started with and still be told by its script: they load no code and take no
    /// value. Anything else before the script (a preload, inline code, a module, an option not listed) and the app does
    /// not say what the interpreter runs.
    static let harmlessOptions: [String: Set<String>] = [
        "node": ["--no-warnings", "--no-deprecation", "--trace-warnings", "--trace-deprecation", "--enable-source-maps"],
        "bun": ["--smol", "--bun"],
        "python": ["-u", "-B", "-E", "-s", "-S", "-I", "-O", "-OO", "-q", "-P"],
        "ruby": ["-w", "--yjit", "--jit"],
        "perl": ["-w", "-W", "-X", "-t", "-T"],
    ]

    /// Options that take a number, written `--name=123`. As two words the interpreter itself does not read the second
    /// as the option's value, so neither does the app.
    static let harmlessNumberOptions: [String: Set<String>] = [
        "node": ["--max-old-space-size", "--max-semi-space-size"],
    ]

    /// Variables that make an interpreter load other code beside its script. An interpreter started with one is not told
    /// by its script.
    static let interpreterVariables: Set<String> = [
        "NODE_OPTIONS", "NODE_PATH", "BUN_OPTIONS",
        "PYTHONSTARTUP", "PYTHONPATH", "PYTHONHOME", "PYTHONINSPECT", "PYTHONUSERBASE",
        "RUBYOPT", "RUBYLIB", "PERL5OPT", "PERL5LIB", "PERLLIB", "PERL5DB",
        "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS",
    ]

    /// Not agents: they only pass a command on.
    public static let passThrough: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "elvish", "xonsh", "pwsh",
        "login", "sudo", "env", "nohup", "time", "timeout", "caffeinate", "tmux", "screen", "script", "sshd",
        "make", "xargs", "npx", "npm", "pnpm", "yarn", "uv", "uvx", "direnv", "mise", "asdf",
    ]

    /// Terminal apps, by signing identifier. Reaching one without passing an agent means the owner typed the command.
    public static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "io.alacritty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.raphaelamorim.rio",
        "com.stablyai.orca", "orca-terminal-host",
    ]

    /// What a terminal is called when its executable's name is not it ("A command in Orca").
    static let terminalNames: [String: String] = ["com.stablyai.orca": "Orca", "orca-terminal-host": "Orca"]

    /// X.AI Corporation Apple Developer Team ID (signs Grok Build's `agent-host` binary).
    private static let xaiTeamID = "5Y6N3AJ54S"

    /// The known agent's name for a program that is not an interpreter: by its signing identifier, team + binary
    /// convention (e.g. X.AI's versioned `agent-host` binary), else by its executable's name.
    public static func knownProgram(team: String? = nil, identifier: String?, path: String) -> String? {
        if let identifier, let name = byIdentifier[identifier] { return name }
        let executable = (path as NSString).lastPathComponent.lowercased()
        if team == xaiTeamID, (identifier?.hasPrefix("agent-host") == true || executable == "agent-host") {
            return "Grok Build"
        }
        return byName[executable]
    }

    /// The known agent's name for a process of the chain, if any. An interpreter is one only when the app could tell
    /// its script (`AgentProcess.script`) and the script is named for a known agent, as typed or where its link leads:
    /// the npm packages' entry points are named for the tool (@openai/codex/bin/codex.js, gemini-cli/bundle/gemini.js).
    public static func knownName(_ process: AgentProcess, typedScript: String?) -> String? {
        guard process.interpreter != nil else { return knownProgram(team: process.team, identifier: process.identifier, path: process.path) }
        guard let script = process.script else { return nil }
        return typedScript.flatMap { byName[scriptName($0)] } ?? byName[scriptName(script)]
    }

    /// "python3.12" → "python", "python3-intel64" → "python"; nil for a name that only starts like an interpreter's
    /// ("rubymine", "swift-build").
    static func interpreterFamily(_ name: String) -> String? {
        let lower = name.lowercased()
        return interpreters.first { family in
            guard lower.hasPrefix(family) else { return false }
            guard let next = lower.dropFirst(family.count).first else { return true }
            return next.isNumber || next == "."
        }
    }

    /// The interpreter family of a program: by its executable's name, or by the last part of its signing identifier
    /// ("org.python.python", "com.apple.osascript", "node"), so a copy of a signed interpreter under another name is
    /// still one.
    public static func interpreterFamily(path: String, identifier: String?) -> String? {
        if let family = interpreterFamily((path as NSString).lastPathComponent) { return family }
        return identifier.flatMap { $0.split(separator: ".").last }.flatMap { interpreterFamily(String($0)) }
    }

    /// The script an interpreter's command line names: its first word that is not an option, when every word before it
    /// is on the short lists above. Nil otherwise.
    public static func scriptArgument(family: String, arguments: [String]) -> String? {
        let flags = harmlessOptions[family] ?? []
        let numbers = harmlessNumberOptions[family] ?? []
        for argument in arguments.dropFirst() {
            guard argument.hasPrefix("-") else { return argument.isEmpty ? nil : argument }
            if flags.contains(argument) { continue }
            guard let equals = argument.firstIndex(of: "="), numbers.contains(String(argument[..<equals])) else { return nil }
            let value = argument[argument.index(after: equals)...]
            guard !value.isEmpty, value.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        }
        return nil
    }

    /// True for a variable that makes an interpreter load other code beside its script.
    public static func loadsCodeIntoInterpreter(_ name: String) -> Bool {
        interpreterVariables.contains(name) || name.hasPrefix("DYLD_") || name.hasPrefix("LD_") || name.hasPrefix("LUA_INIT")
    }

    /// "/opt/homebrew/bin/codex" → "codex", "gemini.js" → "gemini".
    static func scriptName(_ path: String) -> String {
        var name = (path as NSString).lastPathComponent.lowercased()
        for suffix in [".js", ".mjs", ".cjs", ".py", ".ts"] where name.hasSuffix(suffix) { name = String(name.dropLast(suffix.count)) }
        return name
    }

    /// A terminal (by its signature), or a shell, multiplexer or launcher by its name, wherever it is installed and
    /// whoever signed it: Homebrew's `fish` and `tmux` are not Apple's. A package manager that is a script
    /// (`node …/bin/npm`) counts by the script's name. Being passed over gains a program nothing: a request with no
    /// agent, or with an agent that is not signed, gets no more than "this agent session".
    public static func isPassThrough(_ process: AgentProcess, typedScript: String? = nil) -> Bool {
        if process.pid <= 1 { return true }
        if let identifier = process.identifier, terminals.contains(identifier) { return true }
        let name = (process.path as NSString).lastPathComponent.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if passThrough.contains(name) { return true }
        return process.interpreter != nil && typedScript.map { passThrough.contains(scriptName($0)) } ?? false
    }
}

/// Reads the facts the walk needs about one process, from the kernel. A protocol so tests can stand in a table.
public protocol ProcessFacts: Sendable {
    func info(_ pid: Int32) -> ProcessRecord?
    func workingDirectory(_ pid: Int32) -> String?
    func arguments(_ pid: Int32) -> [String]
    func sessionID(_ pid: Int32) -> Int32?
    func signature(_ pid: Int32) -> (team: String?, identifier: String?, signer: String?)
    /// The process's environment as it started: every name, and a SHA-256 of each value a standing permission is bound
    /// to. Never a value. Nil when it could not be read.
    func environment(_ pid: Int32) -> AgentEnvironment?
    /// The names of the variables in the process's environment as it started. Names only, never values. Nil when they
    /// could not be read; empty for a program of Apple's, whose environment the kernel keeps to itself.
    func environmentNames(_ pid: Int32) -> [String]?
    /// `path` with every link followed, or nil when nothing is there. For the script an interpreter runs.
    func canonicalPath(_ path: String) -> String?
}

public extension ProcessFacts {
    /// Not read: no standing permission is used, and no interpreter is told by its script (fail closed).
    func environment(_ pid: Int32) -> AgentEnvironment? { nil }
    func environmentNames(_ pid: Int32) -> [String]? { environment(pid)?.names }

    func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

public struct ProcessRecord: Equatable, Sendable {
    public var pid: Int32
    public var parent: Int32
    public var startTime: UInt64
    public var path: String

    public init(pid: Int32, parent: Int32, startTime: UInt64, path: String) {
        self.pid = pid
        self.parent = parent
        self.startTime = startTime
        self.path = path
    }
}

public enum CallerInspector {
    /// The caller behind the `passwordpie` process `pid`. Nil when the process is gone.
    public static func identify(pid: Int32, facts: ProcessFacts = LiveProcessFacts.shared) -> AgentCaller? {
        guard let cliRecord = facts.info(pid) else { return nil }
        let cli = process(cliRecord, facts: facts, arguments: []).entry
        var chain: [AgentProcess] = []
        var agent: AgentProcess?
        var firstOther: AgentProcess?
        var child = cliRecord
        var seen: Set<Int32> = [pid]
        while child.pid > 1, chain.count < 64 {
            let parentPID = child.parent
            guard parentPID > 0, !seen.contains(parentPID), let parent = facts.info(parentPID) else { break }
            // A parent starts before its child. One that did not is a later process that got the exited parent's pid.
            guard parent.startTime <= child.startTime else { break }
            seen.insert(parentPID)
            let arguments = facts.arguments(parentPID)
            var (entry, typedScript) = process(parent, facts: facts, arguments: arguments)
            if agent == nil, let known = AgentHosts.knownName(entry, typedScript: typedScript) {
                entry.name = known
                agent = entry
            } else if firstOther == nil, !AgentHosts.isPassThrough(entry, typedScript: typedScript) {
                firstOther = entry
            }
            chain.append(entry)
            child = parent
        }
        let cwd = facts.workingDirectory(pid) ?? "/"
        let sessionKey: String
        if let agent {
            sessionKey = "agent:\(agent.pid):\(agent.startTime)"
        } else {
            let sid = facts.sessionID(pid) ?? pid
            let leaderStart = facts.info(sid)?.startTime ?? 0
            sessionKey = "session:\(sid):\(leaderStart)"
        }
        // No agent in between: said as such. The terminal is not taken for the agent, nor its signature lent to the
        // request, since an agent can start a command in a terminal window (`open -a Terminal x.command`).
        let terminal = chain.first { $0.identifier.map(AgentHosts.terminals.contains) ?? false }
        return AgentCaller(
            cli: cli, chain: chain, agent: agent ?? firstOther, terminal: terminal, sessionKey: sessionKey, cwd: cwd, project: project(for: cwd),
            environment: facts.environment(pid)
        )
    }

    /// The nearest folder at or above `cwd` that holds `.git` (a folder, or a worktree's file), else `cwd`.
    public static func project(for cwd: String) -> String {
        var folder = URL(fileURLWithPath: cwd).standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder.path }
            let up = folder.deletingLastPathComponent()
            if up.path == folder.path { return cwd }
            folder = up
        }
    }

    /// One process of the chain, and for an interpreter whose script the app could tell, the script as its command
    /// line spells it.
    private static func process(_ record: ProcessRecord, facts: ProcessFacts, arguments: [String]) -> (entry: AgentProcess, typedScript: String?) {
        let signature = facts.signature(record.pid)
        let executable = (record.path as NSString).lastPathComponent
        var entry = AgentProcess(
            pid: record.pid,
            startTime: record.startTime,
            path: record.path,
            name: executable,
            team: signature.team,
            identifier: signature.identifier,
            signer: signature.signer,
            isKnownHost: false
        )
        var typedScript: String?
        if let family = AgentHosts.interpreterFamily(path: record.path, identifier: signature.identifier) {
            entry.interpreter = executable
            // What it runs is its script only when nothing else was loaded with it: no option that is not on the short
            // list, and no variable of its own that loads code. An environment that cannot be read counts as one, and
            // so does one that reads as empty: the kernel hands out no environment for Apple's own programs
            // (`/usr/bin/perl`, `/usr/bin/osascript`), and a real one is never empty (the loader's own strings follow it).
            if let typed = AgentHosts.scriptArgument(family: family, arguments: arguments),
               let names = facts.environmentNames(record.pid), !names.isEmpty, !names.contains(where: AgentHosts.loadsCodeIntoInterpreter) {
                typedScript = typed
                entry.name = "\(executable) \((typed as NSString).lastPathComponent)"
                // A relative path is not followed: the interpreter's working folder now need not be the one it started in.
                if typed.hasPrefix("/") { entry.script = facts.canonicalPath(typed) }
            }
        }
        entry.isKnownHost = AgentHosts.knownName(entry, typedScript: typedScript) != nil
        if let shown = signature.identifier.flatMap({ AgentHosts.terminalNames[$0] }) { entry.name = shown }
        return (entry, typedScript)
    }
}

/// The kernel's answers, for processes of this user.
public final class LiveProcessFacts: ProcessFacts, @unchecked Sendable {
    public static let shared = LiveProcessFacts()

    private let lock = NSLock()
    /// Signatures by pid and start time: checking one costs milliseconds, and a request walks a dozen processes.
    private var signatures: [String: (String?, String?, String?)] = [:]

    /// From `sysctl` rather than `proc_pidinfo`, which refuses processes of other users (the root `login` between a
    /// terminal and its shell), so the walk would stop there.
    public func info(_ pid: Int32) -> ProcessRecord? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let start = info.kp_proc.p_un.__p_starttime
        return ProcessRecord(
            pid: pid,
            parent: info.kp_eproc.e_ppid,
            startTime: UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec),
            path: path
        )
    }

    public func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// The process's arguments (`KERN_PROCARGS2`), the first eight. Used only to tell what an interpreter runs; never logged.
    public func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        let count = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // The executable path, then padding NULs, then argv.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        while index < size, arguments.count < Int(count), arguments.count < 8 {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    /// The process's environment (`KERN_PROCARGS2`, after the arguments), to the end of the buffer: an empty entry does
    /// not end it, so nothing can be hidden behind one. A bound variable's value is hashed as read and every value is
    /// dropped; the buffer is wiped. Nil when the kernel does not answer.
    public func environment(_ pid: Int32) -> AgentEnvironment? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        return Self.environment(procargs: buffer, size: size)
    }

    /// The entries after the executable path and the arguments in a `KERN_PROCARGS2` buffer. What follows the
    /// environment (the loader's own `key=value` strings) is read too: the names are only compared with lists.
    static func environment(procargs buffer: [UInt8], size: Int) -> AgentEnvironment {
        let count = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var skipped = 0
        while index < size, skipped < Int(count) {
            while index < size, buffer[index] != 0 { index += 1 }
            index += 1
            skipped += 1
        }
        var environment = AgentEnvironment()
        while index < size {
            if buffer[index] == 0 {
                index += 1
                continue
            }
            let start = index
            while index < size, buffer[index] != 0, buffer[index] != UInt8(ascii: "=") { index += 1 }
            let name = String(decoding: buffer[start..<index], as: UTF8.self)
            // The value is what follows the first `=`; an entry without one has none.
            let valueStart = index < size && buffer[index] == UInt8(ascii: "=") ? index + 1 : index
            while index < size, buffer[index] != 0 { index += 1 }
            environment.add(name: name, value: buffer[valueStart..<index])
        }
        return environment
    }

    public func sessionID(_ pid: Int32) -> Int32? {
        let sid = getsid(pid)
        return sid > 0 ? sid : nil
    }

    public func signature(_ pid: Int32) -> (team: String?, identifier: String?, signer: String?) {
        guard let record = info(pid) else { return (nil, nil, nil) }
        let key = "\(pid):\(record.startTime)"
        lock.lock()
        if let cached = signatures[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let read = CodeSignature.read(pid: pid)
        // Still the same process: otherwise the signature read may belong to a later one.
        guard info(pid)?.startTime == record.startTime else { return (nil, nil, nil) }
        lock.lock()
        if signatures.count > 512 { signatures.removeAll() }
        signatures[key] = read
        lock.unlock()
        return read
    }
}

public enum CodeSignature {
    /// Team, identifier and signer of a running process, when its signature is valid; nils otherwise.
    public static func read(pid: Int32) -> (team: String?, identifier: String?, signer: String?) {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        // Anchored to Apple: Developer ID, App Store or Apple's own. A self-signed certificate can name any team and
        // organisation, so it counts as not signed.
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple or anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return (nil, nil, nil) }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return (nil, nil, nil) }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [String: Any] else { return (nil, nil, nil) }
        let identifier = details[kSecCodeInfoIdentifier as String] as? String
        let team = details[kSecCodeInfoTeamIdentifier as String] as? String
        // Ad hoc signatures have no certificates: they say nothing about who made the program.
        guard let certificates = details[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certificates.first else {
            return (nil, nil, nil)
        }
        // Read from disk: bound to the running code by its code directory hash, as the bridge's peer check does.
        guard let cdhash = details[kSecCodeInfoUnique as String] as? Data, !cdhash.isEmpty else { return (nil, nil, nil) }
        let hex = cdhash.map { String(format: "%02x", $0) }.joined()
        var bound: SecRequirement?
        guard SecRequirementCreateWithString("cdhash H\"\(hex)\"" as CFString, [], &bound) == errSecSuccess,
              SecCodeCheckValidity(code, [], bound) == errSecSuccess else { return (nil, nil, nil) }
        let summary = SecCertificateCopySubjectSummary(leaf) as String? ?? ""
        return (team, identifier, signerName(summary, team: team))
    }

    /// "Developer ID Application: Anthropic PBC (Q6L2SF6YDW)" → "Anthropic PBC"; Apple's own → "Apple".
    public static func signerName(_ summary: String, team: String?) -> String? {
        if team == nil, summary.contains("Software Signing") || summary.contains("Apple") { return "Apple" }
        var name = summary
        if let colon = name.range(of: ": ") { name = String(name[colon.upperBound...]) }
        if let open = name.range(of: " (", options: .backwards), name.hasSuffix(")") { name = String(name[..<open.lowerBound]) }
        return name.isEmpty ? team : name
    }
}
