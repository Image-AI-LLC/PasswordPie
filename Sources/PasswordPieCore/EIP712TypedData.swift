import Foundation

/// EIP-712. The same walk produces the 32-byte words and the untruncated review text.
/// Domain and message include type information; even empty arrays cannot hide their type.
public struct EIP712TypedData: Equatable, Sendable {
    public let primaryType: String
    public let domain: String
    public let message: String
    public let encodedType: String
    public let domainSeparator: Data
    public let messageHash: Data
    public let chainID: UInt64?
    public let verifyingContract: String?
    public var digest: Data { Keccak256.hash(Data([0x19, 0x01]) + domainSeparator + messageHash) }

    public init(json: Data) throws {
        let fields = try WalletJSON.parse(json)
        guard fields.count == 4, let name = try fields["primaryType"]?.text, name != "EIP712Domain",
              let domain = fields["domain"], let message = fields["message"], let types = try fields["types"]?.fields else {
            throw WalletPayloadError.invalidTypedData
        }
        let values = try domain.fields
        let schema = try Schema(types, domain: values)
        guard schema.types[name] != nil, Self.identifier(name) else { throw WalletPayloadError.invalidTypedData }
        primaryType = name
        chainID = try values["chainId"].map { try EVMNumber.small($0.quantity) }
        verifyingContract = try values["verifyingContract"]?.address
        encodedType = schema.encodeType(name)
        (domainSeparator, self.domain) = try schema.encode(domain, as: .structure("EIP712Domain"))
        (messageHash, self.message) = try schema.encode(message, as: .structure(name))
    }

    private static func identifier(_ name: String) -> Bool {
        guard (1...64).contains(name.utf8.count), let first = name.utf8.first, !(48...57).contains(first) else { return false }
        return name.utf8.allSatisfy { $0 == 95 || $0 == 36 || (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }
    }

    private indirect enum Kind {
        case address, bool, string, bytes(Int?), integer(signed: Bool, width: Int)
        case structure(String), array(Kind, Int?)

        init(_ name: String, depth: Int = 0) throws {
            guard depth <= 12, name.utf8.count <= 128 else { throw WalletPayloadError.invalidTypedData }
            if name.last == "]", let start = name.lastIndex(of: "[") {
                let digits = name[name.index(after: start)..<name.index(before: name.endIndex)]
                let count = Int(digits)
                if !digits.isEmpty {
                    guard let count, count > 0, String(count) == digits else { throw WalletPayloadError.invalidTypedData }
                }
                self = .array(try Kind(String(name[..<start]), depth: depth + 1), count)
                return
            }
            guard identifier(name) else { throw WalletPayloadError.invalidTypedData }
            switch name {
            case "string": self = .string
            case "bool": self = .bool
            case "address": self = .address
            case "bytes": self = .bytes(nil)
            default:
                for prefix in ["bytes", "uint", "int"] where name.hasPrefix(prefix) {
                    let digits = name.dropFirst(prefix.count)
                    if !digits.allSatisfy(\.isNumber) { continue }
                    guard let value = Int(digits), value > 0, String(value) == digits else { throw WalletPayloadError.invalidTypedData }
                    if prefix == "bytes" {
                        guard value <= 32 else { throw WalletPayloadError.invalidTypedData }
                        self = .bytes(value)
                    } else {
                        guard value <= 256, value.isMultiple(of: 8) else { throw WalletPayloadError.invalidTypedData }
                        self = .integer(signed: prefix == "int", width: value / 8)
                    }
                    return
                }
                self = .structure(name)
            }
        }

        var dependency: String? {
            switch self {
            case .structure(let name): return name
            case .array(let child, _): return child.dependency
            default: return nil
            }
        }
    }

    private struct Field {
        let name: String
        let type: String
        let kind: Kind

        init(_ name: String, _ type: String) throws {
            guard identifier(name) else { throw WalletPayloadError.invalidTypedData }
            self.name = name
            self.type = type
            kind = try Kind(type)
        }
    }

    private struct Schema {
        let types: [String: [Field]]
        private var hashes: [String: Data] = [:]

        init(_ input: [String: WalletJSON], domain: [String: WalletJSON]) throws {
            guard input.count <= 64 else { throw WalletPayloadError.invalidTypedData }
            var types = [String: [Field]]()
            for (name, list) in input {
                guard case .structure = try Kind(name) else { throw WalletPayloadError.invalidTypedData }
                var seen = Set<String>()
                types[name] = try list.elements.map {
                    let object = try $0.fields
                    guard object.count == 2, let key = try object["name"]?.text, let type = try object["type"]?.text,
                          seen.insert(key).inserted else { throw WalletPayloadError.invalidTypedData }
                    return try Field(key, type)
                }
            }
            let standard = [("name", "string"), ("version", "string"), ("chainId", "uint256"),
                            ("verifyingContract", "address"), ("salt", "bytes32")]
            if let declared = types["EIP712Domain"] {
                guard declared.allSatisfy({ field in standard.contains { $0.0 == field.name && $0.1 == field.type } }) else {
                    throw WalletPayloadError.invalidTypedData
                }
            } else {
                types["EIP712Domain"] = try standard.filter { domain[$0.0] != nil }.map { try Field($0.0, $0.1) }
            }
            for list in types.values {
                for dependency in list.compactMap(\.kind.dependency) where types[dependency] == nil {
                    throw WalletPayloadError.invalidTypedData
                }
            }
            self.types = types
            // A type graph can be cyclic. Bound total work even for graphs with many shared definitions.
            var budget = 262_144
            for name in types.keys {
                let encoded = encodeType(name)
                budget -= encoded.utf8.count
                guard budget >= 0 else { throw WalletPayloadError.invalidTypedData }
                hashes[name] = Keccak256.hash(Data(encoded.utf8))
            }
        }

        func encodeType(_ primary: String) -> String {
            var names: Set<String> = [primary]
            var queue = [primary]
            while let name = queue.popLast() {
                for child in (types[name] ?? []).compactMap(\.kind.dependency) where names.insert(child).inserted {
                    queue.append(child)
                }
            }
            names.remove(primary)
            return ([primary] + names.sorted()).map { name in
                let fields = (types[name] ?? []).map { "\($0.type) \($0.name)" }.joined(separator: ",")
                return "\(name)(\(fields))"
            }.joined()
        }

        func encode(_ value: WalletJSON, as kind: Kind) throws -> (Data, String) {
            switch kind {
            case .structure(let name):
                let values = try value.fields
                guard let fields = types[name], fields.count == values.count, var bytes = hashes[name] else {
                    throw WalletPayloadError.invalidTypedData
                }
                var lines = [String]()
                for field in fields {
                    guard let item = values[field.name] else { throw WalletPayloadError.invalidTypedData }
                    let (word, text) = try encode(item, as: field.kind)
                    bytes.append(word)
                    lines.append("\(field.name) (\(field.type)): \(text)")
                }
                return (Keccak256.hash(bytes), "{\n" + lines.joined(separator: ",\n") + "\n}")
            case .array(let child, let count):
                let items = try value.elements
                guard count == nil || count == items.count else { throw WalletPayloadError.invalidTypedData }
                var bytes = Data()
                var lines = [String]()
                for item in items {
                    let (word, text) = try encode(item, as: child)
                    bytes.append(word)
                    lines.append(text)
                }
                return (Keccak256.hash(bytes), "[" + lines.joined(separator: ", ") + "]")
            case .string:
                let text = try value.text
                // Control and bidi formatting characters must not create fake rows in the review.
                let shown = text.unicodeScalars.map { scalar -> String in
                    switch scalar.properties.generalCategory {
                    case .control, .format, .lineSeparator, .paragraphSeparator:
                        return "\\u{\(String(scalar.value, radix: 16))}"
                    default:
                        return scalar == "\"" || scalar == "\\" ? "\\" + String(scalar) : String(scalar)
                    }
                }.joined()
                return (Keccak256.hash(Data(text.utf8)), "\"\(shown)\"")
            case .bool:
                guard case .bool(let flag) = value else { throw WalletPayloadError.invalidTypedData }
                return (EVMNumber.word(Data([flag ? 1 : 0])), String(flag))
            case .address:
                let checked = try value.address
                return try (EVMNumber.word(value.bytes), checked)
            case .bytes(let count):
                let data = try value.bytes
                guard count == nil || count == data.count else { throw WalletPayloadError.invalidTypedData }
                let word = count == nil ? Keccak256.hash(data) : data + Data(repeating: 0, count: 32 - data.count)
                return (word, "0x" + data.ethereumHex)
            case .integer(let signed, let width):
                let digits = try value.integer
                let negative = digits.first == "-"
                let magnitude = try EVMNumber.parse(negative ? String(digits.dropFirst()) : digits)
                guard magnitude.count <= width, !negative || (signed && !magnitude.isEmpty) else {
                    throw WalletPayloadError.invalidTypedData
                }
                if signed && magnitude.count == width {
                    let limit = Data([128]) + Data(repeating: 0, count: width - 1)
                    guard magnitude.lexicographicallyPrecedes(limit) || (negative && magnitude == limit) else {
                        throw WalletPayloadError.invalidTypedData
                    }
                }
                var word = EVMNumber.word(magnitude)
                if negative {
                    var carry = true
                    for i in word.indices.reversed() {
                        word[i] = ~word[i] &+ (carry ? 1 : 0)
                        carry = carry && word[i] == 0
                    }
                }
                return (word, (negative ? "-" : "") + EVMNumber.decimal(magnitude))
            }
        }
    }
}
