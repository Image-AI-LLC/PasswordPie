import Foundation

public extension Data {
    /// Byte strings only. Unlike transaction quantities, these must have an even number of digits.
    init?(ethereumHex: String) {
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }

        let bytes = ethereumHex.utf8.dropFirst(ethereumHex.hasPrefix("0x") ? 2 : 0)
        guard bytes.count.isMultiple(of: 2) else { return nil }
        self.init(capacity: bytes.count / 2)
        var iterator = bytes.makeIterator()
        while let high = iterator.next(), let low = iterator.next() {
            guard let h = digit(high), let l = digit(low) else { return nil }
            append(h << 4 | l)
        }
    }

    var ethereumHex: String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(count * 2)
        for byte in self {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

public enum EthereumAddress {
    public static func checksummed(_ raw: String) throws -> String {
        guard raw.hasPrefix("0x"), raw.utf8.count == 42, Data(ethereumHex: raw) != nil else {
            throw VaultOpenError.invalid("Expected a 20-byte Ethereum address.")
        }
        var body = Array(raw.lowercased().utf8.dropFirst(2))
        let hash = Keccak256.hash(Data(body))
        for i in body.indices where body[i] >= 97 {
            let mask: UInt8 = i.isMultiple(of: 2) ? 0x80 : 0x08
            if hash[i / 2] & mask != 0 { body[i] -= 32 }
        }
        return "0x" + String(decoding: body, as: UTF8.self)
    }

    /// Like Ethereum clients, accept unchecksummed single-case addresses. Mixed case must match EIP-55.
    public static func isValid(_ text: String) -> Bool {
        guard let expected = try? checksummed(text) else { return false }
        return text == expected || text == text.lowercased() || text.dropFirst(2) == text.dropFirst(2).uppercased()
    }
}

/// Keccak-f[1600], 1088-bit rate, original pad10*1 (not the SHA-3 domain separator).
public enum Keccak256 {
    private static let rotations = [
        0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14
    ]
    private static let constants: [UInt64] = [
        0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000,
        0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
        0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
        0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003,
        0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
        0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008
    ]

    public static func hash(_ data: Data) -> Data {
        var state = [UInt64](repeating: 0, count: 25)
        defer { state.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
        var offset = 0
        for byte in data {
            state[offset / 8] ^= UInt64(byte) << (8 * (offset % 8))
            offset += 1
            if offset == 136 {
                permute(&state)
                offset = 0
            }
        }
        state[offset / 8] ^= UInt64(1) << (8 * (offset % 8))
        state[16] ^= 0x8000000000000000
        permute(&state)
        var result = Data(capacity: 32)
        for lane in state.prefix(4) {
            withUnsafeBytes(of: lane.littleEndian) { result.append(contentsOf: $0) }
        }
        return result
    }

    private static func permute(_ a: inout [UInt64]) {
        var c = [UInt64](repeating: 0, count: 5)
        var b = [UInt64](repeating: 0, count: 25)
        defer {
            b.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
            c.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
        }
        for constant in constants {
            for x in 0..<5 {
                c[x] = a[x] ^ a[x + 5] ^ a[x + 10] ^ a[x + 15] ^ a[x + 20]
            }
            for x in 0..<5 {
                let next = c[(x + 1) % 5]
                let delta = c[(x + 4) % 5] ^ (next << 1 | next >> 63)
                for y in 0..<5 {
                    let i = x + 5 * y
                    let word = a[i] ^ delta
                    let rotation = rotations[i]
                    b[y + 5 * ((2 * x + 3 * y) % 5)] = word << rotation | word >> (64 - rotation)
                }
            }
            for row in stride(from: 0, to: 25, by: 5) {
                for x in 0..<5 {
                    a[row + x] = b[row + x] ^ (~b[row + (x + 1) % 5] & b[row + (x + 2) % 5])
                }
            }
            a[0] ^= constant
        }
    }
}
