import Foundation

/// Reject blind payloads even while locked, before requesting that the owner unlock anything.
/// The app still parses the original JSON strictly, including duplicate keys and big integers.
public enum WalletPayloadGuard {
    private struct Envelope: Decodable {
        enum Key: String, CodingKey { case hash, digest, method, raw, eth_sign, personal_sign, messageHash }
        let blind: Bool
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            blind = !fields.allKeys.isEmpty
        }
    }

    public static func isBlind(_ json: String) -> Bool {
        guard json.utf8.count != 32, json.first(where: { !$0.isWhitespace }) == "{" else { return true }
        return (try? JSONDecoder().decode(Envelope.self, from: Data(json.utf8)))?.blind == true
    }
}

public enum WalletReadAction: String, Codable, Sendable {
    case list, address, log
}

public struct AgentWalletSummary: Codable, Equatable, Sendable {
    public let ref: String
    public let idRef: String
    public let title: String
    public let folder: String
    public let address: String
    public let network: String
    public let dailyLimitUsd: String
    public let signedTodayUsd: String?
    public let resetsAtUtc: String
    public let signingPaused: Bool

    public init(
        ref: String,
        idRef: String,
        title: String,
        folder: String,
        address: String,
        network: String,
        dailyLimitUsd: String,
        signedTodayUsd: String?,
        resetsAtUtc: String,
        signingPaused: Bool
    ) {
        self.ref = ref
        self.idRef = idRef
        self.title = title
        self.folder = folder
        self.address = address
        self.network = network
        self.dailyLimitUsd = dailyLimitUsd
        self.signedTodayUsd = signedTodayUsd
        self.resetsAtUtc = resetsAtUtc
        self.signingPaused = signingPaused
    }
}

public struct AgentWalletLogEntry: Codable, Equatable, Sendable {
    public let time: String
    public let chainId: UInt64?
    public let actionSummary: String
    public let digest: String
    public let status: String

    public init(
        time: String,
        chainId: UInt64?,
        actionSummary: String,
        digest: String,
        status: String
    ) {
        self.time = time
        self.chainId = chainId
        self.actionSummary = actionSummary
        self.digest = digest
        self.status = status
    }
}

public struct AgentWalletSignature: Codable, Equatable, Sendable {
    public let address: String
    public let signature: String
    public let signedTransaction: String?
    public let digest: String
    public let actionSummary: String
    public let signedTodayUsd: String?
    public let dailyLimitUsd: String

    public init(
        address: String,
        signature: String,
        signedTransaction: String?,
        digest: String,
        actionSummary: String,
        signedTodayUsd: String?,
        dailyLimitUsd: String
    ) {
        self.address = address
        self.signature = signature
        self.signedTransaction = signedTransaction
        self.digest = digest
        self.actionSummary = actionSummary
        self.signedTodayUsd = signedTodayUsd
        self.dailyLimitUsd = dailyLimitUsd
    }
}
