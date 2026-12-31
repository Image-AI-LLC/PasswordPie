import Foundation

/// The tool can supply bytes, never a display summary, a digest to sign, or an authentication decision.
public struct WalletIntent: Sendable {
    public let id: UUID
    public let transaction: Data?
    public let typedData: Data?
    public let caller: AgentCaller
    public let reason: String?
    public let via: String?
}

/// Implemented only by the app. No Core dependency or generic secret delivery in the socket protocol.
@MainActor
public protocol WalletSigningBroker: AnyObject {
    func sharedWallets() -> [AgentItem]
    func summary(for item: AgentItem) -> AgentWalletSummary?
    func log(for item: AgentItem) throws -> [AgentWalletLogEntry]
    func sign(_ intent: WalletIntent, for item: AgentItem, permitted: @escaping @MainActor () -> Bool) async throws -> AgentWalletSignature
    func withdraw(_ id: UUID)
    func revalidate()
}

extension WalletSigningBroker {
    public func revalidate() {}
}

extension VaultBroker {
    func wallet(_ request: AgentRequest, caller: AgentCaller) async -> AgentResponse {
        do {
            return try await handleWallet(request, caller: caller)
        } catch {
            let code = error as? AgentErrorCode ?? .denied
            if code == .denied { limiter.recordDenial(by: caller, now: clock()) }
            return .error(code, id: request.id)
        }
    }

    private func handleWallet(_ request: AgentRequest, caller: AgentCaller) async throws -> AgentResponse {
        let signing = request.type == .walletSign
        guard request.secrets == nil, request.value == nil, request.base64 == nil, request.ticket == nil,
              request.argv == nil, request.program == nil, request.environment == nil,
              request.url == nil, request.folder == nil else { throw AgentErrorCode.usage }
        if signing {
            guard request.walletAction == nil, (request.transaction == nil) != (request.typedData == nil),
                  let payload = request.transaction ?? request.typedData else {
                throw AgentErrorCode.blindSignForbidden
            }
            guard payload.utf8.count <= AgentConstants.maxWalletPayloadBytes else { throw AgentErrorCode.usage }
            if WalletPayloadGuard.isBlind(payload) { throw AgentErrorCode.blindSignForbidden }
        } else if request.walletAction == nil || request.transaction != nil || request.typedData != nil {
            throw AgentErrorCode.usage
        }
        guard let wallets else { throw AgentErrorCode.notAvailable }
        guard await waitForUnlock(request, caller: caller, count: 1) else { throw AgentErrorCode.locked }
        guard isEnabled(), !Task.isCancelled else { throw AgentErrorCode.accessOff }
        func shared() -> [AgentItem] {
            let open = Set(vault.agentOpenDatabases)
            return wallets.sharedWallets().filter { open.contains($0.database) }
        }
        var answer = AgentResponse(type: request.type.rawValue, id: request.id)
        if request.walletAction == .list {
            answer.wallets = shared().compactMap(wallets.summary)
            return answer
        }
        guard let ref = request.walletRef, let reference = try? AgentReference(ref) else { throw AgentErrorCode.usage }
        // Unlike an ordinary pp:// reference, a wallet has no field suffix.
        let all = shared()
        let candidates: [AgentItem]
        switch reference.target {
        case .id(let id, _) where ref.split(separator: "/").count == 3:
            candidates = all.filter { $0.id == id }
        case .path(let readings):
            guard let path = readings.first else { throw AgentErrorCode.usage }
            candidates = all.filter { $0.folder == path.folder && $0.title == path.title }
        default:
            throw AgentErrorCode.usage
        }
        guard let item = candidates.first else { throw AgentErrorCode.notAvailable }
        if AgentResolver.isDuplicate(item, in: all) { throw AgentErrorCode.duplicate }
        if candidates.count > 1 {
            return .error(.ambiguous, id: request.id, refs: candidates.map { AgentReference.id($0.id) })
        }
        guard let summary = wallets.summary(for: item) else { throw AgentErrorCode.notAvailable }
        if !signing {
            if request.walletAction == .address { answer.wallet = summary }
            else { answer.walletLog = try wallets.log(for: item) }
            return answer
        }
        guard !summary.signingPaused else { throw AgentErrorCode.signingPaused }
        guard !limiter.blocksPrompt(for: caller, now: clock()) else { throw AgentErrorCode.tooManyRequests }
        await acquire(caller.sessionKey)
        defer { release(caller.sessionKey) }
        guard !Task.isCancelled else { throw AgentErrorCode.denied }
        let id = UUID()
        let intent = WalletIntent(id: id, transaction: request.transaction.map { Data($0.utf8) },
                                  typedData: request.typedData.map { Data($0.utf8) }, caller: caller,
                                  reason: request.reason, via: Self.viaText(request))
        walletPrompts.insert(id)
        defer { walletPrompts.remove(id) }
        let allowed: @MainActor () -> Bool = { [weak self] in
            guard let self, self.walletPrompts.contains(id), self.isEnabled(), !self.vault.agentVaultLocked,
                  self.vault.agentOpenDatabases.contains(item.database) else { return false }
            let current = wallets.sharedWallets()
            guard current.contains(item), !AgentResolver.isDuplicate(item, in: current),
                  let latest = wallets.summary(for: item) else { return false }
            return !latest.signingPaused && latest.address == summary.address
        }
        let result: Result<AgentWalletSignature, AgentErrorCode>? = await firstOf(seconds: approvalSeconds) {
            guard allowed() else { return .failure(.denied) }
            do { return .success(try await wallets.sign(intent, for: item, permitted: allowed)) }
            catch { return .failure(error as? AgentErrorCode ?? .denied) }
        }
        guard let result else {
            walletPrompts.remove(id)
            wallets.withdraw(id)
            throw AgentErrorCode.timeout
        }
        let signed = try result.get()
        guard allowed(), signed.address == summary.address else { throw AgentErrorCode.denied }
        answer.walletSignature = signed
        return answer
    }
}
