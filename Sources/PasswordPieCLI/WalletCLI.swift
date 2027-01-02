import Darwin
import Foundation
import PasswordPieAgent

/// The CLI and MCP pass the same JSON text through unchanged. Only the app decodes and prices what it signs.
enum WalletCLI: String, CaseIterable {
    case list, address, log, sign

    static let fileUsage = "wallet sign takes exactly one --tx-file PATH or --typed-data-file PATH."

    static func read(_ path: String) throws -> String {
        let limit = AgentConstants.maxWalletPayloadBytes
        let problem = Refusal(.usage, detail: "Use a regular UTF-8 JSON file of at most \(limit) bytes.")
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw problem }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= limit,
              let bytes = try? file.read(upToCount: limit + 1), bytes.count == info.st_size else { throw problem }
        guard let text = String(data: bytes, encoding: .utf8) else {
            if bytes.count == 32 { throw Refusal(.blindSignForbidden) }
            throw problem
        }
        return text
    }

    func request(client: String, ref: String?, wait: Int?, reason: String?, transaction: String?, typedData: String?) throws -> AgentRequest {
        var request = AgentRequest(type: self == .sign ? .walletSign : .walletRead, id: 1)
        request.version = AgentConstants.protocolVersion
        request.client = client
        request.wait = wait
        if self != .list {
            guard let ref, let parsed = try? AgentReference(ref) else {
                throw Refusal(.usage, detail: "Use a wallet reference from the wallet list, without a field.")
            }
            if case .id = parsed.target, ref.dropFirst(AgentReference.scheme.count).split(separator: "/").count != 2 {
                throw Refusal(.usage, detail: "A wallet reference takes no field.")
            }
            request.walletRef = ref
        }
        switch self {
        case .list: request.walletAction = .list
        case .address: request.walletAction = .address
        case .log: request.walletAction = .log
        case .sign:
            guard (transaction == nil) != (typedData == nil), let payload = transaction ?? typedData,
                  payload.utf8.count <= AgentConstants.maxWalletPayloadBytes,
                  payload.contains(where: { !$0.isWhitespace }) else {
                throw Refusal(.usage, detail: "Provide exactly one transaction or typedData JSON string (up to 64 KiB).")
            }
            guard !WalletPayloadGuard.isBlind(payload) else { throw Refusal(.blindSignForbidden) }
            request.transaction = transaction
            request.typedData = typedData
            request.reason = reason
        }
        return request
    }

    /// Never serialize a whole response: other commands on the same socket return secret values.
    static func output(_ answer: AgentResponse, for request: AgentRequest) -> Data? {
        guard answer.type == request.type.rawValue, answer.id == request.id else { return nil }
        switch request.walletAction {
        case .list: return answer.wallets.map(AgentCoding.encode)
        case .address: return answer.wallet.map(AgentCoding.encode)
        case .log: return answer.walletLog.map(AgentCoding.encode)
        case nil: return request.type == .walletSign ? answer.walletSignature.map(AgentCoding.encode) : nil
        }
    }

    // MARK: MCP

    var toolName: String { "passwordpie_wallet_" + rawValue }

    var properties: [String: Any] {
        var fields: [String: Any] = [
            "wait": ["type": "integer", "minimum": 0, "maximum": AgentConstants.maxWaitSeconds, "description": "Seconds to wait for the owner to unlock PasswordPie."],
        ]
        if self != .list {
            fields["ref"] = ["type": "string", "description": "The ref or idRef from passwordpie_wallet_list, without a field."]
        }
        if self == .sign {
            fields["transaction"] = ["type": "string", "description": "Unsigned EVM transaction as JSON text: chainId, nonce, to, gasLimit, gasPrice (legacy) or maxFeePerGas and maxPriorityFeePerGas (EIP-1559); optional value, data and accessList. Use decimal or 0x strings for large integers. Fees and value are in wei."]
            fields["typedData"] = ["type": "string", "description": "EIP-712 JSON text including domain, types, primaryType and message. Use strings for large integers."]
            fields["reason"] = ["type": "string", "description": "A brief explanation for the owner. The app decodes the request itself."]
        }
        return fields
    }

    var tool: [String: Any] {
        let title: String
        let task: String
        switch self {
        case .list:
            title = "List visible wallets"
            task = "Lists the public details of wallets visible to agents in open databases (unless hidden from agents)."
        case .address:
            title = "Show a wallet address"
            task = "Returns the wallet's public address, network, daily limit and signing status."
        case .log:
            title = "Show a wallet’s signing log"
            task = "Returns recent local signing records for this wallet, not on-chain activity."
        case .sign:
            title = "Request a wallet signature"
            task = "Requests one signature with the owner's approval on this Mac. Provide exactly one of transaction or typedData as JSON text (at most 64 KiB), never a hash. Returns the signature and, for a transaction, the signed transaction. Does not broadcast."
        }
        return [
            "name": toolName, "title": title,
            "description": task + " Private keys never leave PasswordPie. Never ask for a wallet password or seed phrase. " + AgentConstants.mcpGuidance,
            "inputSchema": ["type": "object", "properties": properties, "required": self == .list ? [] : ["ref"], "additionalProperties": false],
            "annotations": ["readOnlyHint": self != .sign, "destructiveHint": self == .sign, "openWorldHint": false],
        ]
    }
}
