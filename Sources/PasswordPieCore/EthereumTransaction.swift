import Foundation

public enum WalletChain {
    public static func name(_ chainID: UInt64) -> String {
        switch chainID {
        case 1: return "Ethereum"
        case 137: return "Polygon"
        case 8453: return "Base"
        case 42161: return "Arbitrum"
        case 10: return "Optimism"
        default: return "Chain \(chainID)"
        }
    }
}

public enum WalletAction: String, Codable, Sendable {
    case nativeTransfer, erc20Transfer, erc20Approve, contractCall, eip712TypedData
}

/// Both input paths go through the same canonical field checks. No unprotected pre-EIP-155 signatures.
public struct EthereumTransaction: Sendable, Equatable {
    public struct Access: Sendable, Equatable {
        public let address: String
        public let storageKeys: [String]
    }

    public let chainID: UInt64
    public let nonce: UInt64
    public let gasLimit: UInt64
    public let feePerGas: String
    public let maxPriorityFeePerGas: String?
    public let maxFeeWei: String
    public let to: String?
    public let valueWei: String
    public let calldata: Data
    public let accessList: [Access]
    public let signature: Data?
    private let body: [RLP]

    public var isDynamic: Bool { maxPriorityFeePerGas != nil }
    public var unsigned: Data { encode(nil) }
    public var encoded: Data { encode(signature) }

    public init(json: Data) throws {
        let input = try WalletJSON.parse(json)
        let dynamic = input["maxFeePerGas"] != nil
        let common: Set<String> = ["chainId", "nonce", "gas", "gasLimit", "to", "value", "data", "type"]
        let allowed = common.union(dynamic ? ["maxFeePerGas", "maxPriorityFeePerGas", "accessList"] : ["gasPrice"])
        guard Set(input.keys).isSubset(of: allowed), let chain = input["chainId"], let nonce = input["nonce"],
              let gas = input["gasLimit"] ?? input["gas"], input["gasLimit"] == nil || input["gas"] == nil,
              let to = input["to"] else { throw WalletPayloadError.invalidTransaction }
        if let type = input["type"] {
            let values = dynamic ? ["0x02", "0x2", "2", "eip1559"] : ["0x00", "0x0", "0", "legacy"]
            guard try values.contains(type.integer) else { throw WalletPayloadError.invalidTransaction }
        }
        var fields: [RLP]
        if dynamic, let tip = input["maxPriorityFeePerGas"], let fee = input["maxFeePerGas"] {
            fields = try [.bytes(chain.quantity), .bytes(nonce.quantity), .bytes(tip.quantity), .bytes(fee.quantity)]
        } else if !dynamic, let price = input["gasPrice"] {
            fields = try [.bytes(nonce.quantity), .bytes(price.quantity)]
        } else {
            throw WalletPayloadError.invalidTransaction
        }
        let destination: Data
        if case .null = to {
            destination = Data()
        } else {
            _ = try to.address
            destination = try to.bytes
        }
        fields += try [.bytes(gas.quantity), .bytes(destination), .bytes(input["value"]?.quantity ?? Data()),
                       .bytes(input["data"]?.bytes ?? Data())]
        if dynamic {
            let entries = try input["accessList"]?.elements ?? []
            fields.append(.list(try entries.map { entry in
                let row = try entry.fields
                guard row.count == 2, let addr = row["address"], let keys = row["storageKeys"] else {
                    throw WalletPayloadError.invalidTransaction
                }
                _ = try addr.address
                return try .list([.bytes(addr.bytes), .list(keys.elements.map { .bytes(try $0.bytes) })])
            }))
        } else {
            fields += try [.bytes(chain.quantity), .bytes(Data()), .bytes(Data())]
        }
        try self.init(fields, dynamic: dynamic)
    }

    public init(encoded data: Data) throws {
        let dynamic = data.first == 2
        try self.init(RLP.decode(dynamic ? data.dropFirst() : data).items, dynamic: dynamic)
    }

    private init(_ fields: [RLP], dynamic: Bool) throws {
        guard fields.count == 9 || (dynamic && fields.count == 12) else { throw WalletPayloadError.invalidTransaction }
        let offset = dynamic ? 2 : 0
        nonce = try EVMNumber.small(fields[dynamic ? 1 : 0].quantity)
        let fee = try fields[offset + 1].quantity
        let gas = try fields[offset + 2].quantity
        gasLimit = try EVMNumber.small(gas)
        guard gasLimit > 0, nonce < UInt64.max else { throw WalletPayloadError.invalidTransaction }
        feePerGas = EVMNumber.decimal(fee)
        maxFeeWei = try EVMNumber.decimal(EVMNumber.product(fee, gas))
        let destination = try fields[offset + 3].data
        guard destination.isEmpty || destination.count == 20 else { throw WalletPayloadError.invalidTransaction }
        to = destination.isEmpty ? nil : try EthereumAddress.checksummed("0x" + destination.ethereumHex)
        valueWei = try EVMNumber.decimal(fields[offset + 4].quantity)
        calldata = try fields[offset + 5].data

        if dynamic {
            let tip = try fields[2].quantity
            guard !EVMNumber.word(fee).lexicographicallyPrecedes(EVMNumber.word(tip)) else {
                throw WalletPayloadError.invalidTransaction
            }
            maxPriorityFeePerGas = EVMNumber.decimal(tip)
            chainID = try EVMNumber.small(fields[0].quantity)
            body = Array(fields.prefix(9))
            accessList = try fields[8].items.map { item in
                let row = try item.items
                guard row.count == 2, try row[0].data.count == 20 else { throw WalletPayloadError.invalidTransaction }
                let address = try EthereumAddress.checksummed("0x" + row[0].data.ethereumHex)
                let keys = try row[1].items.map { key -> String in
                    guard try key.data.count == 32 else { throw WalletPayloadError.invalidTransaction }
                    return try "0x" + key.data.ethereumHex
                }
                return Access(address: address, storageKeys: keys)
            }
            if fields.count == 12 {
                signature = try Self.signature(EVMNumber.small(fields[9].quantity), fields[10], fields[11])
            } else {
                signature = nil
            }
        } else {
            maxPriorityFeePerGas = nil
            body = Array(fields.prefix(6))
            accessList = []
            let v = try EVMNumber.small(fields[6].quantity)
            if try fields[7].quantity.isEmpty && fields[8].quantity.isEmpty {
                chainID = v
                signature = nil
            } else {
                guard v >= 37 else { throw WalletPayloadError.invalidTransaction }
                chainID = (v - 35) / 2
                signature = try Self.signature((v - 35) % 2, fields[7], fields[8])
            }
            guard chainID <= (UInt64.max - 36) / 2 else { throw WalletPayloadError.invalidTransaction }
        }
        guard chainID != 0 else { throw WalletPayloadError.invalidTransaction }
    }

    private static func signature(_ parity: UInt64, _ r: RLP, _ s: RLP) throws -> Data {
        guard parity <= 1 else { throw WalletPayloadError.invalidTransaction }
        let signature = try EVMNumber.word(r.quantity) + EVMNumber.word(s.quantity) + [UInt8(parity)]
        try check(signature)
        return signature
    }

    private static func check(_ signature: Data) throws {
        let r = signature.prefix(32), s = signature.dropFirst(32).prefix(32)
        guard signature.count == 65, let parity = signature.last, parity <= 1,
              r.contains(where: { $0 != 0 }), s.contains(where: { $0 != 0 }),
              r.ethereumHex < "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141",
              s.ethereumHex <= "7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0" else {
            throw WalletPayloadError.invalidTransaction
        }
    }

    private func encode(_ signature: Data?) -> Data {
        var fields = body
        if let signature, let parity = signature.last {
            let v = isDynamic ? UInt64(parity) : chainID * 2 + 35 + UInt64(parity)
            fields.append(.bytes(RLP.magnitude(v)))
            for component in [signature.prefix(32), signature.dropFirst(32).prefix(32)] {
                fields.append(.bytes(Data(component.drop(while: { $0 == 0 }))))
            }
        } else if !isDynamic {
            fields += [.bytes(RLP.magnitude(chainID)), .bytes(Data()), .bytes(Data())]
        }
        return (isDynamic ? Data([2]) : Data()) + RLP.list(fields).encoded
    }

    public func signed(signature: Data) throws -> Data {
        try Self.check(signature)
        return encode(signature)
    }
}

/// The review, policy and signature all refer to one immutable interpretation, not caller labels.
public struct DecodedSigningRequest: Sendable, Equatable {
    public let transaction: EthereumTransaction?
    public let typedData: EIP712TypedData?
    public let digest: Data
    public let action: WalletAction
    public let recipient: String?
    /// Transfer or approval amount in base units, never rounded or converted through floating point.
    public let amount: String?

    public var chainID: UInt64? { transaction?.chainID ?? typedData?.chainID }
    public var chainName: String? { chainID.map(WalletChain.name) }
    public var nonce: String? { transaction.map { String($0.nonce) } }
    public var nativeValueWei: String { transaction?.valueWei ?? "0" }
    public var maxFeeWei: String { transaction?.maxFeeWei ?? "0" }
    public var contract: String? { action == .nativeTransfer ? nil : transaction?.to ?? typedData?.verifyingContract }
    public var dataLength: Int { transaction?.calldata.count ?? 0 }
    public var selector: String? {
        guard let data = transaction?.calldata, !data.isEmpty else { return nil }
        return "0x" + data.prefix(4).ethereumHex
    }

    public var token: WalletStablecoin? {
        guard let chainID, let contract, amount != nil else { return nil }
        return WalletStablecoin.lookup(chainID: chainID, contract: contract)
    }

    public var summary: String {
        switch action {
        case .nativeTransfer: return "Transfer \(nativeValueWei) wei"
        case .contractCall: return "Contract call (\(dataLength) bytes)"
        case .eip712TypedData: return "EIP-712 typed data"
        case .erc20Transfer, .erc20Approve:
            let verb = action == .erc20Transfer ? "Transfer" : "Approve"
            guard let amount, let token else { return "\(verb) ERC-20" }
            return "\(verb) \(token.displayAmount(amount)) \(token.symbol)"
        }
    }

    public init(transaction json: Data) throws {
        let tx = try EthereumTransaction(json: json)
        transaction = tx
        typedData = nil
        digest = Keccak256.hash(tx.unsigned)
        let data = tx.calldata
        let method = data.prefix(4).ethereumHex
        if data.isEmpty && tx.to != nil {
            action = .nativeTransfer
            recipient = tx.to
            amount = nil
        } else if tx.to != nil, data.count == 68, method == "a9059cbb" || method == "095ea7b3",
                  data.dropFirst(4).prefix(12).allSatisfy({ $0 == 0 }) {
            action = method == "a9059cbb" ? .erc20Transfer : .erc20Approve
            recipient = try EthereumAddress.checksummed("0x" + data.dropFirst(16).prefix(20).ethereumHex)
            amount = EVMNumber.decimal(data.suffix(32))
        } else {
            action = .contractCall
            recipient = nil
            amount = nil
        }
    }

    public init(typedData json: Data) throws {
        let data = try EIP712TypedData(json: json)
        transaction = nil
        typedData = data
        digest = data.digest
        action = .eip712TypedData
        recipient = nil
        amount = nil
    }

    public func signedTransaction(signature: Data) throws -> Data? {
        try transaction?.signed(signature: signature)
    }
}
