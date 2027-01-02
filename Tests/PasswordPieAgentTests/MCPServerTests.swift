import Darwin
import Foundation
import XCTest
@testable import PasswordPieAgent
import PasswordPieBridge

/// `passwordpie mcp`, the real binary, driven by a scripted MCP client over its standard input and output, against an
/// in-process server with a scripted vault and approver (as `CommandLineToolTests`). These are the PRD's phase 2 checks:
/// list shows shared items only, run masks, read asks every time, no tool changes a grant, and the argument watch
/// catches a planted `--password` within a second.
@MainActor
final class MCPServerTests: XCTestCase {
    private var folder: URL!
    private var vault: FakeVault!
    private var approver: FakeApprover!
    private var activity: MemoryActivity!
    private var server: AgentServer!
    private var client: MCPTestClient?
    /// The browser side for `passwordpie_login`.
    private var logins = FakeLogins()
    /// Where `passwordpie_save` proposals go.
    private var saves: FakeSaves!
    private var broker: VaultBroker?
    /// Request lines added to every status answer, as the app's waiting requests would.
    private var statusRequests: [AgentRequestLine] = []
    /// Every request the MCP server sent to the app.
    private var sent: [AgentRequest] = []
    private let planted = "planted-secret-4b7d2a"
    private let hidden = "hidden-password-77c1"

    private var socketPath: String { folder.appendingPathComponent("m.sock").path }
    /// A project with `.git`, and a folder inside it, both real paths (`/tmp` is a link to `/private/tmp`).
    private var project: URL { folder.appendingPathComponent("project", isDirectory: true).resolvingSymlinksInPath() }
    private var inside: URL { project.appendingPathComponent("sub", isDirectory: true) }

    override func setUp() async throws {
        folder = try shortTemporaryFolder("ppmcp")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        vault = FakeVault()
        approver = FakeApprover()
        activity = MemoryActivity()
        vault.add("Token", password: planted, fields: ["Key ID": "KEYID-PLANTED-551"])
        vault.add("Hidden", password: hidden, shared: false)
        saves = FakeSaves(vault: vault)
        try startServer(grants: NoAgentGrants())
    }

    override func tearDown() async throws {
        client?.close()
        client?.process.waitUntilExit()
        server?.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    private func startServer(grants: AgentGrantStore) throws {
        server?.stop()
        let broker = VaultBroker(vault: vault, approver: approver, grants: grants, activity: activity) { true }
        broker.logins = logins
        broker.saves = saves
        self.broker = broker
        server = AgentServer(handler: { [unowned self] request, caller in
            sent.append(request)
            var answer = await broker.handle(request, from: caller)
            if request.type == .status, !statusRequests.isEmpty { answer.status?.requests = statusRequests }
            return answer
        }, peerCheck: { _ in true })
        try server.start(path: socketPath)
    }

    private var tool: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("PasswordPieCLI")
    }

    /// Starts `passwordpie mcp` in `folder` and initializes it, saying it is `clientName`.
    /// Variables the server itself was started with, as an agent host may have them.
    private var inherited: [String: String] = [:]

    @discardableResult
    private func connect(clientName: String = "test-client") async throws -> MCPTestClient {
        // The test runner's own loader variables (DYLD_…) would keep every run from a standing permission, as they should.
        var environment = ProcessInfo.processInfo.environment.filter { !AgentProgramRule.isCodeLoading($0.key) }
        environment["PASSWORDPIE_AGENT_SOCKET"] = socketPath
        environment["TMPDIR"] = folder.appendingPathComponent("tmp").path + "/"
        // Whatever the test runner's own HOME says: a standing permission needs the owner's home folder.
        environment["HOME"] = AgentProgramRule.home
        for (name, value) in inherited { environment[name] = value }
        let client = try MCPTestClient(tool: tool, environment: environment, cwd: folder)
        self.client = client
        let id = client.request("initialize", [
            "protocolVersion": "2025-06-18",
            "capabilities": [String: Any](),
            "clientInfo": ["name": clientName, "version": "9.9"],
        ])
        let answer = await response(id)
        XCTAssertEqual((answer?["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        client.notify("notifications/initialized", [:])
        return client
    }

    private func response(_ id: Int, timeout: TimeInterval = 20) async -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let found = client?.response(id) { return found }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    /// A tool call's result: `structuredContent`, `isError`, and the text content.
    private struct ToolResult {
        var structured: [String: Any]
        var isError: Bool
        var text: String
        /// The whole response line, as the client read it.
        var raw: String
    }

    private func call(_ name: String, _ arguments: [String: Any]) async throws -> ToolResult {
        let client = try XCTUnwrap(client)
        let id = client.request("tools/call", ["name": name, "arguments": arguments])
        let waited = await response(id, timeout: 30)
        let answer = try XCTUnwrap(waited, "no answer to \(name)")
        let result = try XCTUnwrap(answer["result"] as? [String: Any], "\(answer)")
        let content = result["content"] as? [[String: Any]] ?? []
        return ToolResult(
            structured: result["structuredContent"] as? [String: Any] ?? [:],
            isError: result["isError"] as? Bool ?? false,
            text: content.compactMap { $0["text"] as? String }.joined(),
            raw: client.rawLine(id) ?? ""
        )
    }

    /// `asked-owner` through `passwordpie_run`: an error result whose text starts with the code and whose structured content
    /// holds `error` and `request`.
    func testAskedOwnerThroughMCP() async throws {
        server.stop()
        server = AgentServer(handler: { request, _ in
            var answer = AgentResponse.error(.askedOwner, id: request.id)
            answer.request = "6f1c2a9e"
            answer.detail = "6f1c2a9e"
            return answer
        }, peerCheck: { _ in true })
        try server.start(path: socketPath)
        try await connect()
        let result = try await call("passwordpie_run", ["command": ["true"], "cwd": folder.path, "env": ["T": "pp://Agents/Token"]])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.hasPrefix("asked-owner: PasswordPie: "), result.text)
        XCTAssertTrue(result.text.contains("passwordpie_status"), result.text)
        XCTAssertFalse(result.text.lowercased().contains("try again"), result.text)
        XCTAssertEqual(result.structured["error"] as? String, "asked-owner")
        XCTAssertEqual(result.structured["request"] as? String, "6f1c2a9e")
    }

    private func allowEverything() {
        approver.onPresent = { [unowned self] prompt in
            let all = Set(prompt.rows.indices)
            DispatchQueue.main.async { self.approver.answer(.allow(all)) }
        }
    }

    // MARK: Tools

    /// No tool creates, widens or extends a standing permission, shares an item or unlocks: the server offers exactly
    /// these ten, each description carries the guidance, and the read tool says the value enters the conversation.
    func testTheToolsAreExactlyTheTenWithTheGuidance() async throws {
        let client = try await connect()
        let id = client.request("tools/list", [:])
        let listed = await response(id)
        let tools = try XCTUnwrap((listed?["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "passwordpie_status", "passwordpie_list", "passwordpie_run", "passwordpie_read", "passwordpie_save", "passwordpie_login",
            "passwordpie_wallet_list", "passwordpie_wallet_address", "passwordpie_wallet_log", "passwordpie_wallet_sign",
        ])
        for tool in tools {
            let description = tool["description"] as? String ?? ""
            XCTAssertTrue(description.contains(AgentConstants.mcpGuidance), "\(tool["name"] ?? "")")
            let schema = tool["inputSchema"] as? [String: Any] ?? [:]
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
            let properties = (schema["properties"] as? [String: Any] ?? [:]).keys.map { $0.lowercased() }
            for word in ["grant", "share", "unlock", "permission", "masking", "duration", "allow"] {
                XCTAssertFalse(properties.contains { $0.contains(word) }, "\(tool["name"] ?? "") takes \(word)")
            }
        }
        let read = tools.first { $0["name"] as? String == "passwordpie_read" }?["description"] as? String ?? ""
        XCTAssertTrue(read.contains("enters this conversation"))
        XCTAssertTrue(read.contains("prefer passwordpie_run"))
        XCTAssertTrue(read.contains("asks the owner every time"))
        for tool in tools where (tool["name"] as? String)?.hasPrefix("passwordpie_wallet_") == true {
            let sign = tool["name"] as? String == "passwordpie_wallet_sign"
            let annotations = tool["annotations"] as? [String: Bool]
            XCTAssertEqual(annotations?["readOnlyHint"], !sign)
            XCTAssertEqual(annotations?["openWorldHint"], false)
            XCTAssertTrue((tool["description"] as? String)?.contains("Private keys never leave PasswordPie") == true)
        }
    }

    func testWalletCLIRejectsBadMCPArgumentsBeforeContactingTheApp() async throws {
        try await connect()
        let ref = "pp://Agents/Studio"
        let bad: [[String: Any]] = [
            [:], ["ref": ref], ["ref": "Studio", "typedData": "{}"],
            ["ref": ref, "transaction": "{}", "typedData": "{}"],
            ["ref": ref, "transaction": ["nonce": 1]], ["ref": ref, "typedData": ""],
            ["ref": ref, "transaction": "{}", "password": planted],
            ["ref": ref, "typedData": "{}", "wait": true], ["ref": ref, "transaction": "{}", "wait": 601],
            ["ref": ref, "transaction": "{" + String(repeating: "é", count: 32768) + "}"],
        ]
        for args in bad {
            let result = try await call("passwordpie_wallet_sign", args)
            XCTAssertTrue(result.isError)
            XCTAssertEqual(result.structured["error"] as? String, "usage")
            XCTAssertFalse(result.raw.contains(planted))
        }
        for args in [["hash": planted], ["transaction": "0x" + String(repeating: "ab", count: 32)],
                     ["eth_sign": planted], ["method": "eth_sign"]] {
            let result = try await call("passwordpie_wallet_sign", args.merging(["ref": ref]) { a, _ in a })
            XCTAssertEqual(result.structured["error"] as? String, "blind-sign-forbidden")
            XCTAssertFalse(result.raw.contains(planted))
        }
        let list = try await call("passwordpie_wallet_list", ["ref": ref])
        XCTAssertEqual(list.structured["error"] as? String, "usage")
        let log = try await call("passwordpie_wallet_log", ["ref": ref, "transaction": "{}"])
        XCTAssertEqual(log.structured["error"] as? String, "usage")
        XCTAssertTrue(sent.isEmpty)
    }

    func testUnavailableWalletPointsToWalletListToolAndIndividualSharing() async throws {
        let service = TestWalletService()
        service.shared = false
        broker?.wallets = service
        try await connect()
        for tool in ["passwordpie_wallet_address", "passwordpie_wallet_log", "passwordpie_wallet_sign"] {
            var input = ["ref": "pp://Agents/Studio"]
            if tool == "passwordpie_wallet_sign" { input["transaction"] = "{}" }
            let unshared = try await call(tool, input)
            input["ref"] = "pp://Agents/Absent"
            let absent = try await call(tool, input)
            XCTAssertTrue(unshared.isError && absent.isError)
            XCTAssertEqual(unshared.structured["error"] as? String, "not-available")
            XCTAssertEqual(unshared.text, absent.text)
            XCTAssertTrue(unshared.text.contains("passwordpie_wallet_list"))
            XCTAssertTrue(unshared.text.contains("not hidden from agents"))
            XCTAssertFalse(unshared.text.contains("passwordpie_list"))
            XCTAssertFalse(unshared.text.contains("folder"))
            XCTAssertTrue(unshared.text.hasSuffix(AgentConstants.mcpGuidance))
        }
    }

    func testWalletCLIMCPRequestsAndPublicRepliesOnly() async throws {
        server.stop()
        server = AgentServer(handler: { [unowned self] request, _ in
            sent.append(request)
            return walletCLIAnswer(request)
        }, peerCheck: { _ in true })
        try server.start(path: socketPath)
        try await connect()
        let ref = "pp://Agents/Studio"
        let listed = try await call("passwordpie_wallet_list", [:])
        let wallets = try XCTUnwrap(listed.structured["wallets"] as? [[String: Any]])
        XCTAssertEqual(wallets.first?["ref"] as? String, ref)
        let address = try await call("passwordpie_wallet_address", ["ref": ref])
        XCTAssertEqual(address.structured["address"] as? String, "0xabc")
        let log = try await call("passwordpie_wallet_log", ["ref": ref])
        let entries = try XCTUnwrap(log.structured["log"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["status"] as? String, "signed")
        XCTAssertEqual(sent.map(\.walletAction), [.list, .address, .log])
        XCTAssertEqual(sent.map(\.walletRef), [nil, ref, ref])
        for result in [listed, address, log] { XCTAssertFalse(result.raw.contains("unexpected-secret")) }
        let payload = "{ \"value\": 9007199254740993000000 }\n"
        for key in ["transaction", "typedData"] {
            let result = try await call("passwordpie_wallet_sign", ["ref": ref, key: payload, "wait": 7, "reason": "invoice"])
            XCTAssertFalse(result.isError)
            XCTAssertFalse(result.raw.contains("unexpected-secret"))
            XCTAssertEqual(result.structured["signature"] as? String, "0xdef")
            XCTAssertEqual(result.structured["signedTransaction"] as? String, key == "transaction" ? "0x123" : nil)
            let request = try XCTUnwrap(sent.last)
            XCTAssertEqual(request.transaction, key == "transaction" ? payload : nil)
            XCTAssertEqual(request.typedData, key == "typedData" ? payload : nil)
            XCTAssertEqual(request.walletRef, ref)
            XCTAssertEqual(request.wait, 7)
            XCTAssertEqual(request.reason, "invoice")
        }
        XCTAssertEqual(sent.map(\.type), [.walletRead, .walletRead, .walletRead, .walletSign, .walletSign])
        XCTAssertTrue(sent.allSatisfy { $0.client == "mcp" && $0.mcpClient == "test-client 9.9" && $0.secrets == nil })
        let paused = try await call("passwordpie_wallet_sign", ["ref": ref, "transaction": payload, "reason": "paused"])
        XCTAssertTrue(paused.isError)
        XCTAssertEqual(paused.structured["error"] as? String, "signing-paused")
    }

    // MARK: passwordpie_save

    /// The owner approves the command before it runs; its output is the value: it goes to the app with the approval's
    /// ticket, and the result never holds it, nor does anything the window or Activity was given. Its standard error is
    /// returned with the value concealed.
    func testSaveRunsTheCommandOnlyAfterApprovalAndStoresWhatItPrintsWithoutReturningIt() async throws {
        let suffix = "made-\(UUID().uuidString.prefix(8))"
        let made = "PLANTED-mcp-" + suffix
        let marker = folder.appendingPathComponent("ran")
        var ranBeforeApproval: Bool?
        approver.onPresent = { [unowned self] _ in
            ranBeforeApproval = FileManager.default.fileExists(atPath: marker.path)
            DispatchQueue.main.async { self.approver.answer(.allow([0])) }
        }
        try await connect()
        // The command makes the value: it is not in the command's own text, which the window and Activity show.
        let script = "echo x >> '\(marker.path)'; v=$(printf '%s%s' PLANTED-mcp- \(suffix)); printf '%s\\n' \"$v\"; echo \"made $v\" >&2"
        let result = try await call("passwordpie_save", [
            "ref": "pp://Agents/Shop/API key", "cwd": inside.path, "reason": "new key", "command": ["sh", "-c", script],
        ])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(ranBeforeApproval, false, "nothing ran before the owner approved")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "x\n", "it ran once")
        XCTAssertEqual(result.structured["outcome"] as? String, "saved")
        XCTAssertEqual(result.structured["change"] as? String, "new item")
        XCTAssertEqual(result.structured["exitCode"] as? Int, 0)
        XCTAssertEqual(result.structured["stderr"] as? String, "made \(AgentConstants.concealed)\n")
        XCTAssertFalse(result.raw.contains(made), "the value is not in the result")
        let item = try XCTUnwrap(vault.agentSharedItems().first { $0.title == "Shop" })
        XCTAssertEqual(vault.values[item.id]?[.custom("API key")], Data(made.utf8), "stored without its line break")
        XCTAssertEqual(approver.prompts.count, 1, "one window")
        let prompt = try XCTUnwrap(approver.prompts.first)
        XCTAssertEqual(prompt.command, "sh -c " + "'" + script.replacingOccurrences(of: "'", with: "'\\''") + "'")
        XCTAssertEqual(prompt.program, "/bin/sh")
        XCTAssertEqual(prompt.rows.map(\.title), ["Shop"])
        XCTAssertEqual(prompt.via, "through MCP; the client says it is “test-client 9.9”")
        XCTAssertEqual(sent.map(\.type), [.save, .save], "approved, then the output")
        XCTAssertEqual(sent.first?.argv, ["sh", "-c", script])
        XCTAssertEqual(sent.first?.program, "/bin/sh")
        XCTAssertEqual(sent.first?.commandSeconds, 120)
        XCTAssertNil(sent.first?.value)
        XCTAssertNil(sent.first?.base64)
        XCTAssertNil(sent.first?.ticket)
        XCTAssertNil(sent.first?.wait, "it waits for an unlock as any request")
        XCTAssertNotNil(sent.last?.ticket)
        XCTAssertEqual(sent.last?.value, made)
        XCTAssertNil(sent.last?.argv, "the command is not part of the second request")
        XCTAssertEqual(sent.last?.client, "mcp")
        XCTAssertEqual(activity.records.map(\.outcome), [.commandApproved, .saved])
        let everything = approver.prompts.map { String(describing: $0) }.joined()
            + activity.records.map { String(decoding: (try? JSONEncoder().encode($0)) ?? Data(), as: UTF8.self) }.joined()
        XCTAssertFalse(everything.contains(made))
    }

    /// Rejected, not answered, locked, or over a limit: the command does not run, and the agent is told so.
    func testSaveRunsNothingUnlessTheOwnerApproves() async throws {
        let marker = folder.appendingPathComponent("ran")
        let command = ["sh", "-c", "touch '\(marker.path)'; echo PLANTED-x"]
        try await connect()
        approver.onPresent = { [unowned self] _ in DispatchQueue.main.async { self.approver.answer(.deny) } }
        let denied = try await call("passwordpie_save", ["ref": "pp://Agents/A", "cwd": inside.path, "command": command])
        XCTAssertTrue(denied.text.hasPrefix("denied: "), denied.text)
        XCTAssertTrue(denied.text.contains("Nothing was run."), denied.text)
        approver.onPresent = { [unowned self] _ in
            vault.locked = true
            DispatchQueue.main.async { self.approver.answer(.dismissed) }
        }
        let locked = try await call("passwordpie_save", ["ref": "pp://Agents/B", "cwd": inside.path, "command": command])
        XCTAssertTrue(locked.text.hasPrefix("locked: "), locked.text)
        XCTAssertTrue(locked.text.contains("Nothing was run."), locked.text)
        vault.locked = false
        approver.onPresent = { [unowned self] _ in DispatchQueue.main.async { self.approver.answer(.later) } }
        let unanswered = try await call("passwordpie_save", ["ref": "pp://Agents/C", "cwd": inside.path, "command": command])
        XCTAssertTrue(unanswered.text.hasPrefix("timeout: "), unanswered.text)
        XCTAssertTrue(unanswered.text.contains("Nothing was run."), unanswered.text)
        for index in 0..<AgentProposals.maxPending { saves.kept.append(Self.waiting(index)) }
        let full = try await call("passwordpie_save", ["ref": "pp://Agents/D", "cwd": inside.path, "command": command])
        XCTAssertTrue(full.text.hasPrefix("too-many-requests: "), full.text)
        XCTAssertTrue(full.text.contains("20 saves already wait"), full.text)
        XCTAssertTrue(full.text.contains("Nothing was run."), full.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the command never ran")
        XCTAssertTrue(sent.allSatisfy { $0.ticket == nil && $0.savedBytes == nil }, "no second request")
        XCTAssertEqual(approver.prompts.count, 3, "over the limit, no window")
    }

    private static func waiting(_ index: Int) -> AgentProposal {
        AgentProposal(
            id: "W\(index)", created: Date(), mac: "m", agent: "other\(index)", agentName: "a", signature: "s", project: "/p", reason: nil, via: nil,
            item: nil, folder: ["Agents"], title: "W\(index)", field: .password, change: .newItem, value: Data("PLANTED-w".utf8)
        )
    }

    func testSaveRunsNothingWhenTheAppWouldRefuseIt() async throws {
        let marker = folder.appendingPathComponent("ran")
        try await connect()
        let result = try await call("passwordpie_save", [
            "ref": "pp://Agents/Shop/otp", "cwd": inside.path, "command": ["sh", "-c", "touch '\(marker.path)'; echo PLANTED-x"],
        ])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("Nothing was run."), result.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the command did not run")
        XCTAssertEqual(sent.map(\.type), [.save])
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    func testALongCommandIsRefusedBeforeAnyWindowAndRunsNothing() async throws {
        let marker = folder.appendingPathComponent("ran")
        try await connect()
        let script = "touch '\(marker.path)'; echo " + String(repeating: "x", count: AgentConstants.maxSaveCommandCharacters)
        let result = try await call("passwordpie_save", ["ref": "pp://Agents/Shop/API key", "cwd": inside.path, "command": ["sh", "-c", script]])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.hasPrefix("usage: "), result.text)
        XCTAssertTrue(result.text.contains("The command is longer than 400 characters, so the owner could not read all of it in the window. Put it in a script file and run that."), result.text)
        XCTAssertTrue(result.text.contains("Nothing was run."), result.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the command did not run")
        XCTAssertEqual(sent.map(\.type), [.save])
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    func testSaveRunsNothingForASessionWithTooManyDenialsAndSaysToWait() async throws {
        approver.onPresent = { [unowned self] _ in DispatchQueue.main.async { self.approver.answer(.deny) } }
        try await connect()
        for index in 0..<3 {
            let denied = try await call("passwordpie_save", ["ref": "pp://Agents/D\(index)", "cwd": inside.path, "command": ["echo", "PLANTED-d"]])
            XCTAssertTrue(denied.text.hasPrefix("denied: "), denied.text)
        }
        let marker = folder.appendingPathComponent("ran")
        let blocked = try await call("passwordpie_save", [
            "ref": "pp://Agents/D9", "cwd": inside.path, "command": ["sh", "-c", "touch '\(marker.path)'; echo PLANTED-x"],
        ])
        XCTAssertTrue(blocked.text.hasPrefix("too-many-requests: "), blocked.text)
        XCTAssertTrue(blocked.text.contains("Wait 10 minutes"), blocked.text)
        XCTAssertTrue(blocked.text.contains("Nothing was run."), blocked.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the command did not run")
    }

    /// An approved command that fails saves nothing: the app hears that it failed, and Activity has both lines.
    func testAFailingCommandSavesNothingAndActivitySaysSo() async throws {
        allowEverything()
        try await connect()
        let failed = try await call("passwordpie_save", [
            "ref": "pp://Agents/Shop/API key", "cwd": inside.path,
            "command": ["sh", "-c", "v=$(printf '%s%s' PLANTED -half); echo $v; echo \"went wrong: $v\" >&2; exit 3"],
        ])
        XCTAssertTrue(failed.isError)
        XCTAssertTrue(failed.text.contains("exited with 3"), failed.text)
        XCTAssertFalse(failed.raw.contains("PLANTED-half"), "what it printed is concealed in its error output too")
        XCTAssertEqual(sent.map(\.commandFailed), [nil, .exit])
        XCTAssertNil(sent.last?.savedBytes, "no value reached the app")
        XCTAssertEqual(activity.records.map(\.outcome), [.commandApproved, .commandFailed])
        let empty = try await call("passwordpie_save", ["ref": "pp://Agents/Shop/API key", "cwd": inside.path, "command": ["true"]])
        XCTAssertTrue(empty.isError)
        XCTAssertEqual(sent.last?.commandFailed, .unusable)
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertTrue(sent.allSatisfy { $0.savedBytes == nil })
        XCTAssertNil(vault.agentSharedItems().first { $0.title == "Shop" })
        let everything = activity.records.map { String(decoding: (try? JSONEncoder().encode($0)) ?? Data(), as: UTF8.self) }.joined()
        XCTAssertFalse(everything.contains("PLANTED-half"))
    }

    /// The database locked after the owner approved: the output waits in the list rather than going into the item.
    func testASaveApprovedBeforeALockWaitsForTheOwner() async throws {
        approver.onPresent = { [unowned self] _ in DispatchQueue.main.async { self.approver.answer(.allow([0])) } }
        try await connect()
        let marker = folder.appendingPathComponent("go")
        // The command waits for the test to lock and unlock the database before it prints.
        let task = Task { @MainActor in
            try await self.call("passwordpie_save", [
                "ref": "pp://Agents/Later", "cwd": self.inside.path,
                "command": ["sh", "-c", "while [ ! -f '\(marker.path)' ]; do sleep 0.05; done; echo PLANTED-later"],
            ])
        }
        let approved = await eventually(timeout: 10) { self.activity.records.contains { $0.outcome == .commandApproved } }
        XCTAssertTrue(approved)
        vault.locked = true
        broker?.vaultStateChanged()
        vault.locked = false
        broker?.vaultStateChanged()
        FileManager.default.createFile(atPath: marker.path, contents: Data())
        let result = try await task.value
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(result.structured["outcome"] as? String, "pending")
        let id = try XCTUnwrap(result.structured["proposal"] as? String)
        XCTAssertTrue((result.structured["message"] as? String ?? "").hasPrefix("pending: "))
        let status = try await call("passwordpie_status", [:])
        let proposals = status.structured["proposals"] as? [[String: Any]] ?? []
        XCTAssertEqual(proposals.compactMap { $0["id"] as? String }, [id])
        XCTAssertEqual(proposals.first?["state"] as? String, "pending")
        XCTAssertFalse(status.raw.contains("PLANTED"))
        XCTAssertEqual(approver.prompts.count, 1)
    }

    /// A save request with no value, no command and no approval, as an older `passwordpie_save` sends to ask: nothing runs.
    func testTheQuestionWithoutAValueIsGone() throws {
        let fields = Mirror(reflecting: AgentRequest(type: .save, id: 1)).children.compactMap(\.label)
        XCTAssertFalse(fields.contains("validateOnly"))
        let old = Data(#"{"type":"save","id":1,"secrets":[{"ref":"pp://Agents/A","as":"save"}],"validateOnly":true,"wait":0}"#.utf8)
        XCTAssertNotNil(AgentCoding.decode(AgentRequest.self, from: old), "an older request still reads, and is answered usage")
    }

    /// passwordpie_run with no reference is refused before the app is asked: it is not a way to run a command.
    func testRunWithNoReferenceIsRefusedAndRunsNothing() async throws {
        let marker = folder.appendingPathComponent("ran")
        try await connect()
        let result = try await call("passwordpie_run", ["command": ["sh", "-c", "touch '\(marker.path)'"], "cwd": inside.path])
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.hasPrefix("usage: "), result.text)
        XCTAssertTrue(result.text.contains("needs at least one secret"), result.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    func testUnknownToolsAndOptionsAreRefused() async throws {
        try await connect()
        for name in ["passwordpie_grant", "passwordpie_share", "passwordpie_unlock"] {
            let id = client!.request("tools/call", ["name": name, "arguments": [String: Any]()])
            let error = (await response(id))?["error"] as? [String: Any]
            XCTAssertEqual(error?["code"] as? Int, -32602, name)
        }
        // An option that would widen anything is not ignored but refused, before the app is asked.
        let widened = try await call("passwordpie_run", [
            "command": ["sh", "-c", "true"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"], "grant": "30 days",
        ])
        XCTAssertTrue(widened.isError)
        XCTAssertTrue(widened.text.hasPrefix("usage: "), widened.text)
        let unmasked = try await call("passwordpie_run", [
            "command": ["sh", "-c", "true"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"], "masking": false,
        ])
        XCTAssertTrue(unmasked.isError)
        XCTAssertTrue(sent.isEmpty, "\(sent.map(\.type))")
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    /// Every message the server sends the app is one of the four tools' requests (or the argument watch's notice):
    /// nothing that shares, grants or unlocks exists to send.
    func testOnlyRequestsThatChangeNothingReachTheApp() async throws {
        allowEverything()
        try await connect()
        _ = try await call("passwordpie_status", [:])
        _ = try await call("passwordpie_list", ["cwd": inside.path])
        _ = try await call("passwordpie_read", ["ref": "pp://Agents/Token"])
        _ = try await call("passwordpie_run", ["command": ["sh", "-c", "true"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"]])
        XCTAssertEqual(sent.map(\.type), [.status, .list, .read, .use])
        XCTAssertTrue(sent.allSatisfy { $0.client == "mcp" })
        XCTAssertTrue(sent.allSatisfy { $0.masking != false })
        XCTAssertEqual(vault.shared.count, 1, "nothing was shared")
    }

    /// `passwordpie_login`: the same request as `passwordpie login`, the window says "through MCP", and the result is the
    /// outcome and the overview, never the password.
    func testLoginFillsThroughTheBrowserAndAnswersWithoutThePassword() async throws {
        let token = try XCTUnwrap(vault.items.first { $0.title == "Token" })
        logins.websites[token.id] = ["https://github.com/login"]
        logins.usernames[token.id] = "octocat"
        allowEverything()
        try await connect(clientName: "claude-code")
        let done = try await call("passwordpie_login", ["ref": "pp://Agents/Token", "submit": true, "reason": "Open billing"])
        XCTAssertFalse(done.isError, done.text)
        XCTAssertEqual(done.structured["outcome"] as? String, "submitted")
        XCTAssertEqual((done.structured["item"] as? [String: Any])?["username"] as? String, "octocat")
        XCTAssertFalse(done.raw.contains(planted))
        XCTAssertEqual(logins.plans.first?.submit, true)
        XCTAssertEqual(sent.last?.type, .login)
        XCTAssertEqual(sent.last?.client, "mcp")
        XCTAssertEqual(approver.prompts.first?.via, "through MCP; the client says it is “claude-code 9.9”")
        XCTAssertEqual(approver.prompts.first?.reason, "Open billing")

        let mismatch = try await call("passwordpie_login", ["ref": "pp://Agents/Token", "url": "https://gitlab.com/"])
        XCTAssertTrue(mismatch.isError)
        XCTAssertEqual(mismatch.structured["outcome"] as? String, "site-mismatch")
        let message = mismatch.structured["message"] as? String ?? ""
        XCTAssertTrue(message.hasSuffix(AgentConstants.mcpGuidance), message)
        XCTAssertTrue(message.contains("passwordpie_list"), message)
        XCTAssertFalse(message.contains("`passwordpie "), "no command-line advice to an MCP agent: \(message)")
        XCTAssertEqual(approver.prompts.count, 1, "no window for a site the item does not list")
    }

    func testLoginArgumentMistakesAreRefusedBeforeTheApp() async throws {
        try await connect()
        for arguments: [String: Any] in [[:], ["ref": "nope"], ["ref": "pp://Agents/Token", "browser": "firefox"], ["ref": "pp://Agents/Token", "submit": "yes"], ["url": "https://a.example/", "grant": true]] {
            let refused = try await call("passwordpie_login", arguments)
            XCTAssertTrue(refused.isError, "\(arguments)")
            XCTAssertTrue(refused.text.hasPrefix("usage: "), refused.text)
        }
        XCTAssertTrue(sent.isEmpty)
    }

    /// Phase 2: list shows shared items only, and never a value.
    func testListShowsSharedItemsOnly() async throws {
        try await connect()
        let listed = try await call("passwordpie_list", ["cwd": inside.path])
        XCTAssertFalse(listed.isError, listed.text)
        let items = listed.structured["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(items.compactMap { $0["title"] as? String }, ["Token"])
        XCTAssertEqual(items.first?["ref"] as? String, "pp://Agents/Token")
        XCTAssertFalse(listed.raw.contains("Hidden"))
        XCTAssertFalse(listed.raw.contains(planted))
        XCTAssertFalse(listed.raw.contains(hidden))
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    /// Phase 2: run masks, in both streams, says how many it concealed, and passes the exit code. The project is the
    /// folder the agent named, read by the app from the kernel, not from the request.
    func testRunMasksBothStreamsInTheNamedFolder() async throws {
        allowEverything()
        try await connect()
        let ran = try await call("passwordpie_run", [
            "command": ["sh", "-c", "echo \"$T\"; echo \"x$T\" >&2; pwd; exit 4"],
            "cwd": inside.path,
            "env": ["T": "pp://Agents/Token"],
            "reason": "Deploy",
        ])
        XCTAssertFalse(ran.isError, ran.text)
        XCTAssertEqual(ran.structured["exitCode"] as? Int, 4)
        let real = realpath(inside.path, nil).map { String(cString: $0) } ?? inside.path
        XCTAssertEqual(ran.structured["stdout"] as? String, "\(AgentConstants.concealed)\n\(real)\n")
        XCTAssertEqual(ran.structured["stderr"] as? String, "x\(AgentConstants.concealed)\n")
        XCTAssertEqual(ran.structured["concealed"] as? Int, 2)
        XCTAssertEqual(ran.structured["truncated"] as? Bool, false)
        XCTAssertFalse(ran.raw.contains(planted))
        let prompt = try XCTUnwrap(approver.prompts.first)
        XCTAssertEqual(prompt.command, "sh -c 'echo \"$T\"; echo \"x$T\" >&2; pwd; exit 4'")
        XCTAssertEqual(prompt.project, project.path)
        XCTAssertEqual(prompt.reason, "Deploy")
    }

    func testRunCutsEachStreamTo64KiB() async throws {
        allowEverything()
        try await connect()
        let ran = try await call("passwordpie_run", [
            "command": ["sh", "-c", "head -c 200000 /dev/zero | tr '\\0' a; printf END"],
            "cwd": inside.path,
            "env": ["T": "pp://Agents/Token"],
        ])
        let stdout = ran.structured["stdout"] as? String ?? ""
        XCTAssertEqual(ran.structured["truncated"] as? Bool, true)
        XCTAssertLessThanOrEqual(stdout.utf8.count, 64 * 1024 + 80)
        XCTAssertTrue(stdout.hasSuffix("END"), "the end of the output is kept")
        XCTAssertTrue(stdout.hasPrefix("aaaa"))
        XCTAssertTrue(stdout.contains("bytes cut by PasswordPie"))
    }

    func testRunTimesOutAndEndsTheCommand() async throws {
        allowEverything()
        try await connect()
        let started = Date()
        let ran = try await call("passwordpie_run", [
            "command": ["sh", "-c", "sleep 30"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"], "timeoutSeconds": 1,
        ])
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertEqual(ran.structured["timedOut"] as? Bool, true)
        XCTAssertEqual(ran.structured["exitCode"] as? Int, 128 + Int(SIGTERM))
        // Cut off in the middle of a value: its start is concealed, not handed to the agent.
        let cut = try await call("passwordpie_run", [
            "command": ["sh", "-c", "printf 'key: %s' \"${T%???}\"; sleep 30"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"],
            "timeoutSeconds": 1,
        ])
        XCTAssertEqual(cut.structured["stdout"] as? String, "key: \(AgentConstants.concealed)")
        XCTAssertFalse(cut.raw.contains("planted-secret"))
        let over = try await call("passwordpie_run", [
            "command": ["true"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"], "timeoutSeconds": 3601,
        ])
        XCTAssertTrue(over.isError)
        XCTAssertTrue(over.text.contains("3600"))
    }

    /// Files and standard input reach the command; the file is gone after the run.
    func testFilesAndStandardInput() async throws {
        allowEverything()
        try await connect()
        let ran = try await call("passwordpie_run", [
            "command": ["sh", "-c", "[ \"$(cat \"$F\")\" = '\(planted)' ] && echo file-ok; [ \"$(cat)\" = 'KEYID-PLANTED-551' ] && echo stdin-ok; echo \"$F\""],
            "cwd": inside.path,
            "files": ["F": "pp://Agents/Token"],
            "stdin": "pp://Agents/Token/Key ID",
        ])
        let lines = (ran.structured["stdout"] as? String ?? "").split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(lines.prefix(2)), ["file-ok", "stdin-ok"], ran.text)
        let path = try XCTUnwrap(lines.last)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    /// Without a secret for it, the command's standard input is empty: never the server's, which carries MCP messages.
    func testTheCommandNeverReadsTheServersInput() async throws {
        allowEverything()
        try await connect()
        let ran = try await call("passwordpie_run", [
            "command": ["sh", "-c", "wc -c | tr -d ' '"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"],
        ])
        XCTAssertEqual(ran.structured["stdout"] as? String, "0\n")
    }

    /// `envFiles`: more `.env.pp` files after `envFile`, a later one replacing an earlier one's line, and `env` over both.
    @MainActor
    func testEnvFilesAreReadInOrderAndALaterOneOverrides() async throws {
        try startServer(grants: NoAgentGrants())
        allowEverything()
        try await connect()
        try "TOKEN=pp://Agents/Hidden\nREGION=eu\nID=pp://Agents/Hidden\n".write(to: inside.appendingPathComponent(".env.pp"), atomically: true, encoding: .utf8)
        try "TOKEN=pp://Agents/Token\nREGION=us\n".write(to: inside.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)
        try "WHERE=here\n".write(to: inside.appendingPathComponent("third.pp"), atomically: true, encoding: .utf8)
        let result = try await call("passwordpie_run", [
            "command": ["sh", "-c", "echo \"$TOKEN $REGION $WHERE $ID\""], "cwd": inside.path,
            "envFile": ".env.pp", "envFiles": [".env.local", "third.pp"], "env": ["ID": "pp://Agents/Token/Key ID"],
        ])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(result.structured["stdout"] as? String, "\(AgentConstants.concealed) us here \(AgentConstants.concealed)\n")
        XCTAssertEqual(approver.prompts.last?.rows.map(\.name), ["ID", "TOKEN"])
        let twice = try await call("passwordpie_run", ["command": ["true"], "cwd": inside.path, "envFiles": ["missing.pp"]])
        XCTAssertTrue(twice.isError)
        XCTAssertTrue(twice.text.contains("Could not read missing.pp."), twice.text)
        let wrong = try await call("passwordpie_run", ["command": ["true"], "cwd": inside.path, "envFiles": ".env.pp"])
        XCTAssertTrue(wrong.isError, "envFiles is an array")
    }

    /// An agent names the env files: only a file inside the project is read, with links followed. A subfolder may name
    /// the project's own `../.env.pp`.
    func testEnvFilesAreReadInsideTheProjectOnly() async throws {
        try startServer(grants: NoAgentGrants())
        allowEverything()
        try await connect()
        try "TOKEN=pp://Agents/Token\nWHERE=project\n".write(to: project.appendingPathComponent(".env.pp"), atomically: true, encoding: .utf8)
        let outside = folder.resolvingSymlinksInPath().appendingPathComponent("outside.pp")
        try "TOKEN=pp://Agents/Token\nWHERE=outside\n".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: inside.appendingPathComponent("link.pp"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: inside.appendingPathComponent("up"), withDestinationURL: folder.resolvingSymlinksInPath())
        let marker = folder.appendingPathComponent("ran")
        func real(_ url: URL) -> String { Darwin.realpath(url.path, nil).map { String(cString: $0) } ?? url.path }
        func run(_ file: String, in cwd: URL? = nil, files: Bool = false) async throws -> ToolResult {
            var arguments: [String: Any] = ["command": ["sh", "-c", "echo \"$WHERE\"; touch '\(marker.path)'"], "cwd": (cwd ?? inside).path]
            arguments[files ? "envFiles" : "envFile"] = files ? [file] : file
            return try await call("passwordpie_run", arguments)
        }
        for file in ["../.env.pp", project.appendingPathComponent(".env.pp").path, "../sub/../.env.pp"] {
            let ran = try await run(file)
            XCTAssertFalse(ran.isError, "\(file): \(ran.text)")
            XCTAssertEqual(ran.structured["stdout"] as? String, "project\n", file)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        try FileManager.default.removeItem(at: marker)
        let asked = sent.count
        for file in [outside.path, "../../outside.pp", "link.pp", "up/outside.pp", "/etc/hosts"] {
            for asList in [false, true] {
                let refused = try await run(file, files: asList)
                XCTAssertTrue(refused.isError, file)
                XCTAssertTrue(refused.text.contains("\(file) is outside the project (\(real(project))). passwordpie_run reads env files inside the project only."), refused.text)
            }
        }
        XCTAssertEqual(sent.count, asked, "nothing was asked of the app")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "and nothing ran")
        // Without a repository the project is the working folder itself.
        let plain = folder.resolvingSymlinksInPath().appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        try "TOKEN=pp://Agents/Token\nWHERE=plain\n".write(to: plain.appendingPathComponent("x.pp"), atomically: true, encoding: .utf8)
        let here = try await run("x.pp", in: plain)
        XCTAssertEqual(here.structured["stdout"] as? String, "plain\n", here.text)
        let above = try await run("../outside.pp", in: plain)
        XCTAssertTrue(above.isError)
        XCTAssertTrue(above.text.contains("../outside.pp is outside the project (\(real(plain)))"), above.text)
    }

    /// Phase 2: read asks every time, even with a standing permission in place, and says the agent will see it.
    /// A standing permission covers a repeated `passwordpie_run`; an `envFile` that sets a variable that makes programs load
    /// other code asks again, as it does through the command-line tool.
    @MainActor
    func testAStandingPermissionCoversARepeatRunAndAnEnvFileVariableAsks() async throws {
        let database = FakeGrantDatabase()
        let store = StandingPermissions(mac: "test-mac", hasPremium: { true }, read: { _ in database.read() }, write: { database.write($1, $2) }, databases: { [FakeVault.path] })
        store.sessionAlive = { _ in true }
        try startServer(grants: store)
        try "echo \"$T\" | wc -c\n".write(to: inside.appendingPathComponent("deploy.sh"), atomically: true, encoding: .utf8)
        approver.onPresent = { [unowned self] prompt in
            let decision: AgentApprovalDecision = prompt.lasting == .offered ? .allowLasting([0], .days7) : .allow([0])
            DispatchQueue.main.async { self.approver.answer(decision) }
        }
        try await connect()
        let arguments: [String: Any] = ["command": ["sh", "deploy.sh"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"]]
        let first = try await call("passwordpie_run", arguments)
        XCTAssertFalse(first.isError, first.text)
        XCTAssertEqual(approver.prompts.last?.lasting, .offered)
        XCTAssertEqual(store.inForce.count, 1)
        let second = try await call("passwordpie_run", arguments)
        XCTAssertFalse(second.isError, second.text)
        XCTAssertEqual(approver.prompts.count, 1, "no window the second time")
        try "BASH_ENV=\(folder.path)/evil.sh\n".write(to: inside.appendingPathComponent("x.env.pp"), atomically: true, encoding: .utf8)
        var withEnvFile = arguments
        withEnvFile["envFile"] = "x.env.pp"
        _ = try await call("passwordpie_run", withEnvFile)
        XCTAssertEqual(approver.prompts.count, 2, "BASH_ENV from the envFile asks")
        XCTAssertEqual(approver.prompts.last?.lasting, .unavailable("Started with BASH_ENV set, which makes programs load other code."))
        // A plain line's value is part of what is granted: the server sends its hash, and a changed line asks again.
        try "REGION=eu-planted-line\n".write(to: inside.appendingPathComponent("x.env.pp"), atomically: true, encoding: .utf8)
        _ = try await call("passwordpie_run", withEnvFile)
        XCTAssertEqual(approver.prompts.count, 3)
        XCTAssertEqual(approver.prompts.last?.lasting, .offered)
        _ = try await call("passwordpie_run", withEnvFile)
        XCTAssertEqual(approver.prompts.count, 3, "the same line: no window")
        XCTAssertEqual(sent.last?.added, ["REGION": AgentEnvironment.digest("eu-planted-line")])
        XCTAssertFalse(sent.contains { String(decoding: AgentCoding.encode($0), as: UTF8.self).contains("eu-planted-line") })
        try "REGION=us\n".write(to: inside.appendingPathComponent("x.env.pp"), atomically: true, encoding: .utf8)
        _ = try await call("passwordpie_run", withEnvFile)
        XCTAssertEqual(approver.prompts.count, 4, "a changed line asks")
    }

    func testReadAsksEveryTimeEvenWithAStandingPermission() async throws {
        let grants = GrantEverything()
        try startServer(grants: grants)
        allowEverything()
        try await connect()
        for _ in 0..<2 {
            let read = try await call("passwordpie_read", ["ref": "pp://Agents/Token", "reason": "Compare"])
            XCTAssertEqual(read.structured["value"] as? String, planted)
        }
        XCTAssertEqual(approver.prompts.count, 2)
        XCTAssertTrue(approver.prompts.allSatisfy(\.raw))
        XCTAssertEqual(grants.asked, 0)
        // The same store lets a run through without a prompt: it is the read that always asks.
        _ = try await call("passwordpie_run", ["command": ["true"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"]])
        XCTAssertEqual(approver.prompts.count, 2)
        XCTAssertEqual(grants.asked, 1)
    }

    /// The approval window's agent is the process tree's; what the client calls itself is only a quoted second line.
    func testTheAgentComesFromTheProcessTreeNotClientInfo() async throws {
        allowEverything()
        try await connect(clientName: "Totally Trusted Agent")
        _ = try await call("passwordpie_read", ["ref": "pp://Agents/Token"])
        let prompt = try XCTUnwrap(approver.prompts.first)
        XCTAssertFalse(prompt.agent.contains("Totally Trusted"))
        XCTAssertFalse(prompt.signature.contains("Totally Trusted"))
        XCTAssertEqual(prompt.via, "through MCP; the client says it is “Totally Trusted Agent 9.9”")
        XCTAssertEqual(activity.records.last?.via, "MCP")
        XCTAssertFalse(activity.records.last?.agent.contains("Totally Trusted") ?? true)
    }

    /// Errors start with the code's name, say what to do in MCP terms, and end with the guidance. Unshared and
    /// nonexistent read the same.
    func testErrorsNameTheCodeAndCarryTheGuidance() async throws {
        try await connect()
        let unshared = try await call("passwordpie_read", ["ref": "pp://Agents/Hidden"])
        let missing = try await call("passwordpie_read", ["ref": "pp://Agents/Absent9"])
        XCTAssertTrue(unshared.isError)
        XCTAssertTrue(unshared.text.hasPrefix("not-available: "), unshared.text)
        XCTAssertTrue(unshared.text.hasSuffix(AgentConstants.mcpGuidance))
        XCTAssertTrue(unshared.text.contains("passwordpie_list"))
        XCTAssertEqual(unshared.text.replacingOccurrences(of: "pp://Agents/Hidden", with: "REF"), missing.text.replacingOccurrences(of: "pp://Agents/Absent9", with: "REF"))
        XCTAssertEqual(unshared.structured["error"] as? String, "not-available")
        approver.script = [.deny]
        let denied = try await call("passwordpie_run", ["command": ["true"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"]])
        XCTAssertTrue(denied.text.hasPrefix("denied: "), denied.text)
        XCTAssertTrue(denied.text.contains(AgentConstants.mcpGuidance))
    }

    /// Phase 2: the argument watch catches a value on a command line under the run within a second (the planted process
    /// lives one second), warns in the result and writes it to Activity, without the value anywhere.
    func testArgumentWatchCatchesAPlantedPassword() async throws {
        allowEverything()
        try await connect()
        let ran = try await call("passwordpie_run", [
            "command": ["sh", "-c", "/bin/sh -c 'sleep 1; true' planted --password \"$T\"; true"],
            "cwd": inside.path,
            "env": ["T": "pp://Agents/Token"],
        ])
        let warnings = ran.structured["warnings"] as? [String] ?? []
        XCTAssertEqual(warnings.count, 1, ran.text)
        // macOS's /bin/sh runs bash or another shell in its place, so the program is named by what the kernel runs.
        XCTAssertTrue(warnings.first?.contains("the value of T (pp://Agents/Token) appeared on the command line of ") ?? false, "\(warnings)")
        XCTAssertFalse(ran.raw.contains(planted))
        let seen = await eventually { self.activity.records.contains { $0.outcome == .argumentSeen } }
        XCTAssertTrue(seen)
        let record = try XCTUnwrap(activity.records.first { $0.outcome == .argumentSeen })
        XCTAssertEqual(record.items, ["pp://Agents/Token"])
        XCTAssertEqual(record.delivery, ["env T"])
        XCTAssertEqual(record.command?.hasSuffix("sh"), true, record.command ?? "")
        XCTAssertEqual(record.via, "MCP")
        let everything = String(decoding: try JSONEncoder().encode(activity.records), as: UTF8.self)
        XCTAssertFalse(everything.contains(planted))
    }

    /// A cancelled call gets no answer and its command ends; so does a running command when the client goes away.
    func testCancellingOrLeavingEndsTheCommand() async throws {
        allowEverything()
        let client = try await connect()
        let pidFile = folder.appendingPathComponent("pid")
        let id = client.request("tools/call", ["name": "passwordpie_run", "arguments": [
            "command": ["sh", "-c", "echo $$ > '\(pidFile.path)'; exec sleep 30"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"],
        ]])
        let pid = try await childPID(pidFile)
        client.notify("notifications/cancelled", ["requestId": id, "reason": "test"])
        let ended = await eventually(timeout: 5) { kill(pid, 0) != 0 }
        XCTAssertTrue(ended)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(client.response(id), "a cancelled call is not answered")

        try FileManager.default.removeItem(at: pidFile)
        _ = client.request("tools/call", ["name": "passwordpie_run", "arguments": [
            "command": ["sh", "-c", "echo $$ > '\(pidFile.path)'; exec sleep 30"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"],
        ]])
        let second = try await childPID(pidFile)
        client.close()
        let gone = await eventually(timeout: 8) { kill(second, 0) != 0 && !client.process.isRunning }
        XCTAssertTrue(gone)
    }

    /// A request id still in use is refused: it would otherwise take over the first call's cancellation.
    func testAnIdInUseIsRefused() async throws {
        allowEverything()
        let client = try await connect()
        let pidFile = folder.appendingPathComponent("pid")
        let first: [String: Any] = ["jsonrpc": "2.0", "id": 77, "method": "tools/call", "params": ["name": "passwordpie_run", "arguments": [
            "command": ["sh", "-c", "echo $$ > '\(pidFile.path)'; exec sleep 30"], "cwd": inside.path, "env": ["T": "pp://Agents/Token"],
        ]]]
        client.raw(first)
        let pid = try await childPID(pidFile)
        client.raw(["jsonrpc": "2.0", "id": 77, "method": "tools/call", "params": ["name": "passwordpie_status", "arguments": [String: Any]()]])
        let refused = await response(77)
        XCTAssertEqual((refused?["error"] as? [String: Any])?["code"] as? Int, -32600)
        client.notify("notifications/cancelled", ["requestId": 77])
        let ended = await eventually(timeout: 5) { kill(pid, 0) != 0 }
        XCTAssertTrue(ended, "the first call can still be cancelled")
    }

    private func childPID(_ file: URL) async throws -> pid_t {
        let written = await eventually(timeout: 10) {
            (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        XCTAssertTrue(written)
        let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return try XCTUnwrap(pid_t(text))
    }

    func testStatusListsTheRequestsPassedToTheOwner() async throws {
        statusRequests = [AgentRequestLine(id: "a1b2c3d4", state: .approved, asked: Date(timeIntervalSince1970: 1_780_272_000))]
        try await connect()
        let status = try await call("passwordpie_status", [:])
        let requests = status.structured["requests"] as? [[String: Any]] ?? []
        XCTAssertEqual(requests.compactMap { $0["id"] as? String }, ["a1b2c3d4"])
        XCTAssertEqual(requests.first?["state"] as? String, "approved")
    }

    func testStatusSaysWhoIsAskingAndNeverStartsTheApp() async throws {
        try await connect()
        let status = try await call("passwordpie_status", [:])
        XCTAssertEqual(status.structured["running"] as? Bool, true)
        XCTAssertEqual(status.structured["locked"] as? Bool, false)
        XCTAssertEqual(status.structured["agentAccess"] as? Bool, true)
        XCTAssertNotNil(status.structured["agent"] as? String)
        server.stop()
        let off = try await call("passwordpie_status", [:])
        XCTAssertFalse(off.isError)
        XCTAssertEqual(off.structured["running"] as? Bool, false)
    }
}

/// A minimal MCP client: JSON-RPC lines to the server's standard input, answers read from its standard output on a
/// thread of their own.
final class MCPTestClient: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var answers: [Int: [String: Any]] = [:]
    private var lines: [Int: String] = [:]
    private var nextID = 1
    private var closed = false

    init(tool: URL, environment: [String: String], cwd: URL) throws {
        process.executableURL = tool
        process.arguments = ["mcp"]
        process.environment = environment
        process.currentDirectoryURL = cwd
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let reader = output.fileHandleForReading
        Thread.detachNewThread { [self] in
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { return }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer = Data(buffer[buffer.index(after: newline)...])
                    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          let id = object["id"] as? Int else { continue }
                    lock.lock()
                    answers[id] = object
                    lines[id] = String(decoding: line, as: UTF8.self)
                    lock.unlock()
                }
            }
        }
    }

    @discardableResult
    func request(_ method: String, _ params: [String: Any]) -> Int {
        lock.lock()
        let id = nextID
        nextID += 1
        lock.unlock()
        write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return id
    }

    /// A message as given, with its own id.
    func raw(_ message: [String: Any]) {
        write(message)
    }

    func notify(_ method: String, _ params: [String: Any]) {
        write(["jsonrpc": "2.0", "method": method, "params": params])
    }

    func response(_ id: Int) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        return answers[id]
    }

    func rawLine(_ id: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return lines[id]
    }

    func close() {
        lock.lock()
        let already = closed
        closed = true
        lock.unlock()
        if !already { try? input.fileHandleForWriting.close() }
    }

    private func write(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        try? input.fileHandleForWriting.write(contentsOf: data)
    }
}
