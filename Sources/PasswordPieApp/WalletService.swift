#if PP_DIRECT
import Foundation
import PasswordPieAgent
import PasswordPieCore

/// The approval view sees the app's immutable decode, not the encrypted field or an agent's account of it.
struct WalletApproval {
    let id: UUID
    let item: AgentItem
    let wallet: CryptoWallet
    let signedToday: UInt64?
    let decision: WalletPolicyDecision
    let request: DecodedSigningRequest
    let caller: AgentCaller
    let reason: String?
    let via: String?
    let verifyPassword: @MainActor (String) async -> Bool
}

enum WalletApprovalDecision {
    case deny
    case touchID
    case dismissed
    case walletPassword
}

@MainActor
protocol WalletApprover: AnyObject {
    func present(_ prompt: WalletApproval) async -> WalletApprovalDecision
    func withdraw(_ id: UUID)
}

/// Local opt-in binding. This is not a database unlock and never returns a wallet password.
/// Implementations must bind to this exact keystore, not just to the entry ID or public address.
@MainActor
protocol WalletQuickSignBinding: AnyObject {
    func available(address: String, keystore: String) -> Bool
    func privateKey(address: String, keystore: String) throws -> Data
}

@MainActor
final class WalletService: WalletSigningBroker {
    static let ledgerChanged = Notification.Name("PasswordPie.WalletLedgerChanged")
    private let session: VaultSession
    let ledger: WalletSigningLedger
    var approver: WalletApprover?
    var quickSign: WalletQuickSignBinding?
    var openKey: @MainActor (String, String, String) async throws -> WalletKeyBuffer = WalletKeyBuffer.open
    var makeConfirmation: () -> OwnerConfirmation = { SystemOwnerConfirmation() }
    private var pending: [UUID: (item: AgentItem, entry: VaultEntry)] = [:]
    private var confirming: [UUID: OwnerConfirmation] = [:]

    init(session: VaultSession, ledger: WalletSigningLedger) {
        self.session = session
        self.ledger = ledger
        session.walletService = self
    }

    var store: WalletQuickSignStore? { quickSign as? WalletQuickSignStore }

    /// Only the owner's sharing, setup and authenticated edit flows may initialize local accounting.
    func enroll(_ address: String) throws {
        try FileManager.default.createDirectory(at: ledger.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ledger.enroll(address: address)
        NotificationCenter.default.post(name: Self.ledgerChanged, object: self)
    }

    // Block approvals while a pause or edit is waiting for the database write, not just after it.
    private var changing = Set<String>()

    func beginChange(_ address: String) -> Bool {
        guard changing.insert(address.lowercased()).inserted else { return false }
        withdraw(for: address)
        return true
    }

    func withdraw(for address: String) {
        for (id, snapshot) in pending where snapshot.entry.value(for: CryptoWallet.addressKey).lowercased() == address.lowercased() {
            withdraw(id)
        }
    }

    func endChange(_ address: String) { changing.remove(address.lowercased()) }

    func lock() {
        for id in Array(pending.keys) { withdraw(id) }
        changing.removeAll()
    }

    func sharedWallets() -> [AgentItem] { session.sharedWalletItems() }

    private func wallet(_ item: AgentItem) -> CryptoWallet? {
        guard let entry = session.sharedWalletEntry(item) else { return nil }
        return try? CryptoWallet(entry: entry)
    }

    func summary(for item: AgentItem) -> AgentWalletSummary? {
        guard let wallet = wallet(item) else { return nil }
        let now = Date()
        return AgentWalletSummary(
            ref: AgentReference.path(folder: item.folder, title: item.title), idRef: AgentReference.id(item.id),
            title: item.title, folder: item.folderText, address: wallet.address, network: wallet.network,
            dailyLimitUsd: CryptoWallet.usd(wallet.dailyLimitMicros),
            signedTodayUsd: try? CryptoWallet.usd(ledger.signedToday(address: wallet.address, now: now)),
            resetsAtUtc: ISO8601DateFormatter().string(from: WalletSigningLedger.reset(after: now)), signingPaused: wallet.paused || changing.contains(wallet.address.lowercased())
        )
    }

    func log(for item: AgentItem) throws -> [AgentWalletLogEntry] {
        guard let wallet = wallet(item) else { throw AgentErrorCode.notAvailable }
        let formatter = ISO8601DateFormatter()
        guard let records = try? ledger.log(address: wallet.address) else { throw AgentErrorCode.appUnavailable }
        return records.map {
            AgentWalletLogEntry(time: formatter.string(from: $0.time), chainId: $0.chainID,
                                actionSummary: $0.summary, digest: $0.digest, status: $0.status)
        }
    }

    func withdraw(_ id: UUID) {
        pending[id] = nil
        confirming.removeValue(forKey: id)?.cancel()
        approver?.withdraw(id)
    }

    func revalidate() {
        for (id, snapshot) in pending where session.sharedWalletEntry(snapshot.item) != snapshot.entry { withdraw(id) }
    }

    func sign(_ intent: WalletIntent, for item: AgentItem, permitted: @escaping @MainActor () -> Bool) async throws -> AgentWalletSignature {
        let request: DecodedSigningRequest
        do {
            if let tx = intent.transaction { request = try DecodedSigningRequest(transaction: tx) }
            else if let typed = intent.typedData { request = try DecodedSigningRequest(typedData: typed) }
            else { throw WalletPayloadError.blindSignForbidden }
        } catch WalletPayloadError.blindSignForbidden {
            throw AgentErrorCode.blindSignForbidden
        } catch { throw AgentErrorCode.usage }
        guard let entry = session.sharedWalletEntry(item), let wallet = try? CryptoWallet(entry: entry) else {
            throw AgentErrorCode.notAvailable
        }
        guard !wallet.paused, !changing.contains(wallet.address.lowercased()) else { throw AgentErrorCode.signingPaused }
        guard let approver else { throw AgentErrorCode.appUnavailable }
        let id = intent.id
        let keystore = entry.value(for: CryptoWallet.keystoreKey)
        pending[id] = (item, entry)
        var unlocked: WalletKeyBuffer?
        defer {
            unlocked = nil
            pending[id] = nil
            confirming[id] = nil
        }
        func check() throws {
            guard !session.locked else { throw AgentErrorCode.locked }
            guard !changing.contains(wallet.address.lowercased()), self.wallet(item)?.paused != true else {
                throw AgentErrorCode.signingPaused
            }
            guard pending[id] != nil, !Task.isCancelled, permitted(), session.sharedWalletEntry(item) == entry else {
                throw AgentErrorCode.appUnavailable
            }
        }
        let now = Date()
        let decision = ledger.evaluate(wallet: wallet, request: request, now: now)
        guard let today = try? ledger.signedToday(address: wallet.address, now: now) else { throw AgentErrorCode.appUnavailable }
        if case .walletPassword(let risks) = decision, risks.contains(.ledgerUnavailable) {
            throw AgentErrorCode.appUnavailable
        }
        func ask(_ policy: WalletPolicyDecision) async throws -> WalletApprovalDecision {
            try check()
            let verify: @MainActor (String) async -> Bool = { [weak self] password in
                guard case .walletPassword = policy, let self, !password.isEmpty, self.pending[id] != nil,
                      !Task.isCancelled, permitted(), self.session.sharedWalletEntry(item) == entry,
                      let proof = try? await self.openKey(keystore, password, wallet.address),
                      !Task.isCancelled, self.pending[id] != nil, permitted(),
                      self.session.sharedWalletEntry(item) == entry else { return false }
                unlocked = proof
                return true
            }
            let answer = await approver.present(WalletApproval(id: id, item: item, wallet: wallet, signedToday: today, decision: policy,
                                                              request: request, caller: intent.caller, reason: intent.reason,
                                                              via: intent.via, verifyPassword: verify))
            try check()
            switch answer {
            case .deny: throw AgentErrorCode.denied
            case .dismissed: throw AgentErrorCode.appUnavailable
            default: return answer
            }
        }

        var key = Data()
        defer { Secp256k1.wipe(&key) }
        var authorized = WalletAuthorization.walletPassword
        if decision == .touchID, let quickSign, quickSign.available(address: wallet.address, keystore: keystore) {
            guard case .touchID = try await ask(.touchID) else { throw AgentErrorCode.appUnavailable }
            let confirmation = makeConfirmation()
            confirming[id] = confirmation
            let confirmed = await confirmation.confirm(reason: "sign \(request.summary) from \(wallet.address)")
            try check()
            confirming[id] = nil
            guard confirmed else { throw AgentErrorCode.appUnavailable }
            if let bound = try? quickSign.privateKey(address: wallet.address, keystore: keystore) {
                key = bound
                authorized = .touchID
            }
        }
        if authorized == .walletPassword {
            let policy = decision == .touchID ? WalletPolicyDecision.walletPassword(reasons: [.quickSignDisabled]) : decision
            guard case .walletPassword = try await ask(policy), let proof = unlocked else { throw AgentErrorCode.appUnavailable }
            key = proof.take()
        }
        try check()
        defer { NotificationCenter.default.post(name: Self.ledgerChanged, object: self) }
        let signed: WalletSigningLedger.Signature
        do { signed = try ledger.sign(wallet: wallet, request: request, authorized: authorized, privateKey: key) }
        catch { throw AgentErrorCode.appUnavailable }
        // Ethereum typed-data consumers expect v, while transaction serialization takes yParity.
        var signature = signed.bytes
        if request.action == .eip712TypedData { signature[64] += 27 }
        return AgentWalletSignature(address: wallet.address, signature: "0x" + signature.ethereumHex,
                                    signedTransaction: signed.transaction.map { "0x" + $0.ethereumHex },
                                    digest: "0x" + request.digest.ethereumHex, actionSummary: request.summary,
                                    signedTodayUsd: try? CryptoWallet.usd(ledger.signedToday(address: wallet.address)),
                                    dailyLimitUsd: CryptoWallet.usd(wallet.dailyLimitMicros))
    }
}
#endif
