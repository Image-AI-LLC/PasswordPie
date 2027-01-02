#if PP_DIRECT
import AppKit
@testable import PasswordPieAgent
import PasswordPieCore
import SwiftUI
import XCTest
@testable import PasswordPie

@MainActor
final class AgentRequestInboxTests: XCTestCase {
    private final class MockNotificationCenter: AgentNotificationDelivering {
        var onReview: ((UUID?) -> Void)?
        var authStatus: AgentNotificationAuthorization = .authorized
        var delivered: [AgentNotificationPayload] = []
        var removedIdentifiers: [String] = []
        var requestAuthCalls = 0

        func authorizationStatus() async -> AgentNotificationAuthorization { authStatus }
        func requestAuthorization() async -> AgentNotificationAuthorization {
            requestAuthCalls += 1
            return authStatus
        }
        func deliver(_ payload: AgentNotificationPayload) { delivered.append(payload) }
        func removeDelivered(identifier: String) { removedIdentifiers.append(identifier) }
    }

    private final class HoldingConfirmation: OwnerConfirmation {
        var continuation: CheckedContinuation<Bool, Never>?
        func confirm(reason: String) async -> Bool {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }
        func cancel() {
            continuation?.resume(returning: false)
            continuation = nil
        }
    }

    private static let recipient = "0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359"
    private static let unverifiedSpender = "0x52908400098527886E0F7030069857D2E4169EE7"
    private static let walletAddress = "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"

    private static func makeSecretModel(
        id: UUID = UUID(),
        agent: String = "Claude Code",
        signature: String = "Signed by Anthropic PBC",
        isVerified: Bool = true,
        title: String = "Stripe Production API Key",
        envVar: String = "STRIPE_SECRET_KEY",
        reason: String? = "Run the billing integration tests against staging.",
        raw: Bool = false,
        confirmation: OwnerConfirmation? = nil,
        onFinish: @escaping (AgentApprovalDecision) -> Void = { _ in }
    ) -> AgentApprovalModel {
        let resolvedConfirmation = confirmation ?? HoldingConfirmation()
        let row = AgentApprovalRow(
            title: title,
            folder: "Agents",
            field: "password",
            delivery: raw ? .shown : .env,
            name: raw ? nil : envVar,
            tooShortToMask: false,
            item: UUID()
        )
        let prompt = AgentApprovalPrompt(
            id: id,
            kind: raw ? .read : .use,
            raw: raw,
            agent: agent,
            signature: signature,
            agentPID: 4182,
            startedIn: "Terminal",
            command: "npm test",
            program: "/usr/local/bin/node",
            project: "/Users/alice/projects/billing-service",
            reason: reason,
            rows: [row],
            lasting: raw ? .notOffered : .offered,
            via: "MCP server",
            isVerified: isVerified
        )
        let lasting = AgentLastingOptions(
            hasPremium: { true },
            showPremium: {},
            lastLength: { .days7 },
            rememberLength: { _ in }
        )
        return AgentApprovalModel(prompt: prompt, confirmation: resolvedConfirmation, lasting: lasting, finish: onFinish)
    }

    private static func makeWalletModel(
        id: UUID = UUID(),
        agent: String = "Codex",
        signed: Bool = true,
        amountMicros: UInt64 = 12_000_000,
        chainID: UInt64 = 8453,
        selector: String = "a9059cbb",
        policy: WalletPolicyDecision = .touchID,
        walletTitle: String = "Agent Ops",
        recipient: String? = nil,
        verify: @escaping @MainActor (String) async -> Bool = { $0 == "secret" },
        onFinish: @escaping (WalletApprovalDecision) -> Void = { _ in }
    ) throws -> WalletSignApprovalModel {
        let resolvedRecipient = recipient ?? Self.recipient
        let token = try XCTUnwrap(WalletStablecoin.all.first { $0.chainID == chainID && $0.symbol == "USDC" })
        let digits = String(amountMicros, radix: 16)
        let paddedTarget = String(repeating: "0", count: 24) + resolvedRecipient.dropFirst(2)
        let paddedAmount = String(repeating: "0", count: max(0, 64 - digits.count)) + digits
        let data = "0x" + selector + paddedTarget + paddedAmount
        let json = #"{"to":"\#(token.contract)","chainId":\#(chainID),"gas":70000,"gasPrice":"1700000000","nonce":42,"data":"\#(data)"}"#
        let request = try DecodedSigningRequest(transaction: Data(json.utf8))
        let item = AgentItem(id: UUID(), database: "/tmp/work.kdbx", folder: [], title: walletTitle, fields: [], attachments: [], isWallet: true)
        let wallet = try CryptoWallet(address: walletAddress, network: WalletChain.name(chainID), dailyLimitMicros: 100_000_000, quickSign: true)
        let proc = AgentProcess(
            pid: 99,
            startTime: 1,
            path: "/usr/local/bin/codex",
            name: agent,
            team: signed ? "OPENAI" : nil,
            identifier: signed ? "com.openai.codex" : nil,
            signer: signed ? "OpenAI" : nil
        )
        let caller = AgentCaller(cli: proc, chain: [proc], agent: proc, sessionKey: "codex-1", cwd: "/tmp", project: "~/projects/treasury-bot")
        let approval = WalletApproval(
            id: id,
            item: item,
            wallet: wallet,
            signedToday: 18_500_000,
            decision: policy,
            request: request,
            caller: caller,
            reason: "Pay staging API credits",
            via: "MCP server",
            verifyPassword: verify
        )
        return WalletSignApprovalModel(prompt: approval, resolve: onFinish)
    }

    // MARK: - 1. Notification Mode Persistence

    func testNotificationModeDefaultsToSystemNotificationAndPersists() {
        let suite = "AgentRequestInboxTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AgentRequestNotificationMode.load(from: defaults), .systemNotification)
        defaults.set(AgentRequestNotificationMode.menuBarOnly.rawValue, forKey: AgentRequestNotificationMode.defaultsKey)
        XCTAssertEqual(AgentRequestNotificationMode.load(from: defaults), .menuBarOnly)
        defaults.set(AgentRequestNotificationMode.popUpWindow.rawValue, forKey: AgentRequestNotificationMode.defaultsKey)
        XCTAssertEqual(AgentRequestNotificationMode.load(from: defaults), .popUpWindow)
    }

    // MARK: - 2. Dual-Hit-Zone Menu Bar Geometry

    func testMenuBarBadgeTextWidthAndDualHitZone() {
        XCTAssertEqual(MenuBarIcon.badgeText(for: 1), "1")
        XCTAssertEqual(MenuBarIcon.badgeText(for: 9), "9")
        XCTAssertEqual(MenuBarIcon.badgeText(for: 10), "9+")
        XCTAssertEqual(MenuBarIcon.badgeText(for: 42), "9+")

        XCTAssertEqual(MenuBarIcon.statusItemWidth(for: .idle), NSStatusItem.squareLength)
        XCTAssertEqual(MenuBarIcon.statusItemWidth(for: .dot), NSStatusItem.squareLength)
        XCTAssertEqual(MenuBarIcon.statusItemWidth(for: .liveCount(2, active: false)), 48)
        XCTAssertEqual(MenuBarIcon.statusItemWidth(for: .liveCount(12, active: true)), 54)

        XCTAssertEqual(MenuBarIcon.hitZone(atX: 10, mode: .liveCount(2, active: false)), .pie)
        XCTAssertEqual(MenuBarIcon.hitZone(atX: 23.9, mode: .liveCount(2, active: false)), .pie)
        XCTAssertEqual(MenuBarIcon.hitZone(atX: 24.0, mode: .liveCount(2, active: false)), .badge)
        XCTAssertEqual(MenuBarIcon.hitZone(atX: 40.0, mode: .liveCount(2, active: false)), .badge)
        XCTAssertEqual(MenuBarIcon.hitZone(atX: 40.0, mode: .idle), .pie)
        XCTAssertEqual(MenuBarIcon.hitZone(atX: 40.0, mode: .dot), .pie)
    }

    // MARK: - 3. Quick Access Notice Row Priority

    func testQuickAccessNoticePrioritizesLiveRequestsAndPreservesLegacyOrder() {
        XCTAssertEqual(PanelController.notice(chromeBatch: nil, mergeNotice: nil, requests: 2, liveRequests: 1), .liveAgentRequests)
        XCTAssertEqual(PanelController.noticeLine(chromeBatch: nil, mergeNotice: nil, requests: 2, liveRequests: 1)?.summary, "1 agent request waiting")
        XCTAssertEqual(PanelController.noticeLine(chromeBatch: nil, mergeNotice: nil, requests: 0, liveRequests: 3)?.summary, "3 agent requests waiting")

        // With 0 live requests, existing priority remains intact.
        XCTAssertEqual(PanelController.notice(chromeBatch: nil, mergeNotice: .changedOnBoth(2), requests: 1, liveRequests: 0), .requests)
        XCTAssertEqual(PanelController.notice(chromeBatch: nil, mergeNotice: .unreadable(file: "A.kdbx", reason: "err"), requests: 1, liveRequests: 0), .merge)
        XCTAssertNil(PanelController.notice(chromeBatch: nil, mergeNotice: nil, requests: 0, liveRequests: 0))
    }

    // MARK: - 4. Queue Selection, Async Separation & Non-Stealing

    func testInboxSelectsEarliestExpiringAndNeverStealsActiveSelection() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let mock = MockNotificationCenter()
        let inbox = AgentRequestInbox(notifications: mock, mode: { .menuBarOnly }, clock: { now })

        let secret = Self.makeSecretModel()
        let wallet = try Self.makeWalletModel()
        inbox.updateAsyncCounts(otherMacs: 2, waitingSaves: 1)
        XCTAssertEqual(inbox.liveCount, 0, "Async items must never inflate the live red badge count")
        XCTAssertEqual(inbox.asyncCount, 3)

        inbox.enqueueSecret(secret, deadline: now.addingTimeInterval(120))
        XCTAssertEqual(inbox.selectedID, secret.id)
        XCTAssertEqual(inbox.liveCount, 1)

        // New request arrives with earlier deadline: appends without stealing active selection.
        inbox.enqueueWallet(wallet, deadline: now.addingTimeInterval(60))
        XCTAssertEqual(inbox.selectedID, secret.id)
        XCTAssertEqual(inbox.liveCount, 2)

        // Completing active secret advances to the remaining wallet request.
        inbox.remove(secret.id, expired: false)
        XCTAssertEqual(inbox.selectedID, wallet.prompt.id)
        XCTAssertEqual(inbox.liveCount, 1)
    }

    // MARK: - 5. Collapse vs Deny & Pop Up Window Re-Popup Suppression

    func testCollapseNeverDeniesAndSuppressesDuplicateAutoPopUp() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let mock = MockNotificationCenter()
        let inbox = AgentRequestInbox(notifications: mock, mode: { .popUpWindow }, clock: { now })
        var popUpCount = 0
        inbox.onAutoPopUp = { popUpCount += 1 }

        var secretDecision: AgentApprovalDecision?
        let secret = Self.makeSecretModel { secretDecision = $0 }
        let escalated = try Self.makeWalletModel(policy: .walletPassword(reasons: [.approval]))
        escalated.password = "typed-draft"

        inbox.enqueueSecret(secret, deadline: now.addingTimeInterval(120))
        XCTAssertEqual(popUpCount, 1)
        XCTAssertTrue(inbox.panelVisible)

        inbox.enqueueWallet(escalated, deadline: now.addingTimeInterval(110))
        XCTAssertEqual(popUpCount, 2)

        inbox.collapse()
        XCTAssertFalse(inbox.panelVisible)
        XCTAssertNil(secretDecision, "Collapsing the panel must never deny the pending request")
        XCTAssertEqual(inbox.liveCount, 2)
        XCTAssertTrue(escalated.password.isEmpty, "Collapsing must clear any typed wallet master password")
        XCTAssertFalse(inbox.shouldAutoPopUp(for: secret.id))
        XCTAssertFalse(inbox.shouldAutoPopUp(for: escalated.prompt.id))

        // A brand-new third request still auto-pops up in Pop Up Window mode.
        let third = Self.makeSecretModel()
        inbox.enqueueSecret(third, deadline: now.addingTimeInterval(120))
        XCTAssertEqual(popUpCount, 3)
        XCTAssertTrue(inbox.panelVisible)
    }

    // MARK: - 6. Auth Focus Lock & Password Clearing on Switch

    func testSwitchingClearsWalletPasswordAndIsBlockedDuringAuthentication() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let confirm = HoldingConfirmation()
        let inbox = AgentRequestInbox(notifications: MockNotificationCenter(), mode: { .menuBarOnly }, clock: { now })

        let secret = Self.makeSecretModel(confirmation: confirm)
        let wallet = try Self.makeWalletModel(policy: .walletPassword(reasons: [.approval]))
        inbox.enqueueWallet(wallet, deadline: now.addingTimeInterval(120))
        inbox.enqueueSecret(secret, deadline: now.addingTimeInterval(110))
        inbox.openFromBadge()

        wallet.password = "my-secret-pass"
        inbox.select(secret.id)
        XCTAssertEqual(inbox.selectedID, secret.id)
        XCTAssertTrue(wallet.password.isEmpty, "Switching away from a wallet request must clear its password field")

        // Begin Touch ID confirmation on secret request.
        secret.allow()
        await Task.yield()
        XCTAssertTrue(inbox.isAuthenticating)

        // Switching and collapsing must both be blocked while Touch ID is active.
        inbox.select(wallet.prompt.id)
        XCTAssertEqual(inbox.selectedID, secret.id)
        inbox.collapse()
        XCTAssertTrue(inbox.panelVisible)

        // Cancelling Touch ID returns cleanly to reviewing state without denying.
        confirm.cancel()
        for _ in 0..<20 where inbox.isAuthenticating {
            await Task.yield()
        }
        XCTAssertFalse(inbox.isAuthenticating)
        XCTAssertTrue(inbox.panelVisible)
        XCTAssertTrue(secret.notConfirmed)
    }

    // MARK: - 7. System Notification Privacy & Coalescing

    func testSystemNotificationPrivacyAndCoalescing() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let mock = MockNotificationCenter()
        let inbox = AgentRequestInbox(notifications: mock, mode: { .systemNotification }, clock: { now })

        let secret = Self.makeSecretModel(
            agent: "Claude Code",
            title: "TOP_SECRET_BANK_TOKEN",
            envVar: "SUPER_PRIVATE_KEY",
            reason: "Withdraw $50000 from production"
        )
        inbox.enqueueSecret(secret, deadline: now.addingTimeInterval(120))
        let first = try XCTUnwrap(mock.delivered.last)
        XCTAssertEqual(first.identifier, AgentNotificationPayload.liveIdentifier)
        XCTAssertEqual(first.title, "Secret access requested")
        XCTAssertEqual(first.subtitle, "Claude Code")
        XCTAssertEqual(first.requestID, secret.id)
        let firstJoined = "\(first.title) \(first.subtitle) \(first.body)"
        XCTAssertFalse(firstJoined.contains("TOP_SECRET_BANK_TOKEN"))
        XCTAssertFalse(firstJoined.contains("SUPER_PRIVATE_KEY"))
        XCTAssertFalse(firstJoined.contains("50000"))

        // Second request (wallet) coalesces under the exact same identifier with zero amounts/addresses.
        let wallet = try Self.makeWalletModel(agent: "Codex", amountMicros: 12_000_000)
        inbox.enqueueWallet(wallet, deadline: now.addingTimeInterval(120))
        let coalesced = try XCTUnwrap(mock.delivered.last)
        XCTAssertEqual(coalesced.identifier, AgentNotificationPayload.liveIdentifier)
        XCTAssertEqual(coalesced.title, "2 requests waiting")
        XCTAssertEqual(coalesced.subtitle, "Claude Code and Codex")
        XCTAssertNil(coalesced.requestID)
        let coalescedJoined = "\(coalesced.title) \(coalesced.subtitle) \(coalesced.body)"
        XCTAssertFalse(coalescedJoined.contains("12.00"))
        XCTAssertFalse(coalescedJoined.contains("USDC"))
        XCTAssertFalse(coalescedJoined.contains("0x71C9"))

        // Untrusted unsigned callers (including path-substring spoofs and unsigned binaries named "Claude Code")
        // must always fall back to "Local agent" in system notifications.
        inbox.remove(secret.id)
        inbox.remove(wallet.prompt.id)
        XCTAssertTrue(mock.removedIdentifiers.contains(AgentNotificationPayload.liveIdentifier))

        let spoofedPath = Self.makeSecretModel(
            agent: "Claude Code",
            signature: "runs on python3: /tmp/signed by Anthropic/evil.py",
            isVerified: false
        )
        inbox.enqueueSecret(spoofedPath, deadline: now.addingTimeInterval(120))
        XCTAssertEqual(mock.delivered.last?.subtitle, "Local agent")

        let unsignedWallet = try Self.makeWalletModel(agent: "Codex", signed: false)
        inbox.remove(spoofedPath.id)
        inbox.enqueueWallet(unsignedWallet, deadline: now.addingTimeInterval(120))
        XCTAssertEqual(mock.delivered.last?.subtitle, "Local agent")
    }

    // MARK: - 8. Stale Notification & Active Expiration Safety

    func testStaleNotificationAndActiveExpirationNeverSilentlyPivot() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let inbox = AgentRequestInbox(notifications: MockNotificationCenter(), mode: { .systemNotification }, clock: { now })

        let first = Self.makeSecretModel()
        let second = try Self.makeWalletModel()
        inbox.enqueueSecret(first, deadline: now.addingTimeInterval(60))
        inbox.enqueueWallet(second, deadline: now.addingTimeInterval(120))

        // Clicking a stale notification for an already-gone UUID must show expiration notice and NEVER select `second`.
        let staleID = UUID()
        inbox.openFromNotification(requestID: staleID)
        XCTAssertTrue(inbox.panelVisible)
        XCTAssertNil(inbox.selectedID)
        XCTAssertEqual(inbox.expiredNotice, "This request has expired.")

        // Dismissing notice advances explicitly to waiting items.
        inbox.dismissExpiredNotice()
        XCTAssertNil(inbox.expiredNotice)
        XCTAssertEqual(inbox.selectedID, first.id)

        // Expiring the actively viewed item while panel is open shows expired notice instead of silently swapping to `second`.
        inbox.remove(first.id, expired: true)
        XCTAssertNil(inbox.selectedID)
        XCTAssertEqual(inbox.expiredNotice, "This request has expired.")
        XCTAssertTrue(inbox.panelVisible)

        // A newly arriving third request must NOT silently overwrite the active expiration notice under the user's cursor.
        let third = Self.makeSecretModel()
        inbox.enqueueSecret(third, deadline: now.addingTimeInterval(120))
        XCTAssertNil(inbox.selectedID)
        XCTAssertEqual(inbox.expiredNotice, "This request has expired.")

        // Vault lock clears the expiration notice and closes the panel.
        inbox.clearForVaultLock()
        XCTAssertNil(inbox.expiredNotice)
        XCTAssertFalse(inbox.panelVisible)
    }

    func testExternalWalletTouchIDBlocksSelectionCollapseAndNotificationPivot() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let inbox = AgentRequestInbox(notifications: MockNotificationCenter(), mode: { .systemNotification }, clock: { now })
        let first = Self.makeSecretModel()
        let second = try Self.makeWalletModel()
        inbox.enqueueSecret(first, deadline: now.addingTimeInterval(100))
        inbox.enqueueWallet(second, deadline: now.addingTimeInterval(120))
        inbox.openFromBadge()

        let walletID = second.prompt.id
        inbox.setExternalAuthenticating(walletID, active: true)
        XCTAssertTrue(inbox.isAuthenticating)

        // Notification clicks, tab switches, and collapse must all be blocked while wallet Touch ID is active.
        inbox.openFromNotification(requestID: second.prompt.id)
        XCTAssertEqual(inbox.selectedID, first.id)
        inbox.select(second.prompt.id)
        XCTAssertEqual(inbox.selectedID, first.id)
        inbox.collapse()
        XCTAssertTrue(inbox.panelVisible)

        inbox.setExternalAuthenticating(walletID, active: false)
        XCTAssertFalse(inbox.isAuthenticating)
        inbox.collapse()
        XCTAssertFalse(inbox.panelVisible)
    }

    // MARK: - 9. Vault Locked Unlock-Waiting State

    func testVaultLockedUnlockWaitingUsesRealDeadlineAndRespectsMode() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let mock = MockNotificationCenter()
        var currentMode: AgentRequestNotificationMode = .systemNotification
        let inbox = AgentRequestInbox(notifications: mock, mode: { currentMode }, clock: { now })
        var autoPopUps = 0
        inbox.onAutoPopUp = { autoPopUps += 1 }

        let unlockDeadline = now.addingTimeInterval(48)
        inbox.updateUnlockWaiting([AgentWaiting(agent: "Fake Lock Prompt", count: 2, deadline: unlockDeadline, isVerified: false)])
        XCTAssertEqual(inbox.liveCount, 1)
        XCTAssertEqual(inbox.unlockWaiting?.deadline, unlockDeadline)
        XCTAssertEqual(AgentRequestInbox.countdownString(until: unlockDeadline, now: now), "0:48")
        XCTAssertEqual(mock.delivered.last?.title, "Unlock to review a request")
        XCTAssertEqual(mock.delivered.last?.subtitle, "Local agent", "Unverified waiting callers must never inject notification text")
        XCTAssertEqual(autoPopUps, 0)

        // Verified waiting caller shows its trusted name cleanly.
        inbox.updateUnlockWaiting([AgentWaiting(agent: "Claude Code", count: 1, deadline: unlockDeadline, isVerified: true)])
        XCTAssertEqual(mock.delivered.last?.subtitle, "Claude Code")

        // Clearing waiting removes delivered notification.
        inbox.updateUnlockWaiting([])
        XCTAssertEqual(inbox.liveCount, 0)
        XCTAssertNil(inbox.unlockWaiting)
        XCTAssertTrue(mock.removedIdentifiers.contains(AgentNotificationPayload.liveIdentifier))

        // In Pop Up Window mode, unlock waiting pops up the non-activating locked panel.
        currentMode = .popUpWindow
        inbox.updateUnlockWaiting([AgentWaiting(agent: "Codex", count: 1, deadline: unlockDeadline)])
        XCTAssertEqual(autoPopUps, 1)
        XCTAssertTrue(inbox.panelVisible)
    }

    // MARK: - 10. Address Grouping & Panel Geometry

    func testAddressGroupingAndPanelFramePositioning() {
        let lines = AgentRequestInbox.groupedAddressLines(Self.recipient)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "0xfB69 1609 5ca1 df60 bB79")
        XCTAssertEqual(lines[1], "Ce92 cE3E a74c 37c5 d359")
        XCTAssertEqual(AgentRequestInbox.shortAddress(Self.walletAddress), "0x5aAe\u{2026}eAed")

        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let anchor = NSRect(x: 1200, y: 875, width: 48, height: 25)
        let anchored = AgentRequestPanelController.panelFrame(
            size: NSSize(width: 440, height: 400),
            presentation: .anchored,
            statusItemRect: anchor,
            visibleFrame: visible
        )
        XCTAssertEqual(anchored.maxY, anchor.minY)
        XCTAssertLessThanOrEqual(anchored.maxX, visible.maxX - 8)

        let floating = AgentRequestPanelController.panelFrame(
            size: NSSize(width: 440, height: 400),
            presentation: .floatingPopUp,
            statusItemRect: anchor,
            visibleFrame: visible
        )
        XCTAssertEqual(floating.maxX, visible.maxX - 16)
        XCTAssertEqual(floating.maxY, visible.maxY - 10)
    }

    // MARK: - 11. Real SwiftUI Layout & Visual Snapshot Verification

    func testRenderSwiftUIPanelsLightAndDark() throws {
        let now = Date()
        let outDir = ProcessInfo.processInfo.environment["PASSWORDPIE_SAVE_SNAPSHOTS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        func render(_ view: some View, dark: Bool, name: String) throws {
            let framed = view
                .environment(\.colorScheme, dark ? .dark : .light)
                .padding(16)
                .background(dark ? Color(hex: 0x161413) : Color(hex: 0xE5DFD5))
            let host = NSHostingView(rootView: framed)
            let size = host.fittingSize
            XCTAssertGreaterThan(size.width, 300, "\(name) width too small")
            XCTAssertGreaterThan(size.height, 150, "\(name) height too small")
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                XCTFail("Could not create bitmap rep for \(name)")
                return
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            if let outDir, let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: outDir.appendingPathComponent("\(name).png"))
            }
        }

        // 1. Multi-request (Secret active, Light Mode)
        let multiInbox = AgentRequestInbox(notifications: MockNotificationCenter(), mode: { .menuBarOnly }, clock: { now })
        multiInbox.enqueueSecret(Self.makeSecretModel(), deadline: now.addingTimeInterval(102))
        multiInbox.enqueueWallet(try Self.makeWalletModel(), deadline: now.addingTimeInterval(115))
        multiInbox.updateAsyncCounts(otherMacs: 1, waitingSaves: 0)
        try render(
            AgentRequestPanelRootView(inbox: multiInbox, presentation: .anchored, onUnlock: {}, onOpenAsync: {}, onClose: {}),
            dark: false,
            name: "01-multi-secret-light"
        )

        // 2. Single Crypto Payment (Touch ID, Light Mode)
        let walletInbox = AgentRequestInbox(notifications: MockNotificationCenter(), mode: { .menuBarOnly }, clock: { now })
        walletInbox.enqueueWallet(try Self.makeWalletModel(), deadline: now.addingTimeInterval(96))
        try render(
            AgentRequestPanelRootView(inbox: walletInbox, presentation: .anchored, onUnlock: {}, onOpenAsync: {}, onClose: {}),
            dark: false,
            name: "02-single-wallet-light"
        )

        // 3. Elevated Risk Crypto Approval (Pop Up Window, Wallet Master Password)
        let riskInbox = AgentRequestInbox(notifications: MockNotificationCenter(), mode: { .popUpWindow }, clock: { now })
        let riskWallet = try Self.makeWalletModel(
            amountMicros: 1_000_000_000_000,
            chainID: 1,
            selector: "095ea7b3",
            policy: .walletPassword(reasons: [.approval, .unverifiedApprove]),
            walletTitle: "Treasury",
            recipient: Self.unverifiedSpender
        )
        riskInbox.enqueueWallet(riskWallet, deadline: now.addingTimeInterval(78))
        try render(
            AgentRequestPanelRootView(inbox: riskInbox, presentation: .floatingPopUp, onUnlock: {}, onOpenAsync: {}, onClose: {}),
            dark: false,
            name: "03-elevated-risk-popup-light"
        )

        // 4. Vault Locked (Real unlock timer)
        let lockedInbox = AgentRequestInbox(notifications: MockNotificationCenter(), mode: { .menuBarOnly }, clock: { now })
        lockedInbox.updateUnlockWaiting([AgentWaiting(agent: "Claude Code", count: 1, deadline: now.addingTimeInterval(48))])
        try render(
            AgentRequestPanelRootView(inbox: lockedInbox, presentation: .anchored, onUnlock: {}, onOpenAsync: {}, onClose: {}),
            dark: false,
            name: "04-vault-locked-light"
        )

        // 5. Dark Mode Multi-request
        try render(
            AgentRequestPanelRootView(inbox: multiInbox, presentation: .anchored, onUnlock: {}, onOpenAsync: {}, onClose: {}),
            dark: true,
            name: "05-multi-secret-dark"
        )
    }
}
#endif
