import Foundation
import XCTest
@testable import PasswordPieAgent

final class WalletBrokerTests: XCTestCase {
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
private final class TestWalletService: WalletSigningBroker {
    var item = AgentItem(id: UUID(), database: FakeVault.path, folder: ["Agents"], title: "Studio", fields: [], attachments: [])
    var address = "0xabc"
    var shared = true
    var paused = false
    var calls = 0
    var beforeReturn: (() -> Void)?
    var waits = false
    var withdrawn = false
    func sharedWallets() -> [AgentItem] { shared ? [item] : [] }
    func summary(for item: AgentItem) -> AgentWalletSummary? {
        .init(ref: "pp://Agents/Studio", idRef: AgentReference.id(item.id), title: item.title, folder: "Agents", address: address,
              network: "Polygon", dailyLimitUsd: "1000", signedTodayUsd: "10", resetsAtUtc: "00:00", signingPaused: paused)
    }
    func log(for item: AgentItem) throws -> [AgentWalletLogEntry] { [] }
    func sign(_ intent: WalletIntent, for item: AgentItem, permitted: @escaping @MainActor () -> Bool) async throws -> AgentWalletSignature {
        calls += 1
        beforeReturn?()
        if waits { try await Task.sleep(nanoseconds: 300_000_000) }
        guard permitted() else { throw AgentErrorCode.denied }
        return .init(address: "0xabc", signature: "sig", signedTransaction: nil, digest: "digest",
                     actionSummary: "Order", signedTodayUsd: "10", dailyLimitUsd: "1000")
    }
    func withdraw(_ id: UUID) { withdrawn = true }
}

extension WalletBrokerTests {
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
