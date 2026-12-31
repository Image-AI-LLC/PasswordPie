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

    public static func decode(_ data: Data) throws -> RLP {
        guard data.count <= 131_072 else { throw WalletPayloadError.invalidRLP }
        var i = data.startIndex
        let value = try read(data, cursor: &i, end: data.endIndex, depth: 0)
        guard i == data.endIndex else { throw WalletPayloadError.invalidRLP }
        return value
    }

    private static func read(_ data: Data, cursor i: inout Int, end: Int, depth: Int) throws -> RLP {
        guard depth < 32, i < end else { throw WalletPayloadError.invalidRLP }
        let tag = data[i]
        i += 1
        if tag < 128 { return .bytes(Data([tag])) }
        let list = tag >= 192
        var length = Int(tag) - (list ? 192 : 128)
        if length > 55 {
            let width = length - 55
            guard width <= 3, width <= end - i, data[i] != 0 else { throw WalletPayloadError.invalidRLP }
            length = data[i..<(i + width)].reduce(0) { $0 * 256 + Int($1) }
            guard length > 55 else { throw WalletPayloadError.invalidRLP }
            i += width
        }
        guard length <= end - i else { throw WalletPayloadError.invalidRLP }
        let limit = i + length
        if !list {
            guard length != 1 || data[i] >= 128 else { throw WalletPayloadError.invalidRLP }
            defer { i = limit }
            return .bytes(Data(data[i..<limit]))
        }
        var values = [RLP]()
        while i < limit { values.append(try read(data, cursor: &i, end: limit, depth: depth + 1)) }
        return .list(values)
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
