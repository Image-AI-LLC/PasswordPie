import Foundation

/// Offline allow-list, not a token-name heuristic. Pinned to Circle's USDC contracts and the
/// Uniswap default list (https://tokens.uniswap.org). Base's bridge calls USDC.e USDbC;
/// Arbitrum's USDT was upgraded in place to USDT0.
public struct WalletStablecoin: Sendable {
    public let chainID: UInt64
    public let contract: String
    public let symbol: String
    public let decimals: Int

    private init(_ chainID: UInt64, _ contract: String, _ symbol: String, _ decimals: Int = 6) {
        self.chainID = chainID
        self.contract = contract
        self.symbol = symbol
        self.decimals = decimals
    }

    public static let all: [WalletStablecoin] = [
        .init(1, "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", "USDC"),
        .init(1, "0xdAC17F958D2ee523a2206206994597C13D831ec7", "USDT"),
        .init(1, "0x6B175474E89094C44Da98b954EedeAC495271d0F", "DAI", 18),
        .init(137, "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359", "USDC"),
        .init(137, "0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174", "USDC.e"),
        .init(137, "0xc2132D05D31c914a87C6611C10748AEb04B58e8F", "USDT"),
        .init(137, "0x8f3Cf7ad23Cd3CaDbD9735AFf958023239c6A063", "DAI", 18),
        .init(8453, "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913", "USDC"),
        .init(8453, "0xd9aAEc86B65D86f6A7B5B1b0c42FFA531710b6CA", "USDbC"),
        .init(8453, "0xfde4C96c8593536E31F229EA8f37b2ADa2699bb2", "USDT"),
        .init(8453, "0x50c5725949A6F0c72E6C4a641F24049A917DB0Cb", "DAI", 18),
        .init(42161, "0xaf88d065e77c8cC2239327C5EDb3A432268e5831", "USDC"),
        .init(42161, "0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8", "USDC.e"),
        .init(42161, "0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9", "USDT0"),
        .init(42161, "0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1", "DAI", 18),
        .init(10, "0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85", "USDC"),
        .init(10, "0x7F5c764cBc14f9669B88837ca1490cCa17c31607", "USDC.e"),
        .init(10, "0x94b008aA00579c1307B0EF2c499aD98a8ce58e58", "USDT"),
        .init(10, "0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1", "DAI", 18)
    ]

    public static func lookup(chainID: UInt64, contract: String) -> WalletStablecoin? {
        all.first { $0.chainID == chainID && $0.contract.lowercased() == contract.lowercased() }
    }

    public func displayAmount(_ raw: String) -> String { CryptoWallet.decimal(raw, places: decimals) }

    /// Charge any fraction of a micro-dollar as a full micro; splitting never rounds the budget down.
    func usdMicros(_ raw: String) -> UInt64? {
        let cut = decimals - 6
        let head = raw.dropLast(cut)
        guard let whole = UInt64(head.isEmpty ? "0" : String(head)) else { return nil }
        if !raw.suffix(cut).contains(where: { $0 != "0" }) { return whole }
        return whole == .max ? nil : whole + 1
    }
}

public enum WalletRisk: Equatable, Sendable {
    case overLimit(today: UInt64, amount: UInt64, limit: UInt64)
    case nativeTransfer, unpricedToken, approval, unverifiedApprove, contractCall, typedData
    case gasCap, unboundedL1DataFee, nativeValue
    case nonceConflict, quickSignDisabled, ledgerUnavailable, amountOutOfRange
}

public enum WalletPolicyDecision: Equatable, Sendable {
    case paused
    case touchID
    case walletPassword(reasons: [WalletRisk])
}

public enum WalletAuthorization: Sendable { case touchID, walletPassword }

public enum CryptoWalletPolicy {
    /// Base and Optimism charge L1 data separately from the L2 execution gas budget.
    public static func hasUnboundedL1DataFee(chainID: UInt64?) -> Bool {
        chainID == 8453 || chainID == 10
    }

    public static func gasCapWei(chainID: UInt64) -> UInt64? {
        switch chainID {
        case 1, 8453, 42161, 10: return 5_000_000_000_000_000
        case 137: return 10_000_000_000_000_000_000
        default: return nil
        }
    }

    public static func quote(_ request: DecodedSigningRequest) -> UInt64? {
        guard request.action == .erc20Transfer, let chain = request.chainID, let contract = request.contract,
              let amount = request.amount, let token = WalletStablecoin.lookup(chainID: chain, contract: contract) else { return nil }
        return token.usdMicros(amount)
    }

    static func decide(wallet: CryptoWallet, request: DecodedSigningRequest, today: UInt64?, conflict: Bool) -> WalletPolicyDecision {
        if wallet.paused { return .paused }
        var risks: [WalletRisk] = []
        switch request.action {
        case .nativeTransfer: risks.append(.nativeTransfer)
        case .erc20Approve: risks.append(.approval)
        case .unverifiedApprove: risks.append(.unverifiedApprove)
        case .contractCall: risks.append(.contractCall)
        case .eip712TypedData: risks.append(.typedData)
        case .erc20Transfer:
            if request.nativeValueWei != "0" { risks.append(.nativeValue) }
            if let amount = quote(request) {
                if let today, today > wallet.dailyLimitMicros || amount > wallet.dailyLimitMicros - today {
                    risks.append(.overLimit(today: today, amount: amount, limit: wallet.dailyLimitMicros))
                }
            } else if let chain = request.chainID, let contract = request.contract, WalletStablecoin.lookup(chainID: chain, contract: contract) != nil {
                risks.append(.amountOutOfRange)
            } else {
                risks.append(.unpricedToken)
            }
        }
        if request.action != .eip712TypedData {
            if hasUnboundedL1DataFee(chainID: request.chainID) { risks.append(.unboundedL1DataFee) }
            if let cap = request.chainID.flatMap(gasCapWei), let fee = UInt64(request.maxFeeWei) {
                if fee > cap { risks.append(.gasCap) }
            } else { risks.append(.gasCap) }
        }
        if conflict { risks.append(.nonceConflict) }
        if !wallet.quickSign { risks.append(.quickSignDisabled) }
        if today == nil { risks.append(.ledgerUnavailable) }
        return risks.isEmpty ? .touchID : .walletPassword(reasons: risks)
    }
}
