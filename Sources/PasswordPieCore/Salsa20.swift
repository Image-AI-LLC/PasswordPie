import Foundation
import CryptoKit

/// 20-round Salsa20 stream cipher (Bernstein) used by KeePass KDBX 3.1 (and optional KDBX 4)
/// for `InnerRandomStreamID == 2` protected field encryption.
struct Salsa20 {
    /// Fixed 8-byte IV specified by KeePass for the Salsa20 inner random stream.
    static let keePassIV = Data([0xE8, 0x30, 0x09, 0x4B, 0x97, 0x20, 0x5D, 0x2A])

    private var state: [UInt32]
    private var keystream = [UInt8]()
    private var offset = 0

    /// Initializes Salsa20 for a KeePass protected stream using `SHA256(protectedStreamKey)` and the fixed 8-byte IV.
    init(protectedStreamKey: Data) {
        let key = Data(SHA256.hash(data: protectedStreamKey))
        self.init(key: key, nonce: Self.keePassIV, counter: 0)
    }

    init(key: Data, nonce: Data, counter: UInt64 = 0) {
        precondition(key.count == 32, "Salsa20 key is 32 bytes")
        precondition(nonce.count == 8, "Salsa20 nonce is 8 bytes")
        let keyBytes = [UInt8](key)
        let nonceBytes = [UInt8](nonce)
        func word(_ bytes: [UInt8], _ index: Int) -> UInt32 {
            let start = index * 4
            return UInt32(bytes[start])
                | (UInt32(bytes[start + 1]) << 8)
                | (UInt32(bytes[start + 2]) << 16)
                | (UInt32(bytes[start + 3]) << 24)
        }
        // Constants "expand 32-byte k"
        let sigma0: UInt32 = 0x61707865
        let sigma1: UInt32 = 0x3320646e
        let sigma2: UInt32 = 0x79622d32
        let sigma3: UInt32 = 0x6b206574
        let c0 = UInt32(truncatingIfNeeded: counter)
        let c1 = UInt32(truncatingIfNeeded: counter >> 32)
        state = [
            sigma0, word(keyBytes, 0), word(keyBytes, 1), word(keyBytes, 2),
            word(keyBytes, 3), sigma1, word(nonceBytes, 0), word(nonceBytes, 1),
            c0, c1, sigma2, word(keyBytes, 4),
            word(keyBytes, 5), word(keyBytes, 6), word(keyBytes, 7), sigma3
        ]
    }

    mutating func xor(_ input: Data) -> Data {
        guard !input.isEmpty else { return Data() }
        var output = Data(count: input.count)
        input.withUnsafeBytes { inBuf in
            output.withUnsafeMutableBytes { outBuf in
                let src = inBuf.bindMemory(to: UInt8.self)
                let dst = outBuf.bindMemory(to: UInt8.self)
                for index in 0..<src.count {
                    if offset == keystream.count {
                        refill()
                    }
                    dst[index] = src[index] ^ keystream[offset]
                    offset += 1
                }
            }
        }
        return output
    }

    private mutating func refill() {
        var x = state
        for _ in 0..<10 {
            // Column round
            salsaQuarterRound(&x, 0, 4, 8, 12)
            salsaQuarterRound(&x, 5, 9, 13, 1)
            salsaQuarterRound(&x, 10, 14, 2, 6)
            salsaQuarterRound(&x, 15, 3, 7, 11)
            // Row round
            salsaQuarterRound(&x, 0, 1, 2, 3)
            salsaQuarterRound(&x, 5, 6, 7, 4)
            salsaQuarterRound(&x, 10, 11, 8, 9)
            salsaQuarterRound(&x, 15, 12, 13, 14)
        }
        var block = [UInt8]()
        block.reserveCapacity(64)
        for index in 0..<16 {
            let value = x[index] &+ state[index]
            block.append(UInt8(truncatingIfNeeded: value))
            block.append(UInt8(truncatingIfNeeded: value >> 8))
            block.append(UInt8(truncatingIfNeeded: value >> 16))
            block.append(UInt8(truncatingIfNeeded: value >> 24))
        }
        keystream = block
        offset = 0
        state[8] = state[8] &+ 1
        if state[8] == 0 {
            state[9] = state[9] &+ 1
        }
    }
}

private func salsaQuarterRound(_ x: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
    let t1 = x[a] &+ x[d]
    x[b] ^= (t1 << 7) | (t1 >> 25)
    let t2 = x[b] &+ x[a]
    x[c] ^= (t2 << 9) | (t2 >> 23)
    let t3 = x[c] &+ x[b]
    x[d] ^= (t3 << 13) | (t3 >> 19)
    let t4 = x[d] &+ x[c]
    x[a] ^= (t4 << 18) | (t4 >> 14)
}
