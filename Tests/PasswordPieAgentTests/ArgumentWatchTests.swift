import Foundation
import XCTest
@testable import PasswordPieAgent

/// The argument watch against a scripted process table.
final class ArgumentWatchTests: XCTestCase {
    private final class Found: @unchecked Sendable {
        let lock = NSLock()
        var findings: [ArgumentWatch.Finding] = []
        func add(_ finding: ArgumentWatch.Finding) {
            lock.lock()
            findings.append(finding)
            lock.unlock()
        }
    }

    /// 10 → 11 → 12, and 10 → 13.
    private func facts(_ arguments: [Int32: [String]]) -> ArgumentWatch.Facts {
        ArgumentWatch.Facts(
            children: { [10: [11, 13], 11: [12]][$0] ?? [] },
            arguments: { pid in (arguments[pid] ?? []).map { Data($0.utf8) } },
            path: { "/usr/bin/tool\($0)" }
        )
    }

    private let value = ArgumentWatch.Watched(name: "APPLE_PASSWORD", ref: "pp://Dev/Apple", delivery: .env, value: Data("abcdef-secret".utf8))

    func testFindsAValueOnADescendantsCommandLineOncePerProcess() {
        let found = Found()
        let watch = ArgumentWatch(root: 10, watched: [value], facts: facts([
            10: ["sh", "-c", "release.sh"],
            12: ["notarytool", "submit", "--password", "abcdef-secret"],
            13: ["echo", "x=abcdef-secret;"],
        ]), report: { found.add($0) })
        watch.look()
        watch.look()
        XCTAssertEqual(found.findings.map(\.pid).sorted(), [12, 13])
        XCTAssertEqual(found.findings.first { $0.pid == 12 }?.program, "/usr/bin/tool12")
        let warning = found.findings[0].warning
        XCTAssertTrue(warning.hasPrefix("PasswordPie: the value of APPLE_PASSWORD (pp://Dev/Apple) appeared on the command line of tool"))
        XCTAssertFalse(warning.contains("abcdef-secret"))
    }

    func testShortValuesAndOtherTextAreNotReported() {
        let found = Found()
        let short = ArgumentWatch.Watched(name: "PIN", ref: "pp://Dev/Pin", delivery: .env, value: Data("1234".utf8))
        let watch = ArgumentWatch(root: 10, watched: [short, value], facts: facts([12: ["tool", "1234", "abcdef-secre"]]), report: { found.add($0) })
        watch.look()
        XCTAssertTrue(found.findings.isEmpty)
        XCTAssertTrue(ArgumentWatch(root: 10, watched: [short], facts: facts([:]), report: { found.add($0) }).isEmpty)
    }

    /// The kernel's record of a process holds its environment after its arguments (when it shows it at all); only the
    /// arguments are read.
    func testTheRecordIsReadUpToItsArgumentsNotTheEnvironment() {
        var record: [UInt8] = []
        withUnsafeBytes(of: Int32(2).littleEndian) { record += $0 }
        record += Array("/usr/bin/notarytool".utf8) + [0, 0, 0]
        record += Array("notarytool".utf8) + [0] + Array("submit".utf8) + [0]
        record += Array("APPLE_PASSWORD=abcdef-secret".utf8) + [0]
        let arguments = ArgumentWatch.arguments(fromRecord: record).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(arguments, ["notarytool", "submit"])
    }

    func testTheLiveReaderReadsARealProcess() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["5"]
        process.environment = ["WATCHED": "in-the-environment-only"]
        try process.run()
        defer { process.terminate() }
        Thread.sleep(forTimeInterval: 0.2)
        let arguments = ArgumentWatch.liveArguments(process.processIdentifier).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(arguments, ["/bin/sleep", "5"])
        XCTAssertTrue(ArgumentWatch.liveChildren(getpid()).contains(process.processIdentifier))
        XCTAssertEqual(ArgumentWatch.livePath(process.processIdentifier), "/bin/sleep")
    }
}

final class AgentMCPSetupTests: XCTestCase {
    func testLinesForClaudeCodeCodexAntigravityAndGrokBuild() throws {
        let hosts = AgentMCPSetup.hosts(tool: "/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie")
        XCTAssertEqual(hosts.map(\.name), ["Claude Code", "Codex", "Antigravity", "Grok Build"])
        XCTAssertEqual(hosts.map(\.kind), [.claudeCode, .codex, .antigravity, .grokBuild])
        XCTAssertEqual(hosts[0].text, "claude mcp add --scope user passwordpie -- '/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie' mcp")
        XCTAssertEqual(hosts[1].text, "[mcp_servers.passwordpie]\ncommand = \"/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie\"\nargs = [\"mcp\"]\ntool_timeout_sec = 3900")
        for idx in [2, 3] {
            let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("{\(hosts[idx].text)}".utf8)) as? [String: [String: Any]])
            XCTAssertEqual(parsed["passwordpie"]?["command"] as? String, "/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie")
            XCTAssertEqual(parsed["passwordpie"]?["args"] as? [String], ["mcp"])
        }
        XCTAssertEqual(AgentMCPSetup.shellQuoted("/a/it's"), "'/a/it'\\''s'")
    }

    func testGrokBuildDeeplinkAndTerminalInstallScripts() throws {
        let tool = "/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie"
        let url = AgentMCPSetup.grokBuildDeeplinkURL(tool: tool)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "cursor")
        XCTAssertEqual(components.host, "anysphere.cursor-deeplink")
        XCTAssertEqual(components.path, "/mcp/install")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["name"], "passwordpie")
        let configData = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(query["config"])))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: configData) as? [String: Any])
        XCTAssertEqual(decoded["command"] as? String, tool)
        XCTAssertEqual(decoded["args"] as? [String], ["mcp"])

        // Base64 '+' in config query must be percent-encoded as %2B so URLSearchParams does not turn it into space.
        let plusTool = "/Users/张三/PasswordPie.app/Contents/Helpers/passwordpie"
        let plusURL = AgentMCPSetup.grokBuildDeeplinkURL(tool: plusTool)
        let rawQuery = try XCTUnwrap(URLComponents(url: plusURL, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        XCTAssertFalse(rawQuery.contains("+"), "raw query must encode '+': \(rawQuery)")
        XCTAssertTrue(rawQuery.contains("%2B"), "expected Base64 '+' to be percent-encoded: \(rawQuery)")

        // Shell-injection payloads in `tool` must never execute in any install script when the CLI is absent.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-script-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let marker = tmp.appendingPathComponent("pwned")
        let payloads = [
            "/Volumes/Test $(touch \(marker.path))/passwordpie",
            "/tmp/x\"; fi; touch \(marker.path); if false; then #/passwordpie",
        ]
        let builders: [(String, (String) -> String)] = [
            ("claude", AgentMCPSetup.claudeInstallScript(tool:)),
            ("antigravity", AgentMCPSetup.antigravityInstallScript(tool:)),
            ("grok-build", AgentMCPSetup.grokBuildInstallScript(tool:)),
        ]
        for (name, build) in builders {
            for (idx, payload) in payloads.enumerated() {
                let scriptURL = tmp.appendingPathComponent("\(name)-\(idx).sh")
                try build(payload).write(to: scriptURL, atomically: true, encoding: .utf8)
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/sh")
                proc.arguments = [scriptURL.path]
                proc.environment = ["HOME": tmp.path, "PATH": "/nonexistent"]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try proc.run()
                proc.waitUntilExit()
                XCTAssertNotEqual(proc.terminationStatus, 0, "\(name) script should fail without CLI")
                XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "\(name) payload executed: \(payload)")
            }
        }

        // Codex install script preserves tool_timeout_sec = 3900 and any existing enabled = false setting.
        let fakeBin = tmp.appendingPathComponent("bin", isDirectory: true)
        let fakeTool = fakeBin.appendingPathComponent("passwordpie")
        let fakeCodex = fakeBin.appendingPathComponent("codex")
        let fakeAgy = fakeBin.appendingPathComponent("agy")
        let fakeGrok = fakeBin.appendingPathComponent("grok")
        let codexHome = tmp.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: fakeTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeTool.path)
        let stubCodex = """
        #!/bin/sh
        CFG="$CODEX_HOME/config.toml"
        if [ "$1" = "mcp" ] && [ "$2" = "add" ]; then
          if grep -q '^\\[mcp_servers\\.passwordpie\\]' "$CFG" 2>/dev/null; then exit 1; fi
          printf '\\n[mcp_servers.passwordpie]\\ncommand = "%s"\\nargs = ["mcp"]\\n' "$5" >> "$CFG"
          exit 0
        fi
        if [ "$1" = "mcp" ] && [ "$2" = "get" ]; then
          grep -q '^\\[mcp_servers\\.passwordpie\\]' "$CFG" 2>/dev/null
          exit $?
        fi
        if [ "$1" = "mcp" ] && [ "$2" = "remove" ]; then
          /usr/bin/awk '/^\\[mcp_servers\\.passwordpie\\]/{skip=1;next} /^\\[/{skip=0} !skip{print}' "$CFG" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG"
          exit 0
        fi
        exit 1
        """
        try stubCodex.write(to: fakeCodex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCodex.path)
        let cfg = codexHome.appendingPathComponent("config.toml")
        try "[mcp_servers.passwordpie]\ncommand = \"/old/passwordpie\"\nargs = [\"mcp\"]\nenabled = false\n".write(to: cfg, atomically: true, encoding: .utf8)

        let codexScriptURL = tmp.appendingPathComponent("install-codex.command")
        try AgentMCPSetup.codexInstallScript(tool: fakeTool.path).write(to: codexScriptURL, atomically: true, encoding: .utf8)
        let codexProc = Process()
        codexProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        codexProc.arguments = [codexScriptURL.path]
        codexProc.environment = ["HOME": tmp.path, "CODEX_HOME": codexHome.path, "PATH": "\(fakeBin.path):/usr/bin:/bin"]
        try codexProc.run()
        codexProc.waitUntilExit()
        XCTAssertEqual(codexProc.terminationStatus, 0)
        let updated = try String(contentsOf: cfg, encoding: .utf8)
        XCTAssertTrue(updated.contains("tool_timeout_sec = 3900"), updated)
        XCTAssertTrue(updated.contains("enabled = false"), updated)
        XCTAssertTrue(updated.contains(fakeTool.path), updated)

        // Antigravity install script invokes `agy mcp add passwordpie -- <tool> mcp`.
        let agyLog = tmp.appendingPathComponent("agy.args")
        let stubAgy = "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"\(agyLog.path)\"\n"
        try stubAgy.write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeAgy.path)
        let agyScriptURL = tmp.appendingPathComponent("install-agy.command")
        try AgentMCPSetup.antigravityInstallScript(tool: fakeTool.path).write(to: agyScriptURL, atomically: true, encoding: .utf8)
        let agyProc = Process()
        agyProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        agyProc.arguments = [agyScriptURL.path]
        agyProc.environment = ["HOME": tmp.path, "PATH": "\(fakeBin.path):/usr/bin:/bin"]
        try agyProc.run()
        agyProc.waitUntilExit()
        XCTAssertEqual(agyProc.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: agyLog, encoding: .utf8).split(separator: "\n").map(String.init), ["mcp", "add", "passwordpie", "--", fakeTool.path, "mcp"])

        // Grok Build install script invokes `grok mcp add passwordpie -- <tool> mcp`.
        let grokLog = tmp.appendingPathComponent("grok.args")
        let stubGrok = "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"\(grokLog.path)\"\n"
        try stubGrok.write(to: fakeGrok, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeGrok.path)
        let grokScriptURL = tmp.appendingPathComponent("install-grok.command")
        try AgentMCPSetup.grokBuildInstallScript(tool: fakeTool.path).write(to: grokScriptURL, atomically: true, encoding: .utf8)
        let grokProc = Process()
        grokProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        grokProc.arguments = [grokScriptURL.path]
        grokProc.environment = ["HOME": tmp.path, "PATH": "\(fakeBin.path):/usr/bin:/bin"]
        try grokProc.run()
        grokProc.waitUntilExit()
        XCTAssertEqual(grokProc.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: grokLog, encoding: .utf8).split(separator: "\n").map(String.init), ["mcp", "add", "passwordpie", "--", fakeTool.path, "mcp"])
    }

    func testUninstallScriptsRemoveMCPRegistrationsAndPreservePermissions() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-uninstall-\(UUID().uuidString)", isDirectory: true)
        let fakeBin = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Stub claude & codex CLIs record arguments.
        let claudeLog = tmp.appendingPathComponent("claude-rm.args")
        let fakeClaude = fakeBin.appendingPathComponent("claude")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"\(claudeLog.path)\"\n".write(to: fakeClaude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeClaude.path)

        let claudeScript = tmp.appendingPathComponent("uninstall-claude.command")
        try AgentMCPSetup.claudeUninstallScript().write(to: claudeScript, atomically: true, encoding: .utf8)
        let claudeProc = Process()
        claudeProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        claudeProc.arguments = [claudeScript.path]
        claudeProc.environment = ["HOME": tmp.path, "PATH": "\(fakeBin.path):/usr/bin:/bin"]
        try claudeProc.run()
        claudeProc.waitUntilExit()
        XCTAssertEqual(claudeProc.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: claudeLog, encoding: .utf8).split(separator: "\n").map(String.init), ["mcp", "remove", "--scope", "user", "passwordpie"])

        let codexLog = tmp.appendingPathComponent("codex-rm.args")
        let fakeCodex = fakeBin.appendingPathComponent("codex")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"\(codexLog.path)\"\n".write(to: fakeCodex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCodex.path)

        let codexScript = tmp.appendingPathComponent("uninstall-codex.command")
        try AgentMCPSetup.codexUninstallScript().write(to: codexScript, atomically: true, encoding: .utf8)
        let codexProc = Process()
        codexProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        codexProc.arguments = [codexScript.path]
        codexProc.environment = ["HOME": tmp.path, "PATH": "\(fakeBin.path):/usr/bin:/bin"]
        try codexProc.run()
        codexProc.waitUntilExit()
        XCTAssertEqual(codexProc.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: codexLog, encoding: .utf8).split(separator: "\n").map(String.init), ["mcp", "remove", "passwordpie"])

        // Antigravity uninstall removes passwordpie from ~/.gemini/config/mcp_config.json even without `agy` in PATH,
        // preserves sibling servers and 0600 permissions, and updates `isInstalled(.antigravity)` to false.
        let agyDir = tmp.appendingPathComponent(".gemini/config", isDirectory: true)
        try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)
        let agyCfg = agyDir.appendingPathComponent("mcp_config.json")
        try #"{"mcpServers":{"keep":{"command":"/bin/keep"},"passwordpie":{"command":"/x/passwordpie","args":["mcp"]}}}"#
            .write(to: agyCfg, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: agyCfg.path)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.antigravity, home: tmp))

        let agyScript = tmp.appendingPathComponent("uninstall-agy.command")
        try AgentMCPSetup.antigravityUninstallScript().write(to: agyScript, atomically: true, encoding: .utf8)
        let agyProc = Process()
        agyProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        agyProc.arguments = [agyScript.path]
        agyProc.environment = ["HOME": tmp.path, "PATH": "/usr/bin:/bin"]
        try agyProc.run()
        agyProc.waitUntilExit()
        XCTAssertEqual(agyProc.terminationStatus, 0)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.antigravity, home: tmp))
        let agyPerms = try FileManager.default.attributesOfItem(atPath: agyCfg.path)[.posixPermissions] as? Int
        XCTAssertEqual(agyPerms, 0o600, "JSON uninstall must preserve restrictive file permissions")
        let agyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agyCfg)) as? [String: [String: Any]])
        XCTAssertNotNil(agyJSON["mcpServers"]?["keep"])
        XCTAssertNil(agyJSON["mcpServers"]?["passwordpie"])

        // Grok Build uninstall invokes `grok mcp remove passwordpie` when ~/.grok/config.toml has it AND cleans
        // ~/.cursor/mcp.json (preserving symlink & perms), without running grok unnecessarily when TOML is absent.
        let grokLog = tmp.appendingPathComponent("grok-rm.args")
        let fakeGrok = fakeBin.appendingPathComponent("grok")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"\(grokLog.path)\"\n".write(to: fakeGrok, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeGrok.path)

        let grokDir = tmp.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(at: grokDir, withIntermediateDirectories: true)
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\nargs = [\"mcp\"]\n".write(to: grokDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        let cursorDir = tmp.appendingPathComponent(".cursor", isDirectory: true)
        let realTarget = tmp.appendingPathComponent("dotfiles-mcp.json")
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        try #"{"mcpServers":{"other":{"command":"/bin/other"},"passwordpie":{"command":"/x/passwordpie","args":["mcp"]}}}"#
            .write(to: realTarget, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realTarget.path)
        let cursorLink = cursorDir.appendingPathComponent("mcp.json")
        try FileManager.default.createSymbolicLink(at: cursorLink, withDestinationURL: realTarget)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.grokBuild, home: tmp))

        let grokScript = tmp.appendingPathComponent("uninstall-grok.command")
        try AgentMCPSetup.grokBuildUninstallScript().write(to: grokScript, atomically: true, encoding: .utf8)
        let grokProc = Process()
        grokProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        grokProc.arguments = [grokScript.path]
        grokProc.environment = ["HOME": tmp.path, "PATH": "\(fakeBin.path):/usr/bin:/bin"]
        try grokProc.run()
        grokProc.waitUntilExit()
        XCTAssertEqual(grokProc.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: grokLog, encoding: .utf8).split(separator: "\n").map(String.init), ["mcp", "remove", "passwordpie"])
        try FileManager.default.removeItem(at: grokDir.appendingPathComponent("config.toml"))
        XCTAssertFalse(AgentMCPSetup.isInstalled(.grokBuild, home: tmp))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: cursorLink.path), realTarget.path, "symlink must be preserved")
        let realPerms = try FileManager.default.attributesOfItem(atPath: realTarget.path)[.posixPermissions] as? Int
        XCTAssertEqual(realPerms, 0o600)
        let cursorJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: realTarget)) as? [String: [String: Any]])
        XCTAssertNotNil(cursorJSON["mcpServers"]?["other"])
        XCTAssertNil(cursorJSON["mcpServers"]?["passwordpie"])
    }

    func testMCPInstalledDetectionIsReadOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        XCTAssertFalse(AgentMCPSetup.isInstalled(.claudeCode, home: home))
        XCTAssertFalse(AgentMCPSetup.isInstalled(.codex, home: home))
        XCTAssertFalse(AgentMCPSetup.isInstalled(.antigravity, home: home))
        XCTAssertFalse(AgentMCPSetup.isInstalled(.grokBuild, home: home))

        try #"{"mcpServers":{"other":{"command":"x"}}}"#.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.claudeCode, home: home))
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"],"disabled":true}}}"#.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.claudeCode, home: home))
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"]}}}"#.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.claudeCode, home: home))

        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try "[mcp_servers.other]\ncommand = \"x\"\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.codex, home: home))
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\nenabled = false\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.codex, home: home), "disabled codex server must not report configured")
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\nenabled = true\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.codex, home: home))

        // Antigravity: ~/.gemini/config/mcp_config.json wins over legacy ~/.gemini/antigravity/mcp_config.json.
        let geminiConfigDir = home.appendingPathComponent(".gemini/config", isDirectory: true)
        let geminiLegacyDir = home.appendingPathComponent(".gemini/antigravity", isDirectory: true)
        try FileManager.default.createDirectory(at: geminiConfigDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: geminiLegacyDir, withIntermediateDirectories: true)
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"],"disabled":false}}}"#.write(to: geminiLegacyDir.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.antigravity, home: home))
        // Primary config disabling passwordpie overrides an older enabled legacy file.
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"],"disabled":true}}}"#.write(to: geminiConfigDir.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.antigravity, home: home))
        try FileManager.default.removeItem(at: geminiLegacyDir.appendingPathComponent("mcp_config.json"))
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"],"disabled":false}}}"#.write(to: geminiConfigDir.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.antigravity, home: home))

        // Grok Build: supports both ~/.cursor/mcp.json (desktop) and ~/.grok/config.toml (TUI/CLI),
        // with ~/.grok/config.toml disable state (including `disabled_mcp_servers`) overriding ~/.cursor/mcp.json.
        let cursorDir = home.appendingPathComponent(".cursor", isDirectory: true)
        let grokDir = home.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: grokDir, withIntermediateDirectories: true)
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"],"disabled":true}}}"#.write(to: cursorDir.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.grokBuild, home: home))
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"]}}}"#.write(to: cursorDir.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.grokBuild, home: home), "enabled ~/.cursor/mcp.json entry counts as installed")
        // `grok mcp disable passwordpie` writes `disabled_mcp_servers = ["passwordpie"]` to ~/.grok/config.toml,
        // disabling even a server defined only in ~/.cursor/mcp.json.
        try "disabled_mcp_servers = [\"passwordpie\"]\n".write(to: grokDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.grokBuild, home: home), "grok disabled_mcp_servers must override ~/.cursor/mcp.json")
        try "disabled_mcp_servers = [\n  \"other[1]\",\n  \"passwordpie\",\n]\n".write(to: grokDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.grokBuild, home: home), "multiline disabled_mcp_servers with brackets inside strings must override ~/.cursor/mcp.json")
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\nargs = [\"mcp\"]\nenabled = false\n".write(to: grokDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.grokBuild, home: home), "disabled ~/.grok/config.toml section must override ~/.cursor/mcp.json")
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\nargs = [\"mcp\"]\ndisabled = true\n".write(to: grokDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.grokBuild, home: home))
        try FileManager.default.removeItem(at: cursorDir.appendingPathComponent("mcp.json"))
        try "[mcp_servers.passwordpie] # configured\ncommand = \"/x/passwordpie\"\nargs = [\"mcp\"]\nenabled = true\n".write(to: grokDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.grokBuild, home: home), "enabled ~/.grok/config.toml entry counts as installed")
        XCTAssertEqual(AgentMCPSetup.activeConfigPath(.grokBuild, home: home), "~/.grok/config.toml")
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"]}}}"#.write(to: cursorDir.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentMCPSetup.activeConfigPath(.grokBuild, home: home), "~/.grok/config.toml & ~/.cursor/mcp.json")
    }

    func testAccessOffRefusalHonorsWalletSpecificDetail() {
        let detail = "Crypto payment requests are off. Ask the owner to turn on Allow agents to request crypto payments in PasswordPie > Preferences > Agents."
        let cliText = AgentRefusal.line(.accessOff, detail: detail)
        let mcpText = AgentRefusal.mcp(.accessOff, detail: detail)
        XCTAssertTrue(cliText.contains(detail), cliText)
        XCTAssertTrue(mcpText.contains(detail), mcpText)
        XCTAssertFalse(cliText.contains("Agent access is off."))
        XCTAssertTrue(AgentRefusal.line(.accessOff).contains("Agent access is off."))
    }

    func testMCPRefusalsNameTheCodeAndEndWithTheGuidance() {
        for code in AgentErrorCode.allCases {
            let text = AgentRefusal.mcp(code, ref: "pp://A/B")
            XCTAssertTrue(text.hasPrefix("\(code.rawValue): PasswordPie: "), text)
            XCTAssertTrue(text.hasSuffix(AgentConstants.mcpGuidance), text)
            XCTAssertFalse(text.contains("passwordpie list"), "MCP text names the tool, not the command: \(text)")
            XCTAssertFalse(text.contains("--wait"), text)
        }
        XCTAssertTrue(AgentConstants.mcpGuidance.contains("You never receive a password unless you use passwordpie_read and the owner approves."))
        XCTAssertTrue(AgentConstants.mcpGuidance.contains("Don't ask the person to type or paste a password into this conversation"))
    }
}
