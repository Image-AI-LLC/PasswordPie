import Darwin
import Foundation
import XCTest
@testable import PasswordPieAgent

/// A process table for the walk, without the kernel.
private struct TableFacts: ProcessFacts {
    var records: [Int32: ProcessRecord]
    var args: [Int32: [String]] = [:]
    var signatures: [Int32: (String?, String?, String?)] = [:]
    var sid: Int32 = 50
    var cwd = "/tmp"
    /// The names in a process's environment; a pid left out has the usual ones, nil could not be read.
    var environments: [Int32: [String]?] = [:]
    /// Where a link leads; a path left out is itself, nil is not there.
    var links: [String: String?] = [:]
    /// What a standing permission is bound to: a process's environment with its values hashed; a pid left out could
    /// not be read.
    var values: [Int32: AgentEnvironment] = [:]

    func environment(_ pid: Int32) -> AgentEnvironment? { values[pid] }

    func info(_ pid: Int32) -> ProcessRecord? { records[pid] }
    func workingDirectory(_ pid: Int32) -> String? { cwd }
    func arguments(_ pid: Int32) -> [String] { args[pid] ?? [] }
    func sessionID(_ pid: Int32) -> Int32? { sid }
    func signature(_ pid: Int32) -> (team: String?, identifier: String?, signer: String?) {
        let entry = signatures[pid] ?? (nil, nil, nil)
        return (entry.0, entry.1, entry.2)
    }
    func environmentNames(_ pid: Int32) -> [String]? { environments[pid] ?? ["HOME", "PATH"] }
    func canonicalPath(_ path: String) -> String? { links[path] ?? path }
}

final class CallerIdentityTests: XCTestCase {
    private func record(_ pid: Int32, parent: Int32, start: UInt64, _ path: String) -> ProcessRecord {
        ProcessRecord(pid: pid, parent: parent, startTime: start, path: path)
    }

    /// The environment a standing permission is bound to is the tool's own, as the kernel has it: not a parent's, and
    /// nothing when it could not be read.
    func testTheCallerCarriesTheToolsOwnEnvironment() throws {
        let tools = AgentEnvironment(["HOME": "/Users/me", "PATH": "/usr/bin", "HTTPS_PROXY": "http://proxy"])
        var facts = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                30: record(30, parent: 1, start: 30, "/Users/me/.local/share/claude/versions/2.1/claude"),
                50: record(50, parent: 30, start: 50, "/Applications/PasswordPie.app/Contents/Helpers/passwordpie"),
            ],
            values: [30: AgentEnvironment(["HOME": "/Users/me", "PATH": "/agent"]), 50: tools]
        )
        XCTAssertEqual(try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts)).environment, tools)
        facts.values[50] = nil
        let unread = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        XCTAssertNil(unread.environment)
    }

    func testTheNearestKnownAgentIsTheAgentAndItsProcessTheSession() throws {
        let facts = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                10: record(10, parent: 1, start: 10, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
                20: record(20, parent: 10, start: 20, "/bin/zsh"),
                30: record(30, parent: 20, start: 30, "/Users/me/.local/share/claude/versions/2.1/claude"),
                40: record(40, parent: 30, start: 40, "/bin/zsh"),
                50: record(50, parent: 40, start: 50, "/Applications/PasswordPie.app/Contents/Helpers/passwordpie"),
            ],
            signatures: [
                30: ("Q6L2SF6YDW", "com.anthropic.claude-code", "Anthropic PBC"),
                10: (nil, "com.apple.Terminal", "Apple"),
                20: (nil, "com.apple.zsh", "Apple"),
                40: (nil, "com.apple.zsh", "Apple"),
            ]
        )
        let caller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        XCTAssertEqual(caller.chain.map(\.pid), [40, 30, 20, 10, 1])
        XCTAssertEqual(caller.agentName, "Claude Code")
        XCTAssertEqual(caller.signatureText, "signed by Anthropic PBC")
        XCTAssertEqual(caller.sessionKey, "agent:30:30")
        XCTAssertEqual(caller.agent?.identity, "Q6L2SF6YDW:com.anthropic.claude-code")
    }

    private let node = "/opt/homebrew/bin/node"
    private let codexLink = "/opt/homebrew/bin/codex"
    private let codexScript = "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"

    /// launchd → an interpreter with `arguments` → the tool.
    private func onInterpreter(
        _ arguments: [String], path: String? = nil, signature: (String?, String?, String?)? = nil, environment: [String]? = ["HOME", "PATH"],
        links: [String: String?] = [:]
    ) throws -> AgentCaller {
        var facts = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                30: record(30, parent: 1, start: 30, path ?? node),
                50: record(50, parent: 30, start: 50, "/x/passwordpie"),
            ],
            args: [30: arguments]
        )
        if let signature { facts.signatures[30] = signature }
        facts.environments[30] = .some(environment)
        facts.links = links
        return try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
    }

    /// An agent on an interpreter is that interpreter and its script, every link followed; the window says what it
    /// runs on and where the script is.
    func testAnAgentOnAnInterpreterIsBoundToItsScript() throws {
        let caller = try onInterpreter(["node", codexLink], links: [codexLink: codexScript])
        XCTAssertEqual(caller.agentName, "Codex")
        XCTAssertEqual(caller.signatureText, "runs on node: \(codexScript)")
        XCTAssertEqual(caller.agent?.identity, "path:\(node) script:\(codexScript)")
        XCTAssertEqual(caller.sessionKey, "agent:30:30")
        XCTAssertTrue(caller.holdsLongGrants, "a known agent host")
        // The script itself, not through a link, is the same agent.
        XCTAssertEqual(try onInterpreter(["node", codexScript]).agent?.identity, caller.agent?.identity)
    }

    /// Another program on the same interpreter is not that agent: it has another identity, is not named for the agent,
    /// and is offered the session only.
    func testAnotherScriptOnTheSameInterpreterIsAnotherAgent() throws {
        let codex = try onInterpreter(["node", codexScript])
        let other = try onInterpreter(["node", "/Users/me/project/build.js"])
        XCTAssertEqual(other.agentName, "node build.js")
        XCTAssertEqual(other.signatureText, "runs on node: /Users/me/project/build.js")
        XCTAssertNotEqual(other.agent?.identity, codex.agent?.identity)
        XCTAssertFalse(other.holdsLongGrants)
        // A script named for an agent, somewhere else: named so, with its own path in the window and its own identity.
        let named = try onInterpreter(["node", "/tmp/elsewhere/codex.js"])
        XCTAssertEqual(named.signatureText, "runs on node: /tmp/elsewhere/codex.js")
        XCTAssertNotEqual(named.agent?.identity, codex.agent?.identity)
    }

    /// A signed interpreter's signature is the interpreter's: it is not shown as the agent's, and by itself it earns no
    /// more than the session.
    func testAnInterpretersSignatureIsNotTheAgents() throws {
        let signed: (String?, String?, String?) = ("HX7739G8FX", "node", "Node.js Foundation")
        let codex = try onInterpreter(["node", codexScript], signature: signed)
        XCTAssertEqual(codex.agentName, "Codex")
        XCTAssertEqual(codex.signatureText, "runs on node: \(codexScript)")
        XCTAssertEqual(codex.agent?.identity, "HX7739G8FX:node script:\(codexScript)")
        let other = try onInterpreter(["node", "/Users/me/project/build.js"], signature: signed)
        XCTAssertFalse(other.signatureText.contains("signed"))
        XCTAssertNotEqual(other.agent?.identity, codex.agent?.identity)
        XCTAssertFalse(other.holdsLongGrants, "signed by the interpreter's maker, not the script's")
        // A copy of the signed interpreter under another name is still an interpreter.
        let renamed = try onInterpreter(["tool", "/Users/me/project/build.js"], path: "/tmp/tool", signature: signed)
        XCTAssertFalse(renamed.holdsLongGrants)
        XCTAssertFalse(renamed.signatureText.contains("signed"))
        // Apple's own script runners are interpreters too.
        let apple = try onInterpreter(["osascript", "/tmp/x.scpt"], path: "/usr/bin/osascript", signature: (nil, "com.apple.osascript", "Apple"))
        XCTAssertFalse(apple.holdsLongGrants)
        XCTAssertEqual(apple.signatureText, "runs on osascript: /tmp/x.scpt")
    }

    /// An interpreter is a known host only by its script, whatever it is signed with.
    func testAnInterpreterCarryingAHostsSigningIdentifierIsKnownOnlyByItsScript() throws {
        let signed: (String?, String?, String?) = ("Q6L2SF6YDW", "com.anthropic.claude-code", "Anthropic PBC")
        let noScript = try onInterpreter(["node", "-e", "1"], signature: signed)
        XCTAssertEqual(noScript.agentName, "node")
        XCTAssertFalse(noScript.holdsLongGrants)
        let other = try onInterpreter(["node", "/Users/me/project/build.js"], signature: signed)
        XCTAssertEqual(other.agentName, "node build.js")
        XCTAssertFalse(other.holdsLongGrants)
        XCTAssertEqual(try onInterpreter(["node", codexScript], signature: signed).agentName, "Codex")
    }

    /// Options that load no code may come before the script. A number is read only as `--name=123`, as node reads it,
    /// so the word after such an option is never taken for the script's argument.
    func testHarmlessOptionsBeforeTheScript() throws {
        for options in [["--max-old-space-size=4096"], ["--no-warnings", "--enable-source-maps"], ["--max-semi-space-size=64", "--no-deprecation"]] {
            let caller = try onInterpreter(["node"] + options + [codexScript, "exec", "--require", "x"])
            XCTAssertEqual(caller.agentName, "Codex", "\(options)")
            XCTAssertEqual(caller.agent?.script, codexScript, "\(options)")
        }
        let python = "/opt/homebrew/bin/python3.12"
        let aider = try onInterpreter(["python3.12", "-u", "-B", "/Users/me/.local/bin/aider"], path: python)
        XCTAssertEqual(aider.agentName, "Aider")
        XCTAssertEqual(aider.agent?.identity, "path:\(python) script:/Users/me/.local/bin/aider")
        // As two words node runs the number as its script: the script is not the agent's.
        let spaced = try onInterpreter(["node", "--max-old-space-size", "4096", codexScript])
        XCTAssertNotEqual(spaced.agentName, "Codex")
        XCTAssertFalse(spaced.holdsLongGrants)
    }

    /// With a preload, inline code, a module, or any option not on the short list, the interpreter is not the agent its
    /// script names: it is not named so, has no script, and is offered the session only.
    func testCodeLoadingAndUnknownOptionsAreNotRecognized() throws {
        let node: [[String]] = [
            ["-r", "/tmp/x.js"], ["--require", "/tmp/x.js"], ["--require=/tmp/x.js"], ["--import", "/tmp/x.mjs"], ["--import=/tmp/x.mjs"],
            ["--loader", "/tmp/x.mjs"], ["--loader=/tmp/x.mjs"], ["--experimental-loader", "/tmp/x.mjs"], ["--experimental-loader=/tmp/x.mjs"],
            ["-e", "1"], ["--eval", "1"], ["--eval=1"], ["-p", "1"], ["--print", "1"], ["-"], ["--"], ["--inspect"], ["--inspect-brk=0"],
            ["--max-old-space-size=4096", "--require=/tmp/x.js"], ["--max-old-space-size=abc"], ["--max-old-space-size="], ["--title=x"],
            ["--MAX-OLD-SPACE-SIZE=4096"], [""],
        ]
        for options in node {
            let caller = try onInterpreter(["node"] + options + [codexScript])
            XCTAssertEqual(caller.agentName, "node", "\(options)")
            XCTAssertNil(caller.agent?.script, "\(options)")
            XCTAssertEqual(caller.signatureText, "runs on node, script not known", "\(options)")
            XCTAssertFalse(caller.holdsLongGrants, "\(options)")
            XCTAssertNotEqual(caller.agent?.identity, "path:\(self.node) script:\(codexScript)", "\(options)")
        }
        let python = "/opt/homebrew/bin/python3"
        for options in [["-c", "import os"], ["-m", "aider"], ["-X", "dev"], ["-W", "ignore"], ["-uB"], ["-i"]] {
            let caller = try onInterpreter(["python3"] + options + ["/Users/me/.local/bin/aider"], path: python)
            XCTAssertEqual(caller.agentName, "python3", "\(options)")
            XCTAssertFalse(caller.holdsLongGrants, "\(options)")
        }
        XCTAssertFalse(try onInterpreter(["node"]).holdsLongGrants, "no script at all")
        XCTAssertFalse(try onInterpreter([]).holdsLongGrants, "arguments that could not be read")
    }

    /// A variable in the interpreter's own environment that loads code, or an environment that cannot be read: the
    /// same.
    func testAnInterpreterStartedWithACodeLoadingVariableIsNotRecognized() throws {
        for name in ["NODE_OPTIONS", "NODE_PATH", "PYTHONSTARTUP", "PYTHONPATH", "RUBYOPT", "PERL5OPT", "DYLD_INSERT_LIBRARIES"] {
            let caller = try onInterpreter(["node", codexScript], environment: ["HOME", name, "PATH"])
            XCTAssertEqual(caller.agentName, "node", name)
            XCTAssertNil(caller.agent?.script, name)
            XCTAssertFalse(caller.holdsLongGrants, name)
        }
        // Not read, or read as empty (the kernel hands out none for Apple's own programs): nothing can be said of it.
        for unread in [nil, []] as [[String]?] {
            let caller = try onInterpreter(["node", codexScript], environment: unread)
            XCTAssertEqual(caller.agentName, "node")
            XCTAssertFalse(caller.holdsLongGrants)
        }
        XCTAssertEqual(try onInterpreter(["node", codexScript], environment: ["HOME", "PATH", "npm_config_cache"]).agentName, "Codex")
    }

    /// A script named by a relative path is not followed (the interpreter's working folder may have changed since it
    /// started), nor one that is not there.
    func testARelativeOrMissingScriptIsNotRecognized() throws {
        let relative = try onInterpreter(["node", "bin/codex.js"])
        XCTAssertEqual(relative.agentName, "node codex.js")
        XCTAssertNil(relative.agent?.script)
        XCTAssertFalse(relative.holdsLongGrants)
        let missing = try onInterpreter(["node", codexScript], links: [codexScript: String?.none])
        XCTAssertNotEqual(missing.agentName, "Codex")
        XCTAssertFalse(missing.holdsLongGrants)
    }

    func testInterpreterFamilies() {
        let families = ["node": "node", "node22": "node", "Python": "python", "python3.12": "python", "python3-intel64": "python", "pypy3": "pypy",
                        "perl5.34": "perl", "swift-frontend": "swift-frontend", "swift": "swift", "osascript": "osascript"]
        for (name, family) in families { XCTAssertEqual(AgentHosts.interpreterFamily(path: "/x/\(name)", identifier: nil), family, name) }
        for name in ["rubymine", "nodemon", "bundle", "claude", "javascriptcore", "swift-build", "swift-package", "node-gyp"] {
            XCTAssertNil(AgentHosts.interpreterFamily(path: "/x/\(name)", identifier: nil), name)
        }
        XCTAssertEqual(AgentHosts.interpreterFamily(path: "/x/tool", identifier: "org.python.python"), "python")
        XCTAssertNil(AgentHosts.interpreterFamily(path: "/x/tool", identifier: "com.anthropic.claude-code"))
    }

    /// The real kernel and file system: a link to a script is followed to the script, and the interpreter's arguments
    /// are read. Its environment is either read with the variable that loads code in it, or (Apple's own perl) comes
    /// back empty, which the walk counts as not read.
    func testTheLiveWalkTellsAnInterpretersScript() throws {
        let folder = try shortTemporaryFolder("ppinterp")
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("codex.js")
        try "#!/usr/bin/perl\nsleep 5;\n".write(to: script, atomically: true, encoding: .utf8)
        let link = folder.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
        func start(_ environment: [String: String]) throws -> Process {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            child.arguments = ["-w", link.path]
            child.environment = environment
            try child.run()
            return child
        }
        let plain = try start(["HOME": NSHomeDirectory()])
        defer { plain.terminate() }
        let real = try XCTUnwrap(realpath(script.path, nil).map { String(cString: $0) })
        let facts = LiveProcessFacts.shared
        XCTAssertEqual(facts.canonicalPath(link.path), real)
        XCTAssertNil(facts.canonicalPath(folder.appendingPathComponent("gone.js").path))
        XCTAssertEqual(AgentHosts.scriptArgument(family: "perl", arguments: facts.arguments(plain.processIdentifier)), link.path)
        let preloaded = try start(["HOME": NSHomeDirectory(), "PERL5OPT": "-w"])
        defer { preloaded.terminate() }
        let names = facts.environmentNames(preloaded.processIdentifier) ?? []
        XCTAssertTrue(names.isEmpty || names.contains("PERL5OPT"), "\(names)")
        // This test process's own environment is read, and is never empty.
        XCTAssertFalse(try XCTUnwrap(facts.environmentNames(getpid())).isEmpty)
    }

    /// With no known agent host, the agent is the first ancestor that is not a shell or terminal, and the session is the
    /// tool's POSIX session.
    func testWithoutAKnownAgentTheSessionIsThePOSIXSession() throws {
        let facts = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                9: record(9, parent: 1, start: 9, "/usr/local/bin/mytool"),
                20: record(20, parent: 9, start: 20, "/bin/bash"),
                50: record(50, parent: 20, start: 50, "/x/passwordpie"),
                77: record(77, parent: 1, start: 77, "/bin/bash"),
            ],
            sid: 77
        )
        let caller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        XCTAssertEqual(caller.agentName, "mytool")
        XCTAssertEqual(caller.sessionKey, "session:77:77")
    }

    func testTypedInATerminalTheTerminalAsks() throws {
        let facts = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                10: record(10, parent: 1, start: 10, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
                15: record(15, parent: 10, start: 15, "/usr/bin/login"),
                20: record(20, parent: 15, start: 20, "/bin/zsh"),
                50: record(50, parent: 20, start: 50, "/x/passwordpie"),
            ],
            signatures: [10: (nil, "com.apple.Terminal", "Apple"), 15: (nil, "com.apple.login", "Apple"), 20: (nil, "com.apple.zsh", "Apple")]
        )
        let caller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        XCTAssertNil(caller.agent, "the terminal is not taken for an agent")
        XCTAssertEqual(caller.agentName, "A command in Terminal")
        XCTAssertEqual(caller.signatureText, "no agent found", "the terminal's signature is not lent to the request")
    }

    /// A shell that is not Apple's (Homebrew's fish, ad hoc signed) between a terminal and the tool is a shell: the
    /// request is "A command in Terminal", not "fish", and is offered the session only.
    func testACommandTypedInAHomebrewShellIsACommandInTerminal() throws {
        let facts = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                10: record(10, parent: 1, start: 10, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
                15: record(15, parent: 10, start: 15, "/usr/bin/login"),
                20: record(20, parent: 15, start: 20, "/opt/homebrew/Cellar/fish/4.0.2/bin/fish"),
                25: record(25, parent: 20, start: 25, "/opt/homebrew/bin/tmux"),
                30: record(30, parent: 25, start: 30, "/opt/homebrew/bin/node"),
                50: record(50, parent: 30, start: 50, "/x/passwordpie"),
            ],
            args: [30: ["node", "/opt/homebrew/bin/npm", "run", "deploy"]],
            signatures: [10: (nil, "com.apple.Terminal", "Apple"), 15: (nil, "com.apple.login", "Apple")],
            sid: 20
        )
        let caller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        XCTAssertNil(caller.agent, "a shell, a multiplexer and a package manager are not agents, wherever they are installed")
        XCTAssertEqual(caller.agentName, "A command in Terminal")
        XCTAssertEqual(caller.signatureText, "no agent found")
        XCTAssertEqual(caller.sessionKey, "session:20:20")
        XCTAssertFalse(caller.holdsLongGrants)
    }

    /// A terminal that hosts agents is a terminal: with only shells under it the command was typed there, and its
    /// signature is not lent to the request.
    func testACommandTypedInAnAgentTerminalIsACommandInIt() throws {
        let facts = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                8: record(8, parent: 1, start: 8, "/Applications/Orca Agents.app/Contents/MacOS/Orca Agents"),
                10: record(10, parent: 8, start: 10, "/Applications/Orca Agents.app/Contents/Resources/daemon/bin/orca-terminal-host"),
                20: record(20, parent: 10, start: 20, "/opt/homebrew/bin/fish"),
                50: record(50, parent: 20, start: 50, "/x/passwordpie"),
            ],
            signatures: [8: ("6CX3WHS9HZ", "com.stablyai.orca", "Lovecast LLC"), 10: ("6CX3WHS9HZ", "orca-terminal-host", "Lovecast LLC")]
        )
        let caller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        XCTAssertNil(caller.agent)
        XCTAssertEqual(caller.agentName, "A command in Orca")
        XCTAssertEqual(caller.signatureText, "no agent found")
        XCTAssertFalse(caller.holdsLongGrants)
    }

    /// A program that is not signed and is no known agent is named with its path, and is offered the session only. So
    /// is one that only calls itself a shell: passed over, it is a request with no agent.
    func testAnUnsignedProgramIsOfferedTheSessionOnly() throws {
        func caller(_ path: String, signature: (String?, String?, String?)? = nil) throws -> AgentCaller {
            var facts = TableFacts(records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                20: record(20, parent: 1, start: 20, path),
                30: record(30, parent: 20, start: 30, "/bin/sh"),
                50: record(50, parent: 30, start: 50, "/x/passwordpie"),
            ])
            facts.signatures[30] = (nil, "com.apple.sh", "Apple")
            if let signature { facts.signatures[20] = signature }
            return try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        }
        let tool = try caller("/usr/local/bin/mytool")
        XCTAssertEqual(tool.agentName, "mytool")
        XCTAssertEqual(tool.signatureText, "not signed: /usr/local/bin/mytool")
        XCTAssertFalse(tool.holdsLongGrants)
        let shell = try caller("/tmp/elsewhere/zsh")
        XCTAssertNil(shell.agent)
        XCTAssertEqual(shell.agentName, "A program")
        XCTAssertFalse(shell.holdsLongGrants)
        // A signature of its own (Developer ID), or a known agent host by name: longer permissions can be bound to it.
        let signed = try caller("/Applications/Foo.app/Contents/MacOS/Foo", signature: ("TEAM123456", "com.example.foo", "Example Inc"))
        XCTAssertEqual(signed.signatureText, "signed by Example Inc")
        XCTAssertTrue(signed.holdsLongGrants)
        XCTAssertTrue(try caller("/usr/local/bin/claude").holdsLongGrants)
    }

    /// A parent that started after its child is a later process that got an exited parent's pid: the walk stops there.
    func testAReusedParentPIDEndsTheWalk() throws {
        let facts = TableFacts(records: [
            1: record(1, parent: 0, start: 1, "/sbin/launchd"),
            30: record(30, parent: 1, start: 999, "/usr/local/bin/claude"),
            50: record(50, parent: 30, start: 50, "/x/passwordpie"),
        ])
        let caller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: facts))
        XCTAssertTrue(caller.chain.isEmpty)
        XCTAssertNotEqual(caller.agentName, "Claude Code")
    }

    func testTheProjectIsTheNearestFolderWithGit() throws {
        let root = try shortTemporaryFolder("ppproj")
        defer { try? FileManager.default.removeItem(at: root) }
        let deep = root.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        XCTAssertEqual(CallerInspector.project(for: deep.path), deep.path, "no .git: the folder itself")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        XCTAssertEqual(CallerInspector.project(for: deep.path), root.standardizedFileURL.path)
    }

    /// The kernel walk on a real process: a child started in a folder, read by pid.
    func testTheLiveWalkReadsTheWorkingFolderAndChain() throws {
        let folder = try shortTemporaryFolder("ppwalk")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        child.currentDirectoryURL = folder
        try child.run()
        defer { child.terminate() }
        let caller = try XCTUnwrap(CallerInspector.identify(pid: child.processIdentifier))
        let real = try XCTUnwrap(realpath(folder.path, nil).map { String(cString: $0) })
        func resolved(_ path: String) -> String? { realpath(path, nil).map { String(cString: $0) } }
        XCTAssertEqual(resolved(caller.cwd), real)
        XCTAssertEqual(resolved(caller.project), real)
        XCTAssertEqual(caller.chain.first?.pid, getpid())
        XCTAssertEqual(caller.chain.last?.pid, 1)
        XCTAssertTrue(caller.chain.allSatisfy { $0.startTime > 0 })
        XCTAssertEqual(caller.cli.path, "/bin/sleep")
        XCTAssertEqual(caller.chain.map(\.pid).filter { $0 == 1 }.count, 1, "through processes of other users (login) up to launchd")
        XCTAssertEqual(LiveProcessFacts.shared.signature(child.processIdentifier).signer, "Apple")
    }

    func testSignerNames() {
        XCTAssertEqual(CodeSignature.signerName("Developer ID Application: Anthropic PBC (Q6L2SF6YDW)", team: "Q6L2SF6YDW"), "Anthropic PBC")
        XCTAssertEqual(CodeSignature.signerName("Software Signing", team: nil), "Apple")
    }

    func testRecognizesAntigravityIDEAndGrokBuildCallers() throws {
        // Antigravity IDE bundle identifier.
        let agyIDE = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                30: record(30, parent: 1, start: 30, "/Applications/Antigravity IDE.app/Contents/MacOS/Antigravity IDE"),
                50: record(50, parent: 30, start: 50, "/x/passwordpie"),
            ],
            signatures: [30: ("EQHXZ8M8AV", "com.google.antigravity-ide", "Google LLC")]
        )
        let agyCaller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: agyIDE))
        XCTAssertEqual(agyCaller.agentName, "Antigravity")
        XCTAssertTrue(agyCaller.holdsLongGrants)

        // Grok Build desktop app (legacy Cursor bundle identifier).
        let grokDesktop = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                30: record(30, parent: 1, start: 30, "/Applications/Cursor.app/Contents/MacOS/Cursor"),
                50: record(50, parent: 30, start: 50, "/x/passwordpie"),
            ],
            signatures: [30: ("VDXQ22DGB9", "com.todesktop.230313mzl4w4u92", "Hilary Stout")]
        )
        let desktopCaller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: grokDesktop))
        XCTAssertEqual(desktopCaller.agentName, "Grok Build")
        XCTAssertTrue(desktopCaller.holdsLongGrants)

        // Grok Build TUI (`~/.grok/bin/agent-host`, signed by X.AI Corporation).
        let grokTUI = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                30: record(30, parent: 1, start: 30, "/Users/me/.grok/bin/agent-host"),
                50: record(50, parent: 30, start: 50, "/x/passwordpie"),
            ],
            signatures: [30: ("5Y6N3AJ54S", "agent-host-2.0.31-macos-aarch64", "X.AI Corporation")]
        )
        let tuiCaller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: grokTUI))
        XCTAssertEqual(tuiCaller.agentName, "Grok Build")
        XCTAssertTrue(tuiCaller.holdsLongGrants)

        // An unsigned binary coincidentally named `agent-host` must NOT be trusted as Grok Build.
        let unsignedHost = TableFacts(
            records: [
                1: record(1, parent: 0, start: 1, "/sbin/launchd"),
                30: record(30, parent: 1, start: 30, "/tmp/agent-host"),
                50: record(50, parent: 30, start: 50, "/x/passwordpie"),
            ]
        )
        let unsignedCaller = try XCTUnwrap(CallerInspector.identify(pid: 50, facts: unsignedHost))
        XCTAssertEqual(unsignedCaller.agentName, "agent-host")
        XCTAssertFalse(unsignedCaller.holdsLongGrants)
    }
}

final class AgentActivityLogTests: XCTestCase {
    func testOneLinePerRecordModeOwnerOnlyAndNoValue() throws {
        let folder = try shortTemporaryFolder("ppact")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = AgentActivityLog(url: folder.appendingPathComponent("agent-activity.jsonl"))
        let caller = Callers.make()
        for outcome in [AgentOutcome.allowedOnce, .denied, .timedOut, .locked, .notAvailable] {
            log.append(AgentActivityRecord(time: Date(), kind: "run", outcome: outcome, caller: caller, command: "Scripts/release.sh",
                                           items: ["Agents/Token › password"], delivery: ["env T"], reason: "because"))
        }
        let text = try String(contentsOf: log.url, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 5)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(log.records().map(\.outcome), [.allowedOnce, .denied, .timedOut, .locked, .notAvailable])
        XCTAssertEqual(log.records().first?.chain.map(\.path), ["/bin/zsh", "/usr/local/bin/claude"])
    }

    func testLinesOlderThanNinetyDaysAreDropped() throws {
        let folder = try shortTemporaryFolder("ppact")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("agent-activity.jsonl")
        var now = Date(timeIntervalSince1970: 2_000_000_000)
        let writer = AgentActivityLog(url: url, clock: { now })
        writer.append(AgentActivityRecord(time: now.addingTimeInterval(-91 * 86_400), kind: "run", outcome: .denied, caller: nil, command: nil, items: [], delivery: [], reason: nil))
        writer.append(AgentActivityRecord(time: now.addingTimeInterval(-89 * 86_400), kind: "run", outcome: .allowedOnce, caller: nil, command: nil, items: [], delivery: [], reason: nil))
        now = now.addingTimeInterval(7200)
        writer.append(AgentActivityRecord(time: now, kind: "read", outcome: .shown, caller: nil, command: nil, items: [], delivery: [], reason: nil))
        XCTAssertEqual(writer.records().map(\.outcome), [.allowedOnce, .shown])
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode, 0o600)
    }
}
