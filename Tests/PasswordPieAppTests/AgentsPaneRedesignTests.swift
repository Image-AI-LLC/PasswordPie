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
        openURL: @escaping @MainActor (URL) -> Bool = { _ in true },
        canOpenURL: @escaping @MainActor (URL) -> Bool = { _ in true }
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
            openURL: openURL,
            canOpenURL: canOpenURL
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
        XCTAssertTrue(access.walletPaymentsEnabled)
        XCTAssertFalse(session.isWalletHiddenFromAgents(id), "new wallets default to visible in agent-enabled databases")

        var listReq = AgentRequest(type: .walletRead, id: 1)
        listReq.walletAction = .list
        listReq.wait = 0
        let allowed = await access.broker.handle(listReq, from: caller)
        XCTAssertNil(allowed.errorCode)
        XCTAssertEqual(allowed.wallets?.map(\.title), ["Agent Ops"])

        // Hiding a wallet opts it out of wallet list; showing it again restores visibility.
        let hid = await withCheckedContinuation { continuation in
            session.setWalletHiddenFromAgents(id, true) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(hid)
        XCTAssertTrue(session.isWalletHiddenFromAgents(id))
        let hiddenList = await access.broker.handle(listReq, from: caller)
        XCTAssertNil(hiddenList.errorCode)
        XCTAssertEqual(hiddenList.wallets ?? [], [])

        let shown = await withCheckedContinuation { continuation in
            session.setWalletHiddenFromAgents(id, false) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(shown)
        XCTAssertFalse(session.isWalletHiddenFromAgents(id))
        let shownList = await access.broker.handle(listReq, from: caller)
        XCTAssertEqual(shownList.wallets?.map(\.title), ["Agent Ops"])

        // Turning Crypto payments off blocks walletRead immediately with clear guidance and persists across restarts.
        access.setWalletPaymentsEnabled(false)
        XCTAssertFalse(access.walletPaymentsEnabled)
        XCTAssertFalse(defaults.bool(forKey: AgentConstants.walletPaymentsEnabledKey))
        let blocked = await access.broker.handle(listReq, from: caller)
        XCTAssertEqual(blocked.errorCode, .accessOff)
        XCTAssertEqual(blocked.detail?.contains("Allow agents to request crypto payments"), true)
        let clientText = AgentRefusal.mcp(.accessOff, detail: blocked.detail)
        XCTAssertTrue(clientText.contains("Allow agents to request crypto payments"), clientText)

        // Turning off global agent access while walletPaymentsEnabled is still on blames global agent access, not crypto payments.
        access.setWalletPaymentsEnabled(true)
        access.setEnabled(false)
        let globalBlocked = await access.broker.handle(listReq, from: caller)
        XCTAssertEqual(globalBlocked.errorCode, .accessOff)
        XCTAssertNil(globalBlocked.detail)
        access.setEnabled(true)

        // A wallet list waiting for an unlock is cancelled immediately when crypto payments is turned off.
        session.lock()
        var waitList = AgentRequest(type: .walletRead, id: 9)
        waitList.walletAction = .list
        waitList.wait = 30
        let waitingListTask = Task { await access.broker.handle(waitList, from: caller) }
        try await Task.sleep(nanoseconds: 100_000_000)
        access.setWalletPaymentsEnabled(false)
        let waitListAnswer = await waitingListTask.value
        XCTAssertEqual(waitListAnswer.errorCode, .accessOff)
        XCTAssertEqual(waitListAnswer.detail?.contains("Allow agents to request crypto payments"), true)
        session.passwordDraft = "pw"
        session.unlock()
        for _ in 0..<100 where session.locked { try await Task.sleep(nanoseconds: 10_000_000) }
        access.setWalletPaymentsEnabled(false)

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

    func testInstallMCPHostDispatchesGrokBuildDeeplinkFallbackAndTerminalScripts() throws {
        let session = unlockedSession()
        var opened: [URL] = []
        var openResult = true
        var desktopHandlerInstalled = true
        let access = makeAccess(
            session: session,
            openURL: { url in
                opened.append(url)
                return openResult
            },
            canOpenURL: { _ in desktopHandlerInstalled }
        )

        XCTAssertTrue(access.installedMCPHosts.isEmpty)
        let hosts = access.mcpHosts
        XCTAssertEqual(hosts.map(\.kind), [.claudeCode, .codex, .antigravity, .grokBuild])

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Grok Build uses cursor:// deeplink when desktop app is registered.
        XCTAssertEqual(access.configPath(for: hosts[3]), "~/.cursor/mcp.json")
        access.installMCPHost(hosts[3], now: t0)
        XCTAssertEqual(opened.last?.scheme, "cursor")
        XCTAssertEqual(access.installNotice, "Opening Grok Build to add passwordpie to ~/.cursor/mcp.json…")

        // When ~/.grok/config.toml disables passwordpie, Install routes to Terminal `grok mcp add` even if the
        // desktop app is installed, because the cursor:// deeplink does not clear Grok's disabled_mcp_servers.
        let disabledGrokDir = home.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(at: disabledGrokDir, withIntermediateDirectories: true)
        let disabledGrokCfg = disabledGrokDir.appendingPathComponent("config.toml")
        try "disabled_mcp_servers = [\"passwordpie\"]\n".write(to: disabledGrokCfg, atomically: true, encoding: .utf8)
        XCTAssertEqual(access.configPath(for: hosts[3]), "~/.grok/config.toml")
        access.installMCPHost(hosts[3], now: t0)
        let reenableURL = try XCTUnwrap(opened.last)
        XCTAssertTrue(reenableURL.lastPathComponent.hasPrefix("passwordpie-install-grok-build-"))
        XCTAssertEqual(access.connectNotice, "Adding passwordpie to ~/.grok/config.toml in Terminal…")
        try FileManager.default.removeItem(at: disabledGrokCfg)

        // When Grok Build desktop app is absent, Install falls back to Terminal `grok mcp add` without opening cursor://.
        desktopHandlerInstalled = false
        XCTAssertEqual(access.configPath(for: hosts[3]), "~/.grok/config.toml")
        access.installMCPHost(hosts[3], now: t0)
        let grokURL = try XCTUnwrap(opened.last)
        XCTAssertTrue(grokURL.lastPathComponent.hasPrefix("passwordpie-install-grok-build-"))
        XCTAssertTrue(grokURL.lastPathComponent.hasSuffix(".command"))
        let grokScript = try String(contentsOf: grokURL, encoding: .utf8)
        XCTAssertTrue(grokScript.contains("grok mcp add passwordpie"))
        XCTAssertEqual(access.connectNotice, "Adding passwordpie to ~/.grok/config.toml in Terminal…")

        // Claude Code writes a unique 0700 .command launcher script into installerDirectory and opens it.
        access.installMCPHost(hosts[0], now: t0)
        let claudeURL = try XCTUnwrap(opened.last)
        XCTAssertEqual(claudeURL.deletingLastPathComponent().standardizedFileURL, installers.standardizedFileURL)
        XCTAssertTrue(claudeURL.lastPathComponent.hasPrefix("passwordpie-install-claude-"))
        XCTAssertTrue(claudeURL.lastPathComponent.hasSuffix(".command"))
        let claudeScript = try String(contentsOf: claudeURL, encoding: .utf8)
        XCTAssertTrue(claudeScript.contains("claude mcp add --scope user passwordpie"))
        let claudePerms = try FileManager.default.attributesOfItem(atPath: claudeURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(claudePerms, 0o700)
        XCTAssertEqual(access.connectNotice, "Adding passwordpie to ~/.claude.json in Terminal…")

        // Codex writes a unique 0700 .command launcher script and opens it.
        access.installMCPHost(hosts[1], now: t0)
        let codexURL = try XCTUnwrap(opened.last)
        XCTAssertTrue(codexURL.lastPathComponent.hasPrefix("passwordpie-install-codex-"))
        XCTAssertTrue(codexURL.lastPathComponent.hasSuffix(".command"))
        let codexScript = try String(contentsOf: codexURL, encoding: .utf8)
        XCTAssertTrue(codexScript.contains("codex mcp add passwordpie"))
        XCTAssertTrue(codexScript.contains("tool_timeout_sec"))
        XCTAssertEqual(access.connectNotice, "Adding passwordpie to ~/.codex/config.toml in Terminal…")

        // Antigravity writes a unique 0700 .command launcher script calling `agy mcp add`.
        access.installMCPHost(hosts[2], now: t0)
        let agyURL = try XCTUnwrap(opened.last)
        XCTAssertTrue(agyURL.lastPathComponent.hasPrefix("passwordpie-install-antigravity-"))
        XCTAssertTrue(agyURL.lastPathComponent.hasSuffix(".command"))
        let agyScript = try String(contentsOf: agyURL, encoding: .utf8)
        XCTAssertTrue(agyScript.contains("agy mcp add passwordpie"))
        XCTAssertEqual(access.connectNotice, "Adding passwordpie to ~/.gemini/config/mcp_config.json in Terminal…")

        // Transient install notice expires automatically if the user never finishes in Terminal.
        access.refreshMCPStatus(now: t0.addingTimeInterval(16))
        XCTAssertNil(access.connectNotice)

        // Transient install notice clears immediately once refreshMCPStatus sees the host became configured.
        access.installMCPHost(hosts[2], now: t0)
        XCTAssertNotNil(access.connectNotice)
        let agyDir = home.appendingPathComponent(".gemini/config", isDirectory: true)
        try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)
        try #"{"mcpServers":{"passwordpie":{"command":"/x/passwordpie","args":["mcp"]}}}"#.write(to: agyDir.appendingPathComponent("mcp_config.json"), atomically: true, encoding: .utf8)
        access.refreshMCPStatus(now: t0.addingTimeInterval(2))
        XCTAssertTrue(access.installedMCPHosts.contains(.antigravity))
        XCTAssertNil(access.connectNotice, "progress notice must clear immediately once install lands")

        // Subsequent CLI link status replaces the earlier MCP notice instead of being shadowed.
        access.createLink(now: t0)
        XCTAssertEqual(access.connectNotice, access.linkStatus)
        XCTAssertEqual(access.connectNotice, "This copy of PasswordPie has no command-line tool.")

        // Failure notices do not auto-expire on poll; they remain until cleared or replaced.
        desktopHandlerInstalled = true
        openResult = false
        access.installMCPHost(hosts[3], now: t0)
        XCTAssertEqual(access.connectNotice, "Could not open Terminal. Copy the command for Grok Build instead.")
        access.refreshMCPStatus(now: t0.addingTimeInterval(60))
        XCTAssertEqual(access.connectNotice, "Could not open Terminal. Copy the command for Grok Build instead.")
        access.clearConnectNotice()
        XCTAssertNil(access.connectNotice)

        // Read-only detection picks up installed configs in homeDirectory for Codex, Antigravity and Grok Build.
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        let grokDir = home.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: grokDir, withIntermediateDirectories: true)
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\n".write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        try "[mcp_servers.passwordpie]\ncommand = \"/x/passwordpie\"\nargs = [\"mcp\"]\n".write(to: grokDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        access.refreshMCPStatus(now: t0)
        XCTAssertEqual(access.installedMCPHosts, [.codex, .antigravity, .grokBuild])
        XCTAssertEqual(access.configPath(for: hosts[3]), "~/.grok/config.toml")

        // Uninstall dispatches a private 0700 .command script in Terminal for every host and names the exact config file.
        openResult = true
        for (host, expectedPrefix, expectedSnippet, expectedPath) in [
            (hosts[0], "passwordpie-uninstall-claude-", "claude mcp remove --scope user passwordpie", "~/.claude.json"),
            (hosts[1], "passwordpie-uninstall-codex-", "codex mcp remove passwordpie", "~/.codex/config.toml"),
            (hosts[2], "passwordpie-uninstall-antigravity-", "agy mcp remove passwordpie", "~/.gemini/config/mcp_config.json"),
            (hosts[3], "passwordpie-uninstall-grok-build-", "grok mcp remove passwordpie", "~/.grok/config.toml"),
        ] {
            access.uninstallMCPHost(host, now: t0)
            let url = try XCTUnwrap(opened.last)
            XCTAssertTrue(url.lastPathComponent.hasPrefix(expectedPrefix), url.lastPathComponent)
            XCTAssertTrue(url.lastPathComponent.hasSuffix(".command"))
            let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            XCTAssertEqual(perms, 0o700)
            let script = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(script.contains(expectedSnippet), script)
            XCTAssertEqual(access.connectNotice, "Removing passwordpie from \(expectedPath) in Terminal…")
        }

        // Uninstall progress notice clears immediately once refreshMCPStatus sees the host is removed.
        try FileManager.default.removeItem(at: grokDir.appendingPathComponent("config.toml"))
        access.refreshMCPStatus(now: t0.addingTimeInterval(2))
        XCTAssertFalse(access.installedMCPHosts.contains(.grokBuild))
        XCTAssertNil(access.connectNotice, "uninstall notice must clear immediately once config is removed")

        // removeLink refuses to delete a file that is not linked to this copy of PasswordPie.
        try FileManager.default.createDirectory(at: access.linkFolder, withIntermediateDirectories: true)
        try "unrelated".write(to: access.linkURL, atomically: true, encoding: .utf8)
        access.removeLink(now: t0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: access.linkURL.path), "non-symlink file must never be removed")
        XCTAssertFalse(access.isCLILinked)
        XCTAssertTrue(access.connectNotice?.contains("is not linked") == true)
    }

    func testFreshInstallDefaultOnDoesNotFlipDatabaseSwitchDuringMigration() async throws {
        // Clear the migration marker so migrateAgentSwitches() runs on first unlock, just like a brand-new Mac.
        VaultSession.agentDefaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        let session = VaultSession(writes: .inline)
        session.restore()
        let access = makeAccess(session: session)
        XCTAssertTrue(access.enabled, "fresh direct install defaults agent access on")
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        for _ in 0..<100 where !VaultSession.agentDefaults.bool(forKey: VaultSession.agentSwitchMigratedKey) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await session.savesSettled()
        XCTAssertFalse(session.agentsMayUse(session.databaseURL.path), "fresh install must keep database switch off")
        let disk = try KDBX.load(data: try Data(contentsOf: session.databaseURL), password: "pw", keyFile: nil)
        XCTAssertFalse(AgentDatabaseAccess(customData: disk.customData).hasRecord)
    }

    func testDeduplicatedSigningLogMergesDuplicateAddressesAndPreservesStatus() async throws {
        let session = unlockedSession()
        let access = makeAccess(session: session)
        _ = access
        let entry1 = try makeWalletEntry(title: "Agent Ops", network: "Base")
        var entry2 = entry1
        entry2.id = UUID()
        entry2.title = "Agent Ops Mirror"
        _ = try await saveWallet(entry1, into: session)
        _ = try await saveWallet(entry2, into: session)
        let wallets = session.agentWallets()
        XCTAssertEqual(wallets.count, 2)

        var queries = 0
        let now = Date()
        let rows = AgentsPane.deduplicatedSigningLog(wallets: wallets) { _ in
            queries += 1
            return [
                WalletSigningLedger.Record(time: now, chainID: 8453, summary: "Send 10 USDC", digest: "0xaaa", status: "signed"),
                WalletSigningLedger.Record(time: now.addingTimeInterval(-60), chainID: 8453, summary: "Send 5 USDC", digest: "0xbbb", status: "reserved"),
            ]
        }
        XCTAssertEqual(queries, 1, "shared address across entries must be queried only once")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].label, "Agent Ops / Agent Ops Mirror")
        XCTAssertEqual(rows.map(\.record.status), ["signed", "reserved"])
    }

    func testAgentWalletsOrderingAndSeparationFromSharedEntries() async throws {
        let session = unlockedSession()
        let access = makeAccess(session: session)
        _ = access

        let hiddenWallet = try makeWalletEntry(title: "Reserve", network: "Ethereum", paused: false)
        let paused = try makeWalletEntry(title: "Treasury", network: "Polygon", paused: true)
        let active = try makeWalletEntry(title: "Agent Ops", network: "Base", paused: false)
        let hiddenID = try await saveWallet(hiddenWallet, into: session)
        _ = try await saveWallet(paused, into: session)
        _ = try await saveWallet(active, into: session)

        var login = VaultEntry(groupPath: ["Developer"])
        login.title = "Cloudflare"
        login.password = "cf-secret-123"
        session.saveEditing(login)
        let loginID = try XCTUnwrap(session.entries.first { $0.title == "Cloudflare" }?.id)

        let hid = await withCheckedContinuation { continuation in
            session.setWalletHiddenFromAgents(hiddenID, true) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(hid)
        let ok = await withCheckedContinuation { continuation in
            session.setSharedWithAgents(loginID, true) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(ok)

        // Visible active first, then visible paused, then hidden.
        let wallets = session.agentWallets()
        XCTAssertEqual(wallets.map(\.entry.title), ["Agent Ops", "Treasury", "Reserve"])
        XCTAssertEqual(wallets.map(\.visible), [true, true, false])
        XCTAssertEqual(wallets.map(\.hidden), [false, false, true])
        // Visible entries under Databases & visible secrets exclude wallets so they are not duplicated.
        XCTAssertEqual(session.agentSharedEntries(in: session.databaseURL.path).map(\.title), ["Cloudflare"])

        // An unreadable sharing record fails closed for wallets and refuses Show without enrolling a fresh ledger.
        let freshLedger = WalletSigningLedger(url: directory.appendingPathComponent("unreadable-ledger.sqlite"))
        let freshService = WalletService(session: session, ledger: freshLedger)
        _ = freshService
        session.changeDatabase(at: session.databaseURL.path) { vault in
            vault.customData[AgentSharing.customDataKey] = #"{"version":99,"future":{}}"#
            return true
        }
        XCTAssertTrue(session.isWalletHiddenFromAgents(hiddenID))
        XCTAssertTrue(session.sharedWalletItems().isEmpty)
        let shownUnderUnreadable = await withCheckedContinuation { continuation in
            session.setWalletHiddenFromAgents(hiddenID, false) { continuation.resume(returning: $0) }
        }
        XCTAssertFalse(shownUnderUnreadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: freshLedger.url.path))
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
        let cold = try makeWalletEntry(title: "Cold Vault", network: "Ethereum", dailyLimitMicros: 10_000_000, paused: false)
        _ = try await saveWallet(active, into: session)
        _ = try await saveWallet(paused, into: session)
        let coldID = try await saveWallet(cold, into: session)
        _ = await withCheckedContinuation { continuation in
            session.setWalletHiddenFromAgents(coldID, true) { continuation.resume(returning: $0) }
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

        let sizes: [(String, NSSize)] = [
            ("default-760x600", NSSize(width: 760, height: 600)),
            ("min-700x460", NSSize(width: 700, height: 460)),
            ("full-760x1060", NSSize(width: 760, height: 1060)),
        ]
        for (label, appearanceName, scheme) in [
            ("light", NSAppearance.Name.aqua, ColorScheme.light),
            ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
        ] {
            for (sizeLabel, size) in sizes {
                let root = PreferencesView(session: session, navigator: navigator, agentAccess: access)
                    .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: root)
                host.appearance = NSAppearance(named: appearanceName)
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 10_000, "\(label) \(sizeLabel) AgentsPane rendered image should be non-empty")
                if let snapshotDir {
                    let out = URL(fileURLWithPath: snapshotDir, isDirectory: true)
                    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                    try png.write(to: out.appendingPathComponent("agents-pane-\(label)-\(sizeLabel).png"))
                }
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
