#if PP_DIRECT
import AppKit
@testable import PasswordPieAgent
@testable import PasswordPieCore
import SwiftUI
import XCTest
@testable import PasswordPie

/// Tests for the redesigned Preferences > Agents pane: one-click installers, MCP status detection,
/// crypto wallet payment gating & listing, waiting summary formatting, and Light/Dark SwiftUI rendering.
@MainActor
final class AgentsPaneRedesignTests: XCTestCase {
    private var directory: URL!
    private var home: URL!
    private var installers: URL!
    private var socketFolder: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agents-redesign-\(UUID().uuidString)", isDirectory: true)
        home = directory.appendingPathComponent("home", isDirectory: true)
        installers = directory.appendingPathComponent("installers", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installers, withIntermediateDirectories: true)
        socketFolder = URL(fileURLWithPath: "/tmp").appendingPathComponent("ppr-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("Work.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        VaultSession.agentDefaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
        suite = "agents-redesign-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDownWithError() throws {
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        VaultSession.agentDefaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        VaultSession.agentDefaults.removeObject(forKey: VaultSession.agentHintsKey)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: socketFolder)
    }

    private func unlockedSession() -> VaultSession {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.setAgentsMayUse(session.databaseURL.path, true)
        return session
    }

    private func makeAccess(
        session: VaultSession,
        openURL: @escaping @MainActor (URL) -> Bool = { _ in true }
    ) -> AgentAccess {
        AgentAccess(
            session: session,
            defaults: defaults,
            socketPath: socketFolder.appendingPathComponent("a.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"),
            approver: AgentApprovalController(confirmation: AlwaysConfirm(true), show: { _ in {} }),
            confirmation: AlwaysConfirm(true),
            hasPremium: { true },
            mac: "this-mac",
            macName: { "MacBook Pro" },
            linkFolder: directory.appendingPathComponent("bin"),
            homeDirectory: home,
            installerDirectory: installers,
            openURL: openURL
        )
    }

    private func makeWalletEntry(
        title: String,
        network: String,
        dailyLimitMicros: UInt64 = 100_000_000,
        paused: Bool = false,
        quickSign: Bool = true
    ) throws -> VaultEntry {
        var key = try Secp256k1.generatePrivateKey()
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        let keystore = try Web3Keystore.encrypt(privateKey: key, password: "wallet-pw", address: address)
        var wallet = try CryptoWallet(address: address, network: network, dailyLimitMicros: dailyLimitMicros, quickSign: quickSign)
        wallet.paused = paused
        var entry = VaultEntry()
        entry.title = title
        wallet.write(into: &entry, keystore: keystore)
        return entry
    }

    private func saveWallet(_ entry: VaultEntry, into session: VaultSession) async throws -> UUID {
        let error: String? = await withCheckedContinuation { continuation in
            session.saveWallet(entry, replacing: nil, in: session.databaseURL.path, bindingPassword: nil) { problem in
                continuation.resume(returning: problem)
            }
        }
        XCTAssertNil(error)
        return try XCTUnwrap(session.entries.first { $0.title == entry.title && !$0.trashed }?.id)
    }

    private var caller: AgentCaller {
        let agent = AgentProcess(pid: 10, startTime: 1, path: "/usr/local/bin/claude", name: "Claude Code")
        return AgentCaller(
            cli: AgentProcess(pid: 11, startTime: 2, path: "/x/passwordpie", name: "passwordpie"),
            chain: [agent],
            agent: agent,
            sessionKey: "agent:10:1",
            cwd: "/p",
            project: "/p"
        )
    }

    func testWalletPaymentsToggleGatesBrokerAndWithdrawsPendingPrompts() async throws {
        let session = unlockedSession()
        let access = makeAccess(session: session)
        let entry = try makeWalletEntry(title: "Agent Ops", network: "Base")
        let id = try await saveWallet(entry, into: session)
        let shared = await withCheckedContinuation { continuation in
            session.setSharedWithAgents(id, true) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(shared)
        XCTAssertTrue(access.walletPaymentsEnabled)

        var listReq = AgentRequest(type: .walletRead, id: 1)
        listReq.walletAction = .list
        listReq.wait = 0
        let allowed = await access.broker.handle(listReq, from: caller)
        XCTAssertNil(allowed.errorCode)
        XCTAssertEqual(allowed.wallets?.map(\.title), ["Agent Ops"])

        // Turning Crypto payments off blocks walletRead immediately with clear guidance and persists across restarts.
        access.setWalletPaymentsEnabled(false)
        XCTAssertFalse(access.walletPaymentsEnabled)
        XCTAssertFalse(defaults.bool(forKey: AgentConstants.walletPaymentsEnabledKey))
        let blocked = await access.broker.handle(listReq, from: caller)
        XCTAssertEqual(blocked.errorCode, .accessOff)
        XCTAssertEqual(blocked.detail?.contains("Allow agents to request crypto payments"), true)

        let reopened = makeAccess(session: session)
        XCTAssertFalse(reopened.walletPaymentsEnabled)

        // Turning it back on works, and turning it off while a wallet sign prompt is open withdraws it immediately.
        access.setWalletPaymentsEnabled(true)
        let approver = HoldingWalletApprover()
        access.walletService.approver = approver
        var signReq = AgentRequest(type: .walletSign, id: 2)
        signReq.walletRef = "pp://Agent Ops"
        signReq.transaction = #"{"chainId":"8453","nonce":"0","to":"0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913","gasLimit":"65000","maxFeePerGas":"1000000000","maxPriorityFeePerGas":"100000000","value":"0","data":"0x"}"#
        signReq.wait = 0

        let pendingTask = Task { await access.broker.handle(signReq, from: caller) }
        for _ in 0..<200 where approver.presentedID == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(approver.presentedID)
        access.setWalletPaymentsEnabled(false)
        let signAnswer = await pendingTask.value
        XCTAssertEqual(signAnswer.errorCode, .accessOff)
        XCTAssertTrue(approver.withdrawn)
    }

    func testInstallMCPHostDispatchesCursorDeeplinkAndTerminalScripts() throws {
        let session = unlockedSession()
        var opened: [URL] = []
        var openResult = true
        let access = makeAccess(session: session) { url in
            opened.append(url)
            return openResult
        }

        XCTAssertTrue(access.installedMCPHosts.isEmpty)
        let hosts = access.mcpHosts
        XCTAssertEqual(hosts.map(\.kind), [.claudeCode, .codex, .cursor])

        // Cursor uses cursor:// deeplink via LaunchServices openURL.
        access.installMCPHost(hosts[2])
        XCTAssertEqual(opened.last?.scheme, "cursor")
        XCTAssertEqual(access.installNotice, "Opened Cursor to finish installing PasswordPie.")

        // Claude Code writes a 0700 .command launcher script into installerDirectory and opens it.
        access.installMCPHost(hosts[0])
        let claudeURL = try XCTUnwrap(opened.last)
        XCTAssertEqual(claudeURL.deletingLastPathComponent().standardizedFileURL, installers.standardizedFileURL)
        XCTAssertEqual(claudeURL.lastPathComponent, "passwordpie-install-claude.command")
        let claudeScript = try String(contentsOf: claudeURL, encoding: .utf8)
        XCTAssertTrue(claudeScript.contains("claude mcp add --scope user passwordpie"))
        let claudePerms = try FileManager.default.attributesOfItem(atPath: claudeURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(claudePerms, 0o700)
        XCTAssertEqual(access.installNotice, "Opened Terminal to install PasswordPie in Claude Code.")

        // Codex writes a 0700 .command launcher script and opens it.
        access.installMCPHost(hosts[1])
        let codexURL = try XCTUnwrap(opened.last)
        XCTAssertEqual(codexURL.lastPathComponent, "passwordpie-install-codex.command")
        let codexScript = try String(contentsOf: codexURL, encoding: .utf8)
        XCTAssertTrue(codexScript.contains("codex mcp add passwordpie"))

        // Failure path gives a clear fallback notice.
        openResult = false
        access.installMCPHost(hosts[2])
        XCTAssertEqual(access.installNotice, "Could not open Cursor. Copy the snippet instead.")

        // Read-only detection picks up installed configs in homeDirectory.
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        access.refreshMCPStatus()
        XCTAssertEqual(access.installedMCPHosts, [.codex])
    }

    func testAgentWalletsOrderingAndSeparationFromSharedEntries() async throws {
        let session = unlockedSession()
        let access = makeAccess(session: session)
        _ = access

        let unshared = try makeWalletEntry(title: "Reserve", network: "Ethereum", paused: false)
        let paused = try makeWalletEntry(title: "Treasury", network: "Polygon", paused: true)
        let active = try makeWalletEntry(title: "Agent Ops", network: "Base", paused: false)
        _ = try await saveWallet(unshared, into: session)
        let pausedID = try await saveWallet(paused, into: session)
        let activeID = try await saveWallet(active, into: session)

        var login = VaultEntry(groupPath: ["Developer"])
        login.title = "Cloudflare"
        login.password = "cf-secret-123"
        session.saveEditing(login)
        let loginID = try XCTUnwrap(session.entries.first { $0.title == "Cloudflare" }?.id)

        for id in [pausedID, activeID, loginID] {
            let ok = await withCheckedContinuation { continuation in
                session.setSharedWithAgents(id, true) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(ok)
        }

        // Shared active first, then shared paused, then unshared.
        let wallets = session.agentWallets()
        XCTAssertEqual(wallets.map(\.entry.title), ["Agent Ops", "Treasury", "Reserve"])
        XCTAssertEqual(wallets.map(\.shared), [true, true, false])
        // Shared entries under Databases & shared secrets exclude wallets so they are not duplicated.
        XCTAssertEqual(session.agentSharedEntries(in: session.databaseURL.path).map(\.title), ["Cloudflare"])
    }

    func testWaitingSummaryAndShortAddressFormatting() {
        XCTAssertEqual(AgentsPane.shortAddress("0x71C9aB1234567890abcdef123456789049A2"), "0x71C9…49A2")
        XCTAssertEqual(AgentsPane.waitingSummary(saves: 1, requests: []), "1 saved secret")
        let ask = AgentRequestAsk(
            mac: "studio", macName: "Mac Studio", agent: "claude-code", agentName: "Claude Code",
            signature: "signed", longGrants: true, premium: true, project: "/p", command: "deploy.sh",
            program: AgentProgramBinding(program: "/p/deploy.sh", display: "deploy.sh"), secrets: []
        )
        let row = AgentAccess.RequestRow(database: "/tmp/Work.kdbx", record: AgentWaitingRequest(ask: ask, at: Date()))
        XCTAssertEqual(AgentsPane.waitingSummary(saves: 1, requests: [row]), "1 saved secret · 1 request from Mac Studio")
    }

    func testAgentsPaneRendersLightAndDarkModesAtDefaultWindowSize() async throws {
        let session = unlockedSession()
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        let access = makeAccess(session: session)
        access.start()
        defer { access.stop() }

        let active = try makeWalletEntry(title: "Agent Ops", network: "Base", dailyLimitMicros: 100_000_000, paused: false)
        let paused = try makeWalletEntry(title: "Treasury", network: "Polygon", dailyLimitMicros: 50_000_000, paused: true)
        let activeID = try await saveWallet(active, into: session)
        let pausedID = try await saveWallet(paused, into: session)
        for id in [activeID, pausedID] {
            _ = await withCheckedContinuation { continuation in
                session.setSharedWithAgents(id, true) { continuation.resume(returning: $0) }
            }
        }
        var token = VaultEntry(groupPath: ["Agents"])
        token.title = "Cloudflare"
        token.password = "secret-token-value"
        session.saveEditing(token)
        session.setFolderSharedWithAgents(["Agents"], true, in: session.databaseURL.path)

        let ask = AgentRequestAsk(
            mac: "studio", macName: "Mac Studio", agent: "claude-code", agentName: "Claude Code",
            signature: "signed by Anthropic PBC", longGrants: true, premium: true, project: "/Users/me/app",
            command: "npm run deploy", program: AgentProgramBinding(program: "/usr/bin/env", display: "npm run deploy"),
            secrets: []
        )
        _ = await withCheckedContinuation { continuation in
            session.changeAgentCustomData(in: session.databaseURL.path, { data in
                var waiting = AgentWaitingRequests(customData: data)
                waiting.all.append(AgentWaitingRequest(ask: ask, at: Date()))
                waiting.write(into: &data)
                return true
            }, then: { continuation.resume(returning: $0) })
        }
        access.refreshRequests(force: true)

        let navigator = PreferencesNavigator()
        navigator.pane = .agents
        let snapshotDir = ProcessInfo.processInfo.environment["PASSWORDPIE_AGENTS_SNAPSHOT_DIR"]

        for (label, appearanceName, scheme) in [
            ("light", NSAppearance.Name.aqua, ColorScheme.light),
            ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
        ] {
            let root = PreferencesView(session: session, navigator: navigator, agentAccess: access)
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: root)
            host.appearance = NSAppearance(named: appearanceName)
            let size = NSSize(width: 760, height: 960)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 10_000, "\(label) AgentsPane rendered image should be non-empty")
            if let snapshotDir {
                let out = URL(fileURLWithPath: snapshotDir, isDirectory: true)
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                try png.write(to: out.appendingPathComponent("agents-pane-\(label).png"))
            }
        }
    }
}

@MainActor
private final class AlwaysConfirm: OwnerConfirmation {
    let answer: Bool
    init(_ answer: Bool) { self.answer = answer }
    func confirm(reason: String) async -> Bool { answer }
    func cancel() {}
}

@MainActor
private final class HoldingWalletApprover: WalletApprover {
    var presentedID: UUID?
    var withdrawn = false
    private var continuation: CheckedContinuation<WalletApprovalDecision, Never>?

    func present(_ prompt: WalletApproval) async -> WalletApprovalDecision {
        presentedID = prompt.id
        return await withCheckedContinuation { continuation = $0 }
    }

    func withdraw(_ id: UUID) {
        guard presentedID == id else { return }
        withdrawn = true
        continuation?.resume(returning: .dismissed)
        continuation = nil
    }
}
#endif
