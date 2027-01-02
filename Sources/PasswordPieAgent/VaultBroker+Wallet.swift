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
    /// Current identity and pause state only; checking a live prompt must not query spending.
    func signingState(for item: AgentItem) -> (address: String, paused: Bool)?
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
        var answer: AgentResponse
        do {
            answer = try await handleWallet(request, caller: caller)
        } catch {
            let code = error as? AgentErrorCode ?? .appUnavailable
            answer = .error(code, id: request.id)
            if code == .notAvailable {
                let list = request.client == "mcp" ? "passwordpie_wallet_list" : "`passwordpie wallet list`"
                answer.detail = "No visible wallet matches that reference. Check the reference with \(list). "
                    + "If the wallet exists, ask the owner to make sure its database is enabled for agents and the wallet is not hidden from agents in PasswordPie."
            } else if code == .accessOff, isEnabled(), !isWalletPaymentsEnabled() {
                answer.detail = "Crypto payment requests are off. Ask the owner to turn on Allow agents to request crypto payments in PasswordPie > Preferences > Agents."
            } else if code == .appUnavailable {
                answer.detail = "Wallet access was interrupted. Check the wallet’s local signing ledger in PasswordPie and try again."
            }
        }
        logWallet(request, caller: caller, answer: answer)
        return answer
    }

    /// Do not copy the request into Activity: even the reason or an invalid argv may contain a payload.
    func logWallet(_ request: AgentRequest, caller: AgentCaller, answer: AgentResponse) {
        let outcome: AgentOutcome
        switch answer.errorCode {
        case .denied: outcome = .denied
        case .usage: outcome = .usage
        case .tooManyRequests: outcome = .tooManyRequests
        case .accessOff: outcome = .accessOff
        case .signingPaused: outcome = .signingPaused
        case .blindSignForbidden: outcome = .blindSignForbidden
        case .appUnavailable: outcome = .appUnavailable
        case .some(let code): outcome = Self.outcome(code)
        case nil:
            if request.type == .walletSign { outcome = .allowedOnce }
            else { outcome = request.walletAction == .list ? .listed : .shown }
        }
        let refs: [String]
        if let list = answer.wallets { refs = list.map(\.ref) }
        else if let ref = request.walletRef, (try? AgentReference(ref)) != nil { refs = [ref] }
        else { refs = [] }
        activity.append(AgentActivityRecord(
            time: clock(), kind: request.type.rawValue, outcome: outcome, caller: caller,
            command: nil, items: refs, delivery: request.walletAction.map { [$0.rawValue] } ?? [],
            reason: nil, via: request.client == "mcp" ? "MCP" : nil
        ))
    }

    private func openWallets(_ wallets: WalletSigningBroker) -> [AgentItem] {
        let open = Set(vault.agentOpenDatabases)
        return wallets.sharedWallets().filter { open.contains($0.database) }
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
        guard isEnabled(), isWalletPaymentsEnabled() else { throw AgentErrorCode.accessOff }
        var answer = AgentResponse(type: request.type.rawValue, id: request.id)
        if request.walletAction == .list {
            await waitForDatabases(request, caller: caller, count: 0) { [unowned self] in
                self.isEnabled() && self.isWalletPaymentsEnabled() && self.vault.agentVaultLocked
            }
            guard isEnabled(), isWalletPaymentsEnabled() else { throw AgentErrorCode.accessOff }
            guard !vault.agentVaultLocked else { throw AgentErrorCode.locked }
            guard !Task.isCancelled else { throw AgentErrorCode.appUnavailable }
            let all = openWallets(wallets)
            let byID = Dictionary(grouping: all, by: \.id)
            answer.wallets = all.filter { byID[$0.id]?.count == 1 }.compactMap(wallets.summary)
            return answer
        }
        guard let ref = request.walletRef, let reference = try? AgentReference(ref) else { throw AgentErrorCode.usage }
        // Unlike an ordinary pp:// reference, a wallet has no field suffix.
        let matches: (AgentItem) -> Bool
        switch reference.target {
        case .id(let id, _) where ref.split(separator: "/").count == 3:
            matches = { $0.id == id }
        case .path(let readings):
            guard let path = readings.first else { throw AgentErrorCode.usage }
            matches = { $0.folder == path.folder && $0.title == path.title }
        default:
            throw AgentErrorCode.usage
        }
        if signing && limiter.blocksPrompt(for: caller, now: clock()) { throw AgentErrorCode.tooManyRequests }
        // A different database may already be open. Only the requested wallet ends this wait.
        await waitForDatabases(request, caller: caller, count: 1) { [unowned self] in
            self.isEnabled() && self.isWalletPaymentsEnabled() && !self.openWallets(wallets).contains(where: matches)
        }
        guard isEnabled(), isWalletPaymentsEnabled() else { throw AgentErrorCode.accessOff }
        guard !Task.isCancelled else { throw AgentErrorCode.appUnavailable }
        let all = openWallets(wallets)
        let candidates = all.filter(matches)
        guard let item = candidates.first else { throw closedMayServe ? AgentErrorCode.locked : AgentErrorCode.notAvailable }
        // Even two entries in the same database must not resolve to one wallet by UUID.
        let byID = Dictionary(grouping: all, by: \.id)
        if candidates.contains(where: { byID[$0.id]?.count != 1 }) { throw AgentErrorCode.duplicate }
        if candidates.count > 1 {
            return .error(.ambiguous, id: request.id, refs: candidates.map { AgentReference.id($0.id) })
        }
        if !signing {
            if request.walletAction == .address {
                guard let summary = wallets.summary(for: item) else { throw AgentErrorCode.notAvailable }
                answer.wallet = summary
            } else {
                answer.walletLog = try wallets.log(for: item)
            }
            return answer
        }
        guard let state = wallets.signingState(for: item) else { throw AgentErrorCode.notAvailable }
        guard !state.paused else { throw AgentErrorCode.signingPaused }
        guard !limiter.blocksPrompt(for: caller, now: clock()) else { throw AgentErrorCode.tooManyRequests }
        await acquire(caller.sessionKey)
        defer { release(caller.sessionKey) }
        guard !Task.isCancelled else { throw AgentErrorCode.appUnavailable }
        guard !limiter.blocksPrompt(for: caller, now: clock()) else { throw AgentErrorCode.tooManyRequests }
        let id = UUID()
        let intent = WalletIntent(id: id, transaction: request.transaction.map { Data($0.utf8) },
                                  typedData: request.typedData.map { Data($0.utf8) }, caller: caller,
                                  reason: request.reason, via: Self.viaText(request))
        walletPrompts.insert(id)
        defer { walletPrompts.remove(id) }
        let unavailable: @MainActor () -> AgentErrorCode? = { [weak self] in
            guard let self else { return .appUnavailable }
            guard self.isEnabled(), self.isWalletPaymentsEnabled() else { return .accessOff }
            guard !self.vault.agentVaultLocked, self.vault.agentDatabaseIsOpen(item.database) else { return .locked }
            guard self.vault.agentOpenDatabases.contains(item.database) else { return .notAvailable }
            let current = self.openWallets(wallets).filter { $0.id == item.id }
            if current.count > 1 { return .duplicate }
            guard current.first == item, let latest = wallets.signingState(for: item) else { return .notAvailable }
            if latest.paused { return .signingPaused }
            guard self.walletPrompts.contains(id), latest.address == state.address else { return .appUnavailable }
            return nil
        }
        let result: Result<AgentWalletSignature, AgentErrorCode>? = await firstOf(seconds: approvalSeconds) {
            if let code = unavailable() { return .failure(code) }
            do { return .success(try await wallets.sign(intent, for: item, permitted: { unavailable() == nil })) }
            catch { return .failure(error as? AgentErrorCode ?? .appUnavailable) }
        }
        guard let result else {
            walletPrompts.remove(id)
            wallets.withdraw(id)
            throw Task.isCancelled ? AgentErrorCode.appUnavailable : AgentErrorCode.timeout
        }
        // The service may know why a prompt was withdrawn even after it has left walletPrompts.
        if case .failure(let code) = result, code == .locked || code == .signingPaused { throw code }
        if let code = unavailable() { throw code }
        guard !Task.isCancelled else { throw AgentErrorCode.appUnavailable }
        if case .failure(.denied) = result { limiter.recordDenial(by: caller, now: clock()) }
        let signed = try result.get()
        guard signed.address == state.address else { throw AgentErrorCode.appUnavailable }
        answer.walletSignature = signed
        return answer
    }
}
