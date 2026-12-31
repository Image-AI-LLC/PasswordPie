import Foundation

public enum WalletPayloadError: Error, Equatable {
    case invalidJSON, invalidQuantity, invalidRLP, invalidTransaction, invalidTypedData, blindSignForbidden
}

/// Avoid Double conversion and dictionary decoders that silently pick the first or last duplicate.
enum WalletJSON {
    case object([String: WalletJSON]), array([WalletJSON]), string(String), number(String), bool(Bool), null

    var fields: [String: WalletJSON] {
        get throws {
            guard case .object(let fields) = self else { throw WalletPayloadError.invalidJSON }
            return fields
        }
    }

    var elements: [WalletJSON] {
        get throws {
            guard case .array(let elements) = self else { throw WalletPayloadError.invalidJSON }
            return elements
        }
    }

    var text: String {
        get throws {
            guard case .string(let text) = self else { throw WalletPayloadError.invalidJSON }
            return text
        }
    }

    var integer: String {
        get throws {
            if case .number(let digits) = self { return digits }
            return try text
        }
    }

    var quantity: Data { get throws { try EVMNumber.parse(integer) } }

    var address: String {
        get throws {
            let raw = try text
            guard raw.hasPrefix("0x"), raw.utf8.count == 42 else { throw WalletPayloadError.invalidQuantity }
            let checked = try EthereumAddress.checksummed(raw)
            let digits = raw.dropFirst(2)
            guard raw == checked || digits == digits.lowercased() || digits == digits.uppercased() else {
                throw WalletPayloadError.invalidQuantity
            }
            return checked
        }
    }

    var bytes: Data {
        get throws {
            let raw = try text
            guard raw.hasPrefix("0x"), let data = Data(ethereumHex: raw) else { throw WalletPayloadError.invalidQuantity }
            return data
        }
    }

    static func parse(_ data: Data) throws -> [String: WalletJSON] {
        guard data.count <= 65_536 else { throw WalletPayloadError.invalidJSON }
        guard data.count != 32 else { throw WalletPayloadError.blindSignForbidden }
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if (raw.count == 64 || raw.count == 66), Data(ethereumHex: raw)?.count == 32 {
            throw WalletPayloadError.blindSignForbidden
        }
        var parser = Parser(bytes: Array(data))
        let value = try parser.value(depth: 0)
        parser.space()
        guard parser.i == data.count else { throw WalletPayloadError.invalidJSON }
        if case .string = value { throw WalletPayloadError.blindSignForbidden }
        let fields = try value.fields
        let forbidden = ["hash", "digest", "raw", "eth_sign", "personal_sign", "messageHash", "method"]
        if !Set(fields.keys).isDisjoint(with: forbidden) { throw WalletPayloadError.blindSignForbidden }
        return fields
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0
        var remaining = 4096

        mutating func take(_ byte: UInt8) -> Bool {
            guard i < bytes.count, bytes[i] == byte else { return false }
            i += 1
            return true
        }

        mutating func space() {
            while take(32) || take(10) || take(13) || take(9) {}
        }

        // Delegate the quoted token, including Unicode escape validation, to Foundation.
        mutating func quoted() throws -> String {
            let start = i
            guard take(34) else { throw WalletPayloadError.invalidJSON }
            while i < bytes.count {
                if take(34) {
                    guard let text = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) else {
                        throw WalletPayloadError.invalidJSON
                    }
                    return text
                }
                if bytes[i] == 92 { i += 1 }
                i += 1
            }
            throw WalletPayloadError.invalidJSON
        }

        mutating func value(depth: Int) throws -> WalletJSON {
            space()
            guard depth < 24, remaining > 0, i < bytes.count else { throw WalletPayloadError.invalidJSON }
            remaining -= 1
            if take(123) { // {
                var fields = [String: WalletJSON]()
                space()
                if take(125) { return .object(fields) }
                repeat {
                    space()
                    let key = try quoted()
                    space()
                    guard key.utf8.allSatisfy({ $0 < 128 }), fields[key] == nil, take(58) else {
                        throw WalletPayloadError.invalidJSON
                    }
                    fields[key] = try value(depth: depth + 1)
                    space()
                } while take(44)
                guard take(125) else { throw WalletPayloadError.invalidJSON }
                return .object(fields)
            }
            if take(91) { // [
                var values = [WalletJSON]()
                space()
                if take(93) { return .array(values) }
                repeat {
                    values.append(try value(depth: depth + 1))
                    space()
                } while take(44)
                guard take(93) else { throw WalletPayloadError.invalidJSON }
                return .array(values)
            }
            if bytes[i] == 34 { return .string(try quoted()) }
            let start = i
            while i < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[i]) { i += 1 }
            let literal = String(decoding: bytes[start..<i], as: UTF8.self)
            switch literal {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default:
                let digits = literal.hasPrefix("-") ? literal.dropFirst() : literal[...]
                guard !digits.isEmpty, digits.count <= 78, digits.count == 1 || digits.first != "0",
                      digits.utf8.allSatisfy({ (48...57).contains($0) }) else { throw WalletPayloadError.invalidJSON }
                return .number(literal)
            }
        }
    }
}

/// EVM quantities as minimal, big-endian bytes. Used only on public inputs.
enum EVMNumber {
    static func parse(_ digits: String) throws -> Data {
        guard !digits.isEmpty, digits.utf8.count <= 78 else { throw WalletPayloadError.invalidQuantity }
        if digits.hasPrefix("0x") {
            let hex = String(digits.dropFirst(2))
            guard (1...64).contains(hex.utf8.count), !hex.hasPrefix("0x"),
                  let data = Data(ethereumHex: hex.utf8.count.isMultiple(of: 2) ? hex : "0" + hex) else {
                throw WalletPayloadError.invalidQuantity
            }
            return Data(data.drop(while: { $0 == 0 }))
        }
        guard digits.count == 1 || digits.first != "0", digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw WalletPayloadError.invalidQuantity
        }
        let bytes = convert(digits.utf8.map { $0 - 48 }, from: 10, to: 256)
        guard bytes.count <= 32 else { throw WalletPayloadError.invalidQuantity }
        return Data(bytes)
    }

    static func decimal(_ data: Data) -> String {
        let digits = convert(data, from: 256, to: 10)
        return digits.isEmpty ? "0" : String(decoding: digits.map { $0 + 48 }, as: UTF8.self)
    }

    private static func convert(_ data: some Sequence<UInt8>, from: Int, to: Int) -> [UInt8] {
        var result = [UInt8]()
        for byte in data {
            var carry = Int(byte)
            for index in result.indices {
                carry += Int(result[index]) * from
                result[index] = UInt8(carry % to)
                carry /= to
            }
            while carry != 0 {
                result.append(UInt8(carry % to))
                carry /= to
            }
        }
        return result.reversed()
    }

    static func small(_ bytes: Data) throws -> UInt64 {
        guard bytes.count <= 8 else { throw WalletPayloadError.invalidQuantity }
        return bytes.reduce(0) { $0 * 256 + UInt64($1) }
    }

    static func product(_ left: Data, _ right: Data) throws -> Data {
        var digits = [Int](repeating: 0, count: left.count + right.count)
        for (i, l) in left.reversed().enumerated() {
            for (j, r) in right.reversed().enumerated() { digits[i + j] += Int(l) * Int(r) }
        }
        for i in digits.indices.dropLast() {
            digits[i + 1] += digits[i] / 256
            digits[i] &= 255
        }
        let bytes = Data(digits.reversed().drop(while: { $0 == 0 }).map { UInt8($0) })
        guard bytes.count <= 32 else { throw WalletPayloadError.invalidQuantity }
        return bytes
    }

    static func word(_ data: Data) -> Data { Data(repeating: 0, count: 32 - data.count) + data }
}
