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
    func testLinesForClaudeCodeCodexAndCursor() throws {
        let hosts = AgentMCPSetup.hosts(tool: "/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie")
        XCTAssertEqual(hosts.map(\.name), ["Claude Code", "Codex", "Cursor"])
        XCTAssertEqual(hosts[0].text, "claude mcp add --scope user passwordpie -- '/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie' mcp")
        XCTAssertEqual(hosts[1].text, "[mcp_servers.passwordpie]\ncommand = \"/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie\"\nargs = [\"mcp\"]\ntool_timeout_sec = 3900")
        let cursor = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("{\(hosts[2].text)}".utf8)) as? [String: [String: Any]])
        XCTAssertEqual(cursor["passwordpie"]?["command"] as? String, "/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie")
        XCTAssertEqual(cursor["passwordpie"]?["args"] as? [String], ["mcp"])
        XCTAssertEqual(AgentMCPSetup.shellQuoted("/a/it's"), "'/a/it'\\''s'")
    }

    func testCursorDeeplinkAndTerminalInstallScripts() throws {
        let tool = "/Applications/Pass Word Pie.app/Contents/Helpers/passwordpie"
        let url = AgentMCPSetup.cursorDeeplinkURL(tool: tool)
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
        let plusURL = AgentMCPSetup.cursorDeeplinkURL(tool: plusTool)
        let rawQuery = try XCTUnwrap(URLComponents(url: plusURL, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        XCTAssertFalse(rawQuery.contains("+"), "raw query must encode '+': \(rawQuery)")
        XCTAssertTrue(rawQuery.contains("%2B"), "expected Base64 '+' to be percent-encoded: \(rawQuery)")

        // Shell-injection payloads in `tool` must never execute when claudeInstallScript runs without `claude` in PATH.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-script-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let marker = tmp.appendingPathComponent("pwned")
        let payloads = [
            "/Volumes/Test $(touch \(marker.path))/passwordpie",
            "/tmp/x\"; fi; touch \(marker.path); if false; then #/passwordpie",
        ]
        for (idx, payload) in payloads.enumerated() {
            let scriptURL = tmp.appendingPathComponent("claude-\(idx).sh")
            try AgentMCPSetup.claudeInstallScript(tool: payload).write(to: scriptURL, atomically: true, encoding: .utf8)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [scriptURL.path]
            proc.environment = ["HOME": tmp.path, "PATH": "/nonexistent"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
            XCTAssertNotEqual(proc.terminationStatus, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "payload executed: \(payload)")
        }

        // Codex install script preserves tool_timeout_sec = 3900 and any existing enabled = false setting.
        let fakeBin = tmp.appendingPathComponent("bin", isDirectory: true)
        let fakeTool = fakeBin.appendingPathComponent("passwordpie")
        let fakeCodex = fakeBin.appendingPathComponent("codex")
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
    }

    func testMCPInstalledDetectionIsReadOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        XCTAssertFalse(AgentMCPSetup.isInstalled(.claudeCode, home: home))
        XCTAssertFalse(AgentMCPSetup.isInstalled(.codex, home: home))
        XCTAssertFalse(AgentMCPSetup.isInstalled(.cursor, home: home))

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

        let cursorDir = home.appendingPathComponent(".cursor", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"],"disabled":true}}}"#.write(to: cursorDir.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)
        XCTAssertFalse(AgentMCPSetup.isInstalled(.cursor, home: home))
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"]}}}"#.write(to: cursorDir.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(AgentMCPSetup.isInstalled(.cursor, home: home))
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
