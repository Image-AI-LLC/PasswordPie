import Foundation

/// Canonical wire format. Only the enclosing transaction knows which byte strings are integers.
public enum RLP: Equatable, Sendable {
    case bytes(Data), list([RLP])

    public var encoded: Data {
        switch self {
        case .bytes(let data):
            if data.count == 1, let byte = data.first, byte < 128 { return data }
            return Self.prefix(128, data.count) + data
        case .list(let items):
            let body = items.reduce(into: Data()) { $0.append($1.encoded) }
            return Self.prefix(192, body.count) + body
        }
    }

    private static func prefix(_ base: UInt8, _ count: Int) -> Data {
        if count <= 55 { return Data([base + UInt8(count)]) }
        let bytes = magnitude(UInt64(count))
        return Data([base + 55 + UInt8(bytes.count)]) + bytes
    }

    static func magnitude(_ number: UInt64) -> Data {
        withUnsafeBytes(of: number.bigEndian) { Data($0.drop(while: { $0 == 0 })) }
    }

    var data: Data {
        get throws {
            guard case .bytes(let data) = self else { throw WalletPayloadError.invalidTransaction }
            return data
        }
    }

    var quantity: Data {
        get throws {
            let bytes = try data
            guard bytes.first != 0, bytes.count <= 32 else { throw WalletPayloadError.invalidTransaction }
            return bytes
        }
    }

    var items: [RLP] {
        get throws {
            guard case .list(let values) = self else { throw WalletPayloadError.invalidTransaction }
            return values
        }
    }
}
