import Foundation
import XCTest
@testable import PasswordPieAgent

final class WalletBrokerTests: XCTestCase {
    @MainActor
    func testWalletAddressFieldAloneDoesNotDisableAnOrdinaryLogin() async {
        let vault = FakeVault(), approvals = FakeApprover(), logins = FakeLogins()
        let item = vault.add("Exchange", password: "ordinary", fields: ["Wallet Address": "public"])
        XCTAssertFalse(item.isWallet)
        XCTAssertFalse(item.has(.custom("Wallet Address")))
        XCTAssertEqual(AgentResolver.search(nil, in: [item]), [item])
        let broker = VaultBroker(vault: vault, approver: approvals, grants: NoAgentGrants(), activity: MemoryActivity()) { true }
        broker.logins = logins
        logins.websites[item.id] = ["https://example.org/"]
        logins.target?.page = .url("https://example.org/")
        approvals.script = [.allow([0])]
        let response = await broker.handle(.login(AgentReference.id(item.id)), from: Callers.make())
        XCTAssertNil(response.errorCode)
        XCTAssertEqual(logins.plans.first?.item.id, item.id)
    }

    func testWalletMaterialIsNeverASecretReferenceOrSaveTarget() throws {
        for field in ["PasswordPie.Wallet.Keystore", "passwordpie.WALLET.keystore", "Private Key", "Mnemonic", "seed phrase", "Seed"] {
            let item = AgentItem(id: UUID(), database: "a", folder: [], title: "W", fields: [field], attachments: [])
            let ref = try AgentReference(AgentReference.id(item.id, field: .custom(field)))
            XCTAssertEqual(AgentResolver.resolve(ref, in: [item]), .notAvailable)
            XCTAssertNotNil(VaultBroker.unsavable(.custom(field)))
            XCTAssertFalse(item.listed(covered: true).fields.contains(field))
        }
    }

    @MainActor
    func testEvenAStandingPermissionCannotHandOutAWallet() async throws {
        let vault = FakeVault(), grants = GrantEverything(), approvals = FakeApprover()
        let item = vault.add("W", password: "secret", fields: ["PasswordPie.Wallet.Keystore": "blob", "seed": "words"])
        let broker = VaultBroker(vault: vault, approver: approvals, grants: grants, activity: MemoryActivity()) { true }
        for kind in [AgentRequestKind.use, .read] {
            for field in [AgentField.password, .custom("seed"), .custom("PasswordPie.Wallet.Keystore")] {
                let ref = AgentReference.id(item.id, field: field)
                var request = AgentRequest.use([AgentSecretRequest(name: "X", ref: ref, delivery: kind == .use ? .env : .shown)])
                request.type = kind
                approvals.script = [.allow([0])]
                let answer = await broker.handle(request, from: Callers.make())
                XCTAssertEqual(answer.errorCode, .notAvailable)
                XCTAssertNil(answer.secrets)
            }
        }
        let logins = FakeLogins()
        logins.websites[item.id] = ["https://example.org/"]
        broker.logins = logins
        let attempted = await broker.handle(.login(AgentReference.id(item.id)), from: Callers.make())
        XCTAssertEqual(attempted.errorCode, .notAvailable)
        XCTAssertTrue(logins.targetsAsked.isEmpty)
        let folders = ScriptedFolders()
        folders.subjects = [AgentCheckSubject(file: "wallet.env", name: "X", folder: item.folder, title: item.title,
                                             field: .custom("seed"), expected: Data())]
        broker.folders = folders
        var check = AgentRequest(type: .check, id: 2)
        check.folder = "/tmp/test"
        let compared = await broker.handle(check, from: Callers.make())
        XCTAssertEqual(compared.checks?.first?.status, .missing)
        guard case .failure = VaultBroker.saveTarget(try AgentReference(AgentReference.id(item.id)), in: [item]) else {
            return XCTFail("a standard field of a wallet was writable")
        }
        XCTAssertEqual(vault.secretReads, 0)
        XCTAssertEqual(grants.asked, 0)
        XCTAssertTrue(approvals.prompts.isEmpty)
    }
}

@MainActor
final class TestWalletService: WalletSigningBroker {
    var item = AgentItem(id: UUID(), database: FakeVault.path, folder: ["Agents"], title: "Studio", fields: [], attachments: [])
    var address = "0xabc"
    var shared = true
    var paused = false
    var calls = 0
    var summaries = 0
    var stateChecks = 0
    func signingState(for item: AgentItem) -> (address: String, paused: Bool)? {
        stateChecks += 1
        return (address, paused)
    }
    var others: [AgentItem] = []
    var failure: Error?
    var beforeReturn: (() -> Void)?
    var waits = false
    var withdrawn = false
    func sharedWallets() -> [AgentItem] { shared ? [item] + others : [] }
    func summary(for item: AgentItem) -> AgentWalletSummary? {
        summaries += 1
        return .init(ref: "pp://Agents/Studio", idRef: AgentReference.id(item.id), title: item.title, folder: "Agents", address: address,
              network: "Polygon", dailyLimitUsd: "1000", signedTodayUsd: "10", resetsAtUtc: "00:00", signingPaused: paused)
    }
    func log(for item: AgentItem) throws -> [AgentWalletLogEntry] { [] }
    func sign(_ intent: WalletIntent, for item: AgentItem, permitted: @escaping @MainActor () -> Bool) async throws -> AgentWalletSignature {
        calls += 1
        beforeReturn?()
        if let failure { throw failure }
        if waits { try await Task.sleep(nanoseconds: 300_000_000) }
        guard permitted() else { throw AgentErrorCode.denied }
        return .init(address: "0xabc", signature: "sig", signedTransaction: "signed-output", digest: "digest",
                     actionSummary: "Order", signedTodayUsd: "10", dailyLimitUsd: "1000")
    }
    func withdraw(_ id: UUID) { withdrawn = true }
}

/// A second database may still be locked even though one is already serving agents.
@MainActor
private final class PartlyOpenVault: AgentVault {
    var agentVaultLocked: Bool { false }
    var agentOpenDatabases = ["/open.kdbx"]
    var agentLockedDatabases = 1
    func agentDatabaseIsOpen(_ path: String) -> Bool { agentOpenDatabases.contains(path) }
    func agentSharedItems() -> [AgentItem] { [] }
    func agentSecret(_ item: AgentItem, field: AgentField) -> Data? { XCTFail(); return nil }
}

extension WalletBrokerTests {
    private func walletRequest(_ action: WalletReadAction? = nil, wait: Int = 0) -> AgentRequest {
        var request = AgentRequest(type: action == nil ? .walletSign : .walletRead, id: 11)
        request.wait = wait
        request.walletAction = action
        if action != .list { request.walletRef = "pp://Agents/Studio" }
        if action == nil { request.transaction = #"{"type":2,"data":"planted-payload"}"# }
        return request
    }

    @MainActor
    func testUnavailableWalletGuidanceDoesNotRevealWhetherItExists() async throws {
        let service = TestWalletService()
        service.shared = false
        let broker = VaultBroker(vault: FakeVault(), approver: FakeApprover(), grants: NoAgentGrants(), activity: MemoryActivity()) { true }
        broker.wallets = service
        for (client, list) in [("cli", "passwordpie wallet list"), ("mcp", "passwordpie_wallet_list")] {
            for var request in [walletRequest(.address), walletRequest(.log), walletRequest()] {
                request.client = client
                let unshared = await broker.handle(request, from: Callers.make())
                request.walletRef = "pp://Agents/Absent"
                let absent = await broker.handle(request, from: Callers.make())
                XCTAssertEqual(unshared.errorCode, .notAvailable)
                XCTAssertEqual(unshared, absent)
                let detail = try XCTUnwrap(unshared.detail)
                XCTAssertTrue(detail.contains(list))
                XCTAssertTrue(detail.contains("its Share with Agents switch"))
                XCTAssertFalse(detail.contains("folder"))
            }
        }
        XCTAssertEqual(service.calls, 0)
    }

    @MainActor
    func testSameDatabaseDuplicateUUIDFailsClosedEvenWithDifferentTitles() async {
        let service = TestWalletService()
        let broker = VaultBroker(vault: FakeVault(), approver: FakeApprover(), grants: NoAgentGrants(), activity: MemoryActivity()) { true }
        broker.wallets = service
        var copy = service.item
        copy.title = "Elsewhere"
        service.others = [copy]
        let list = await broker.handle(walletRequest(.list), from: Callers.make())
        XCTAssertEqual(list.wallets, [])
        for var request in [walletRequest(.address), walletRequest(.log), walletRequest()] {
            for ref in ["pp://Agents/Studio", AgentReference.id(copy.id)] {
                request.walletRef = ref
                let response = await broker.handle(request, from: Callers.make())
                XCTAssertEqual(response.errorCode, .duplicate)
            }
        }
        XCTAssertEqual(service.calls, 0)
        service.others = []
        service.beforeReturn = { [weak service] in service?.others = [copy] }
        let changed = await broker.handle(walletRequest(), from: Callers.make())
        XCTAssertEqual(changed.errorCode, .duplicate)
        XCTAssertNil(changed.walletSignature)
    }

    @MainActor
    func testSigningDoesNotQueryTheSpendingSummaryDuringRevalidation() async {
        let service = TestWalletService()
        let broker = VaultBroker(vault: FakeVault(), approver: FakeApprover(), grants: NoAgentGrants(), activity: MemoryActivity()) { true }
        broker.wallets = service
        let result = await broker.handle(walletRequest(), from: Callers.make())
        XCTAssertNotNil(result.walletSignature)
        XCTAssertEqual(service.summaries, 0)
        let log = await broker.handle(walletRequest(.log), from: Callers.make())
        XCTAssertNil(log.errorCode)
        XCTAssertEqual(service.summaries, 0)
    }

    @MainActor
    func testQueuedSignRechecksBothSessionAndProgramBlocks() async {
        let caller = Callers.make()
        for key in [caller.sessionKey, DenialLimiter.programKey(caller)] {
            let service = TestWalletService(), activity = MemoryActivity()
            let broker = VaultBroker(vault: FakeVault(), approver: FakeApprover(), grants: NoAgentGrants(), activity: activity) { true }
            broker.wallets = service
            await broker.acquire(caller.sessionKey)
            let request = walletRequest()
            let queued = Task { await broker.handle(request, from: caller) }
            let resolved = await eventually { service.stateChecks > 0 }
            XCTAssertTrue(resolved)
            for _ in 0..<DenialLimiter.denials { broker.limiter.recordDenial(key, now: broker.clock()) }
            broker.release(caller.sessionKey)
            let response = await queued.value
            XCTAssertEqual(response.errorCode, .tooManyRequests)
            XCTAssertEqual(service.calls, 0)
            XCTAssertEqual(activity.records.map(\.outcome), [.tooManyRequests])
        }
    }

    @MainActor
    func testEachWalletRequestLogsOnlyCallerReferenceAndOutcome() async {
        let service = TestWalletService(), activity = MemoryActivity(), caller = Callers.make()
        let broker = VaultBroker(vault: FakeVault(), approver: FakeApprover(), grants: NoAgentGrants(), activity: activity) { true }
        broker.wallets = service
        for request in [walletRequest(.list), walletRequest(.address), walletRequest(.log)] {
            _ = await broker.handle(request, from: caller)
        }
        var request = walletRequest()
        request.reason = "planted-reason"
        _ = await broker.handle(request, from: caller)
        service.failure = AgentErrorCode.denied
        request.transaction = nil
        request.typedData = #"{"message":"planted-typed"}"#
        _ = await broker.handle(request, from: caller)
        service.paused = true
        _ = await broker.handle(request, from: caller)
        request.typedData = "planted-raw"
        _ = await broker.handle(request, from: caller)
        request.argv = ["planted-argv"]
        _ = await broker.handle(request, from: caller)
        broker.isEnabled = { false }
        _ = await broker.handle(request, from: caller)
        let lines = activity.records
        XCTAssertEqual(lines.map(\.outcome), [.listed, .shown, .shown, .allowedOnce, .denied, .signingPaused,
                                             .blindSignForbidden, .usage, .accessOff])
        XCTAssertEqual(lines.map(\.kind), Array(repeating: "walletRead", count: 3) + Array(repeating: "walletSign", count: 6))
        for line in lines {
            XCTAssertEqual(line.agent, caller.agentName)
            XCTAssertEqual(line.project, caller.project)
            XCTAssertEqual(line.items, ["pp://Agents/Studio"])
            XCTAssertNil(line.reason)
            XCTAssertNil(line.command)
        }
        let encoded = String(decoding: AgentCoding.encode(lines), as: UTF8.self)
        for forbidden in ["planted-", "signed-output", "\"sig\"", "digest"] {
            XCTAssertFalse(encoded.contains(forbidden))
        }
    }

    @MainActor
    func testNamedWalletWaitsForItsDatabaseNotJustAnyDatabase() async {
        for var request in [walletRequest(.address), walletRequest(.log), walletRequest()] {
            let vault = PartlyOpenVault(), service = TestWalletService(), caller = Callers.make()
            let broker = VaultBroker(vault: vault, approver: FakeApprover(), grants: NoAgentGrants(), activity: MemoryActivity()) { true }
            broker.wallets = service
            if request.walletAction == .log { request.walletRef = AgentReference.id(service.item.id) }
            let list = await broker.handle(walletRequest(.list, wait: 1), from: caller)
            XCTAssertEqual(list.wallets, [])
            let locked = await broker.handle(request, from: caller)
            XCTAssertEqual(locked.errorCode, .locked)
            request.wait = 3
            let waiting = Task { await broker.handle(request, from: caller) }
            let visible = await eventually(timeout: 1) { !broker.waiting.isEmpty }
            XCTAssertTrue(visible)
            vault.agentOpenDatabases.append(service.item.database)
            vault.agentLockedDatabases = 0
            broker.vaultStateChanged()
            let answer = await waiting.value
            XCTAssertNil(answer.errorCode)
            XCTAssertTrue(broker.waiting.isEmpty)
            XCTAssertEqual(service.calls, request.type == .walletSign ? 1 : 0)
            service.shared = false
            let missing = await broker.handle(request, from: caller)
            XCTAssertEqual(missing.errorCode, .notAvailable)
        }
    }

    @MainActor
    func testOnlyExplicitDenialRecordsAStrike() async {
        enum LedgerFailure: Error { case unavailable }
        let caller = Callers.make(), service = TestWalletService(), activity = MemoryActivity()
        let broker = VaultBroker(vault: FakeVault(), approver: FakeApprover(), grants: NoAgentGrants(), activity: activity) { true }
        broker.wallets = service
        for code in [AgentErrorCode.locked, .signingPaused, .appUnavailable] {
            service.failure = code
            let answer = await broker.handle(walletRequest(), from: caller)
            XCTAssertEqual(answer.errorCode, code)
        }
        service.failure = LedgerFailure.unavailable
        let ledgerError = await broker.handle(walletRequest(), from: caller)
        XCTAssertEqual(ledgerError.errorCode, .appUnavailable)
        XCTAssertTrue(ledgerError.detail?.contains("local signing ledger") == true)
        XCTAssertEqual(activity.records.map(\.outcome), [.locked, .signingPaused, .appUnavailable, .appUnavailable])
        service.failure = AgentErrorCode.denied
        for _ in 0..<DenialLimiter.denials {
            let denied = await broker.handle(walletRequest(), from: caller)
            XCTAssertEqual(denied.errorCode, .denied)
        }
        let blocked = await broker.handle(walletRequest(), from: caller)
        XCTAssertEqual(blocked.errorCode, .tooManyRequests)
    }

    @MainActor
    func testWithdrawalLockAndPauseDuringApprovalAreNotDenials() async {
        let caller = Callers.make(), vault = FakeVault(), service = TestWalletService()
        let broker = VaultBroker(vault: vault, approver: FakeApprover(), grants: NoAgentGrants(), activity: MemoryActivity()) { true }
        broker.wallets = service
        for code in [AgentErrorCode.locked, .signingPaused, .appUnavailable] {
            service.beforeReturn = { [weak broker, weak service] in
                vault.locked = code == .locked
                service?.paused = code == .signingPaused
                broker?.vaultStateChanged(voidingApprovals: true)
            }
            let answer = await broker.handle(walletRequest(), from: caller)
            XCTAssertEqual(answer.errorCode, code)
            XCTAssertNil(answer.walletSignature)
            vault.locked = false
            service.paused = false
        }
        service.beforeReturn = nil
        let allowed = await broker.handle(walletRequest(), from: caller)
        XCTAssertNotNil(allowed.walletSignature)
    }

    @MainActor
    func testWithdrawnPromptKeepsTheServicesLockOrPauseReason() async {
        let service = TestWalletService()
        let broker = VaultBroker(vault: FakeVault(), approver: FakeApprover(), grants: NoAgentGrants(), activity: MemoryActivity()) { true }
        broker.wallets = service
        service.beforeReturn = { [weak broker] in broker?.vaultStateChanged(voidingApprovals: true) }
        for code in [AgentErrorCode.locked, .signingPaused] {
            service.failure = code
            let response = await broker.handle(walletRequest(), from: Callers.make())
            XCTAssertEqual(response.errorCode, code)
        }
    }

    @MainActor
    func testDedicatedProtocolRechecksAccessAndNeverUsesGrants() async throws {
        let vault = FakeVault(), grants = GrantEverything(), approvals = FakeApprover(), service = TestWalletService()
        let broker = VaultBroker(vault: vault, approver: approvals, grants: grants, activity: MemoryActivity()) { true }
        broker.wallets = service
        var req = AgentRequest(type: .walletRead, id: 1)
        req.wait = 0
        func ask() async -> AgentResponse { await broker.handle(req, from: Callers.make()) }
        req.walletAction = .list
        var answer = await ask()
        XCTAssertEqual(answer.wallets?.first?.address, "0xabc")
        req.walletRef = AgentReference.id(service.item.id)
        req.walletAction = .address
        answer = await ask()
        XCTAssertEqual(answer.wallet?.title, "Studio")
        req.walletAction = .log
        answer = await ask()
        XCTAssertEqual(answer.walletLog, [])
        req.type = .walletSign
        req.walletAction = nil
        req.transaction = "0x" + String(repeating: "11", count: 32)
        answer = await ask()
        XCTAssertEqual(answer.errorCode, .blindSignForbidden)
        for raw in [#"{"hash":"0x12"}"#, #"{"method":"eth_sign","params":[]}"#, #"{"digest":"0x123"}"#] {
            req.transaction = raw
            answer = await ask()
            XCTAssertEqual(answer.errorCode, .blindSignForbidden)
        }
        req.transaction = #"{"type":2}"#
        service.paused = true
        answer = await ask()
        XCTAssertEqual(answer.errorCode, .signingPaused)
        service.paused = false
        vault.locked = true
        answer = await ask()
        XCTAssertEqual(answer.errorCode, .locked)
        vault.locked = false
        service.shared = false
        answer = await ask()
        XCTAssertEqual(answer.errorCode, .notAvailable)
        service.shared = true
        vault.switchedOff.insert(FakeVault.path)
        answer = await ask()
        XCTAssertEqual(answer.errorCode, .notAvailable)
        vault.switchedOff = []
        XCTAssertEqual(service.calls, 0)
        service.beforeReturn = { service.shared = false }
        answer = await ask()
        XCTAssertNil(answer.walletSignature)
        service.shared = true
        service.beforeReturn = { service.address = "0xdef" }
        answer = await ask()
        XCTAssertNil(answer.walletSignature)
        service.address = "0xabc"
        service.beforeReturn = nil
        answer = await ask()
        XCTAssertEqual(answer.walletSignature?.signature, "sig")
        XCTAssertNil(answer.secrets)
        service.waits = true
        broker.approvalSeconds = 0.02
        answer = await ask()
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertTrue(service.withdrawn)
        XCTAssertNil(answer.request)
        XCTAssertEqual(grants.asked, 0)
        XCTAssertTrue(approvals.prompts.isEmpty)
    }
}
