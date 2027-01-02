#if PP_DIRECT
import AppKit
@testable import PasswordPieAgent
@testable import PasswordPieCore
import SwiftUI
import XCTest
@testable import PasswordPie

@MainActor
final class DomainLookupIntegrationTests: XCTestCase {
    private var directory: URL!
    private var socketFolder: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("domain-lookup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketFolder = URL(fileURLWithPath: "/tmp").appendingPathComponent("ppd-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("Work.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        VaultSession.agentDefaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
        suite = "domain-lookup-\(UUID().uuidString)"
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

    private var caller: AgentCaller {
        let agent = AgentProcess(pid: 4201, startTime: 1, path: "/usr/local/bin/claude", name: "Claude Code")
        return AgentCaller(
            cli: AgentProcess(pid: 4202, startTime: 2, path: "/x/passwordpie", name: "passwordpie"),
            chain: [agent],
            agent: agent,
            sessionKey: "agent:4201:1",
            cwd: "/Users/alice/app",
            project: "/Users/alice/app"
        )
    }

    func testUnlistedSiteLookupRespectsDatabaseSwitchAndExcludesWallets() async throws {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.setAgentsMayUse(session.databaseURL.path, true)

        var presented: [AgentApprovalPrompt] = []
        let approver = AgentApprovalController(confirmation: StaticConfirmation(true), show: { model in
            presented.append(model.prompt)
            DispatchQueue.main.async { model.allow() }
            return {}
        })
        let access = AgentAccess(
            session: session,
            defaults: defaults,
            socketPath: socketFolder.appendingPathComponent("a.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"),
            approver: approver,
            confirmation: StaticConfirmation(true),
            hasPremium: { true }
        )

        // Add an unlisted GitHub entry (NOT marked Visible to Agents) in agent-enabled Work.kdbx.
        var gh = VaultEntry(groupPath: ["Work"])
        gh.title = "GitHub"
        gh.username = "alice@work.example"
        gh.password = "work-gh-secret-99"
        gh.url = "https://github.com/login"
        session.saveEditing(gh)

        // Add a crypto wallet with a website URL: must NEVER be returned by site lookup.
        var key = try Secp256k1.generatePrivateKey()
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        let keystore = try Web3Keystore.encrypt(privateKey: key, password: "wallet-pw", address: address)
        let wallet = try CryptoWallet(address: address, network: "Base")
        var walletEntry = VaultEntry()
        walletEntry.title = "Ops Wallet"
        walletEntry.url = "https://wallet.example.com"
        wallet.write(into: &walletEntry, keystore: keystore)
        let saveErr: String? = await withCheckedContinuation { done in
            session.saveWallet(walletEntry, replacing: nil, in: session.databaseURL.path, bindingPassword: nil) { done.resume(returning: $0) }
        }
        XCTAssertNil(saveErr)

        // list stays empty because nothing was explicitly marked Visible to Agents.
        let listed = await access.broker.handle(AgentRequest(type: .list, id: 1), from: caller)
        XCTAssertEqual(listed.items ?? [], [])

        // Wallet domain lookup returns not-available.
        var walletRead = AgentRequest(type: .read, id: 2)
        walletRead.secrets = [AgentSecretRequest(name: nil, ref: "pp://site/wallet.example.com/password", delivery: .shown)]
        let walletAnswer = await access.broker.handle(walletRead, from: caller)
        XCTAssertEqual(walletAnswer.errorCode, .notAvailable)
        XCTAssertTrue(presented.isEmpty)

        // Unlisted GitHub entry is found by domain, prompts owner, and returns value on Allow.
        var ghRead = AgentRequest(type: .read, id: 3)
        ghRead.secrets = [AgentSecretRequest(name: nil, ref: "pp://site/github.com/password", delivery: .shown)]
        let ghAnswer = await access.broker.handle(ghRead, from: caller)
        XCTAssertNil(ghAnswer.errorCode)
        XCTAssertEqual(ghAnswer.secrets?.first?.value, "work-gh-secret-99")
        XCTAssertEqual(presented.count, 1)

        // Turning off "Agents may use Work.kdbx" immediately isolates the database from site lookups too.
        let off: Bool = await withCheckedContinuation { done in
            session.setAgentsMayUse(session.databaseURL.path, false) { done.resume(returning: $0) }
        }
        XCTAssertTrue(off)
        var ghReadAfterOff = AgentRequest(type: .read, id: 4)
        ghReadAfterOff.secrets = [AgentSecretRequest(name: nil, ref: "pp://site/github.com/password", delivery: .shown)]
        ghReadAfterOff.wait = 0
        let blockedAfterOff = await access.broker.handle(ghReadAfterOff, from: caller)
        XCTAssertEqual(blockedAfterOff.errorCode, .notAvailable)
    }

    func testRateLimitAndMultiAccountPickerCardsRenderLightAndDarkAndRespectNotificationPrivacy() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ratePrompt = AgentApprovalPrompt(
            id: UUID(),
            kind: .domainRateLimit,
            raw: false,
            agent: "Claude Code",
            signature: "signed by Anthropic PBC",
            agentPID: 4182,
            startedIn: "Terminal",
            command: nil,
            program: nil,
            project: "/Users/alice/projects/web-agent",
            reason: "Find credentials for checkout testing",
            rows: [],
            site: "stripe.com",
            via: "through MCP; the client says it is “claude-code 2.1”",
            isVerified: true,
            rateLimit: AgentDomainRateLimitInfo(
                requestCount: 6,
                windowSeconds: 60,
                recentDomains: ["github.com", "aws.amazon.com", "cloudflare.com", "vercel.com", "linear.app", "stripe.com"],
                currentDomain: "stripe.com",
                nextAllowance: 5
            )
        )
        let rateModel = AgentApprovalModel(
            prompt: ratePrompt,
            confirmation: StaticConfirmation(true),
            lasting: AgentLastingOptions(hasPremium: { true }, showPremium: {}, lastLength: { .days7 }, rememberLength: { _ in }),
            finish: { _ in }
        )
        XCTAssertTrue(rateModel.canAllow)
        XCTAssertEqual(rateModel.allowTitle, "Allow")
        XCTAssertFalse(rateModel.offersLasting)

        // Notification payload must remain privacy-strict (no domain names leaked to macOS Notification Center).
        let inboxRate = AgentRequestInbox(mode: { .systemNotification }, clock: { now })
        inboxRate.enqueueSecret(rateModel, deadline: now.addingTimeInterval(110))
        let payload = try XCTUnwrap(AgentRequestInbox.notificationPayload(items: inboxRate.items, unlockWaiting: nil))
        XCTAssertEqual(payload.title, "Repeated account requests paused")
        XCTAssertEqual(payload.subtitle, "Claude Code")
        XCTAssertFalse(payload.body.contains("stripe.com"))
        XCTAssertFalse(payload.title.contains("stripe.com"))

        let account1 = UUID()
        let account2 = UUID()
        let pickerPrompt = AgentApprovalPrompt(
            id: UUID(),
            kind: .use,
            raw: false,
            agent: "Claude Code",
            signature: "signed by Anthropic PBC",
            agentPID: 4182,
            startedIn: "Terminal",
            command: "gh auth login",
            program: "/opt/homebrew/bin/gh",
            project: "/Users/alice/projects/web-agent",
            reason: "Authenticate CLI with GitHub",
            rows: [
                AgentApprovalRow(title: "GitHub Personal", folder: "Personal", field: "username", delivery: .env, name: "GH_USER", tooShortToMask: false, username: "alice-personal", item: account1),
                AgentApprovalRow(title: "GitHub Personal", folder: "Personal", field: "password", delivery: .env, name: "GH_PASS", tooShortToMask: false, username: "alice-personal", item: account1),
                AgentApprovalRow(title: "GitHub Work", folder: "Work", field: "username", delivery: .env, name: "GH_USER", tooShortToMask: false, username: "alice@acme.com", item: account2),
                AgentApprovalRow(title: "GitHub Work", folder: "Work", field: "password", delivery: .env, name: "GH_PASS", tooShortToMask: false, username: "alice@acme.com", item: account2),
            ],
            site: "github.com",
            via: nil,
            isVerified: true,
            picksOneAccount: true
        )
        let pickerModel = AgentApprovalModel(
            prompt: pickerPrompt,
            confirmation: StaticConfirmation(true),
            lasting: AgentLastingOptions(hasPremium: { true }, showPremium: {}, lastLength: { .days7 }, rememberLength: { _ in }),
            finish: { _ in }
        )
        XCTAssertFalse(pickerModel.canAllow, "owner must choose one account before Allow is enabled")
        pickerModel.toggle(group: pickerModel.groups[1])
        XCTAssertTrue(pickerModel.canAllow)
        XCTAssertEqual(pickerModel.ticked, Set([2, 3]))

        let inboxPicker = AgentRequestInbox(mode: { .popUpWindow }, clock: { now })
        inboxPicker.enqueueSecret(pickerModel, deadline: now.addingTimeInterval(95))

        let snapshotDir = ProcessInfo.processInfo.environment["PASSWORDPIE_DOMAIN_SNAPSHOT_DIR"]
        for (name, inbox) in [("rate-limit", inboxRate), ("site-picker", inboxPicker)] {
            for (appearanceLabel, appearanceName, scheme) in [
                ("light", NSAppearance.Name.aqua, ColorScheme.light),
                ("dark", NSAppearance.Name.darkAqua, ColorScheme.dark),
            ] {
                let view = AgentRequestPanelRootView(
                    inbox: inbox,
                    presentation: .floatingPopUp,
                    onUnlock: {},
                    onOpenAsync: {},
                    onClose: {}
                )
                .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: appearanceName)
                let fitting = host.fittingSize
                host.frame = NSRect(origin: .zero, size: NSSize(width: max(440, fitting.width), height: max(260, fitting.height)))
                host.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 5_000, "\(name) \(appearanceLabel) should render non-empty PNG")
                if let snapshotDir {
                    let out = URL(fileURLWithPath: snapshotDir, isDirectory: true)
                    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                    try png.write(to: out.appendingPathComponent("\(name)-\(appearanceLabel).png"))
                }
            }
        }
    }
}

@MainActor
private final class StaticConfirmation: OwnerConfirmation {
    let answer: Bool
    init(_ answer: Bool) { self.answer = answer }
    func confirm(reason: String) async -> Bool { answer }
    func cancel() {}
}
#endif
