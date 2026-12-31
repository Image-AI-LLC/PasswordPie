import Foundation
import Security

// Fixed-size arithmetic for both primes in SEC 2 §2.4.1. Limbs are little endian;
// the only variable limb lookups are by public loop indices.
private struct Limbs: Equatable {
    var a, b, c, d: UInt64

    init(_ a: UInt64, _ b: UInt64 = 0, _ c: UInt64 = 0, _ d: UInt64 = 0) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
    }

    init(bytes: Data) {
        precondition(bytes.count == 32)
        self = bytes.withUnsafeBytes { raw in
            func word(_ offset: Int) -> UInt64 {
                UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            }
            return Limbs(word(24), word(16), word(8), word(0))
        }
    }

    var bytes: Data {
        var result = Data(capacity: 32)
        for limb in [d, c, b, a] {
            withUnsafeBytes(of: limb.bigEndian) { result.append(contentsOf: $0) }
        }
        return result
    }

    var isZero: Bool { (a | b | c | d) == 0 }

    func limb(_ index: Int) -> UInt64 {
        switch index {
        case 0: return a
        case 1: return b
        case 2: return c
        default: return d
        }
    }

    func bit(_ index: Int) -> UInt64 { (limb(index / 64) >> (index % 64)) & 1 }

    func choosing(_ other: Self, ifBit bit: UInt64) -> Self {
        let mask = 0 &- bit
        return Self(a ^ ((a ^ other.a) & mask), b ^ ((b ^ other.b) & mask),
                    c ^ ((c ^ other.c) & mask), d ^ ((d ^ other.d) & mask))
    }

    // Carry out from the high bit, including the case where the two inputs differ there.
    private static func add(_ x: UInt64, _ y: UInt64, _ carry: inout UInt64) -> UInt64 {
        let result = x &+ y &+ carry
        carry = ((x & y) | ((x | y) & ~result)) >> 63
        return result
    }

    static func + (x: Self, y: Self) -> (value: Self, carry: UInt64) {
        var carry: UInt64 = 0
        let result = Self(add(x.a, y.a, &carry), add(x.b, y.b, &carry),
                          add(x.c, y.c, &carry), add(x.d, y.d, &carry))
        return (result, carry)
    }

    static func - (x: Self, y: Self) -> (value: Self, atLeast: UInt64) {
        var carry: UInt64 = 1
        let result = Self(add(x.a, ~y.a, &carry), add(x.b, ~y.b, &carry),
                          add(x.c, ~y.c, &carry), add(x.d, ~y.d, &carry))
        return (result, carry)
    }

    /// Given 0 <= high * 2^256 + self < 2m, subtract m at most once.
    func reduced(_ m: Self, high: UInt64 = 0) -> Self {
        let (difference, ge) = self - m
        return choosing(difference, ifBit: high | ge)
    }

    /// Add a full product to the accumulator, propagating its high word to the next limb.
    mutating func accumulate(_ value: Self, times factor: UInt64) -> UInt64 {
        var incoming: UInt64 = 0
        func step(_ x: UInt64, _ y: UInt64) -> UInt64 {
            let product = y.multipliedFullWidth(by: factor)
            var c1: UInt64 = 0, c2: UInt64 = 0
            let sum = Self.add(x, product.low, &c1)
            let result = Self.add(sum, incoming, &c2)
            incoming = product.high &+ c1 &+ c2
            return result
        }
        a = step(a, value.a)
        b = step(b, value.b)
        c = step(c, value.c)
        d = step(d, value.d)
        return incoming
    }

    mutating func wipe() {
        withUnsafeMutableBytes(of: &self) { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
    }
}

private struct Montgomery {
    let modulus: Limbs
    private let negInverse: UInt64
    private let rSquared: Limbs
    let one: Limbs

    init(_ modulus: Limbs) {
        self.modulus = modulus
        var inverse: UInt64 = 1
        for _ in 0..<6 { inverse = inverse &* (2 &- modulus.a &* inverse) }
        negInverse = 0 &- inverse
        // R = 2^256; both moduli exceed R/2.
        var r = (Limbs(0) - modulus).value
        one = r
        for _ in 0..<256 {
            let (sum, carry) = r + r
            r = sum.reduced(modulus, high: carry)
        }
        rSquared = r
    }

    func encode(_ value: Limbs) -> Limbs { product(value, rSquared) }
    func decode(_ value: Limbs) -> Limbs { product(value, Limbs(1)) }

    func add(_ x: Limbs, _ y: Limbs) -> Limbs {
        let (sum, carry) = x + y
        return sum.reduced(modulus, high: carry)
    }

    func subtract(_ x: Limbs, _ y: Limbs) -> Limbs {
        let (difference, ge) = x - y
        return (difference + modulus).value.choosing(difference, ifBit: ge)
    }

    /// Coarsely integrated operand scanning. At each step add a multiple of m so
    /// the low limb is zero; dropping that limb divides exactly by 2^64.
    func product(_ x: Limbs, _ y: Limbs) -> Limbs {
        var z = Limbs(0)
        var high: UInt64 = 0
        for i in 0..<4 {
            let u = z.accumulate(x, times: y.limb(i))
            let correction = z.a &* negInverse
            let v = z.accumulate(modulus, times: correction)
            let top = u &+ v &+ high
            high = ((u & v) | ((u | v) & ~top)) >> 63
            z = Limbs(z.b, z.c, z.d, top)
        }
        return z.reduced(modulus, high: high)
    }

    /// Exponents are public constants: m - 2 or (p + 1) / 4.
    func power(_ base: Limbs, _ exponent: Limbs) -> Limbs {
        var result = one
        for i in (0..<256).reversed() {
            result = product(result, result)
            if exponent.bit(i) == 1 { result = product(result, base) }
        }
        return result
    }

    func inverse(_ x: Limbs) -> Limbs { power(x, (modulus - Limbs(2)).value) }
}

private let field = Montgomery(Limbs(0xfffffffefffffc2f, .max, .max, .max))
private let order = Montgomery(Limbs(0xbfd25e8cd0364141, 0xbaaedce6af48a03b, 0xfffffffffffffffe, .max))

private struct Coordinate {
    let value: Limbs
    init(_ raw: Limbs) { value = field.encode(raw) }
    init(encoded: Limbs) { value = encoded }
    var raw: Limbs { field.decode(value) }

    static func + (x: Self, y: Self) -> Self { Self(encoded: field.add(x.value, y.value)) }
    static func - (x: Self, y: Self) -> Self { Self(encoded: field.subtract(x.value, y.value)) }
    static func * (x: Self, y: Self) -> Self { Self(encoded: field.product(x.value, y.value)) }

    func choosing(_ other: Self, ifBit bit: UInt64) -> Self {
        Self(encoded: value.choosing(other.value, ifBit: bit))
    }
}

private struct CurvePoint {
    let x, y, z: Coordinate
    static let one = Coordinate(encoded: field.one)
    static let zero = Coordinate(encoded: Limbs(0))
    static let infinity = CurvePoint(x: zero, y: one, z: zero)
    static let b3 = Coordinate(Limbs(21))
    static let generator = CurvePoint(
        x: Coordinate(Limbs(0x59f2815b16f81798, 0x029bfcdb2dce28d9, 0x55a06295ce870b07, 0x79be667ef9dcbbac)),
        y: Coordinate(Limbs(0x9c47d08ffb10d4b8, 0xfd17b448a6855419, 0x5da4fbfc0e1108a8, 0x483ada7726a3c465)),
        z: one
    )

    /// Renes–Costello–Batina add-2015-rcb in homogeneous coordinates with a=0.
    /// Complete for this curve: no exceptional paths for doubling, inverses or infinity.
    static func + (p: Self, q: Self) -> Self {
        let xx = p.x * q.x, yy = p.y * q.y, zz = p.z * q.z
        let xy = (p.x + p.y) * (q.x + q.y) - xx - yy
        let xz = (p.x + p.z) * (q.x + q.z) - xx - zz
        let yz = (p.y + p.z) * (q.y + q.z) - yy - zz
        let bz = b3 * zz, bx = b3 * xz, triple = xx + xx + xx
        let minus = yy - bz, plus = yy + bz
        return Self(x: xy * minus - yz * bx, y: minus * plus + triple * bx, z: yz * plus + xy * triple)
    }

    /// One doubling and one complete addition per bit, then mask-select every limb.
    func multiplied(by scalar: Limbs) -> Self {
        var result = Self.infinity
        for index in (0..<256).reversed() {
            let bit = scalar.bit(index)
            let twice = result + result
            let next = twice + self
            result = Self(x: twice.x.choosing(next.x, ifBit: bit), y: twice.y.choosing(next.y, ifBit: bit),
                          z: twice.z.choosing(next.z, ifBit: bit))
        }
        return result
    }

    func affine() throws -> (x: Limbs, y: Limbs) {
        guard !z.value.isZero else { throw Secp256k1.Failure.invalidPoint }
        let reciprocal = Coordinate(encoded: field.inverse(z.value))
        return ((x * reciprocal).raw, (y * reciprocal).raw)
    }
}

/// Only the app signs; the broker must first decode the intent, verify approval and reserve its amount.
public enum Secp256k1 {
    public enum Failure: Error {
        case invalidKey, invalidDigest, invalidSignature, invalidPoint, random(OSStatus)
    }

    /// Use on owned buffers (not shared Data slices): callers of generatePrivateKey or decrypt
    /// are responsible for wiping their own copy as soon as the operation completes.
    public static func wipe(_ data: inout Data) {
        data.withUnsafeMutableBytes { raw in
            if let p = raw.baseAddress { _ = memset_s(p, raw.count, 0, raw.count) }
        }
    }

    static func randomBytes(count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else {
            wipe(&bytes)
            throw Failure.random(status)
        }
        return bytes
    }

    public static func generatePrivateKey() throws -> Data {
        while true {
            var bytes = try randomBytes(count: 32)
            if isValid(privateKey: bytes) { return bytes }
            wipe(&bytes)
        }
    }

    private static func isScalar(_ value: Limbs) -> Bool {
        !value.isZero && (value - order.modulus).atLeast == 0
    }

    public static func isValid(privateKey: Data) -> Bool {
        guard privateKey.count == 32 else { return false }
        var d = Limbs(bytes: privateKey)
        defer { d.wipe() }
        return isScalar(d)
    }

    public static func publicKey(privateKey: Data) throws -> Data {
        guard privateKey.count == 32 else { throw Failure.invalidKey }
        var d = Limbs(bytes: privateKey)
        defer { d.wipe() }
        guard isScalar(d) else { throw Failure.invalidKey }
        let (x, y) = try CurvePoint.generator.multiplied(by: d).affine()
        return Data([4]) + x.bytes + y.bytes
    }

    private static func address(coordinates: Data) throws -> String {
        try EthereumAddress.checksummed("0x" + Keccak256.hash(coordinates).suffix(20).ethereumHex)
    }

    public static func address(privateKey: Data) throws -> String {
        try address(coordinates: publicKey(privateKey: privateKey).dropFirst())
    }

    /// RFC 6979 §3.2 with HMAC-SHA256. Only a rejection advances through step h.3.
    private struct Nonce {
        var k = Data(count: 32)
        var v = Data(repeating: 1, count: 32)

        mutating func clear() {
            Secp256k1.wipe(&k)
            Secp256k1.wipe(&v)
        }

        mutating func advance() {
            let next = importHMACSHA256(v, key: k)
            Secp256k1.wipe(&v)
            v = next
        }

        mutating func update(_ separator: UInt8, key: Data = Data(), hash: Data = Data()) {
            var input = Data(capacity: 33 + key.count + hash.count)
            defer { Secp256k1.wipe(&input) }
            input.append(v)
            input.append(separator)
            input.append(key)
            input.append(hash)
            let next = importHMACSHA256(input, key: k)
            Secp256k1.wipe(&k)
            k = next
            advance()
        }
    }

    /// r || low-s || yParity. Ethereum's one-bit recovery id cannot represent x >= n.
    public static func sign(digest: Data, privateKey: Data) throws -> Data {
        guard digest.count == 32 else { throw Failure.invalidDigest }
        guard privateKey.count == 32 else { throw Failure.invalidKey }
        var d = Limbs(bytes: privateKey)
        defer { d.wipe() }
        guard isScalar(d) else { throw Failure.invalidKey }
        let z = Limbs(bytes: digest).reduced(order.modulus)
        var nonce = Nonce()
        defer { nonce.clear() }
        nonce.update(0, key: privateKey, hash: z.bytes)
        nonce.update(1, key: privateKey, hash: z.bytes)
        while true {
            nonce.advance()
            var k = Limbs(bytes: nonce.v)
            defer { k.wipe() }
            if isScalar(k) {
                let (r, y) = try CurvePoint.generator.multiplied(by: k).affine()
                if isScalar(r) {
                    var rd = order.product(order.encode(r), order.encode(d))
                    var inverse = order.inverse(order.encode(k))
                    defer {
                        rd.wipe()
                        inverse.wipe()
                    }
                    let s = order.decode(order.product(inverse, order.add(order.encode(z), rd)))
                    if !s.isZero {
                        let negative = (order.modulus - s).value
                        let high = (s - negative).atLeast
                        let parity = UInt8((y.a & 1) ^ high)
                        return r.bytes + s.choosing(negative, ifBit: high).bytes + Data([parity])
                    }
                }
            }
            nonce.update(0)
        }
    }

    public static func recoverAddress(digest: Data, signature: Data) throws -> String {
        guard digest.count == 32 else { throw Failure.invalidDigest }
        guard signature.count == 65, let parity = signature.last, parity <= 1 else { throw Failure.invalidSignature }
        let r = Limbs(bytes: signature.prefix(32))
        let s = Limbs(bytes: signature.dropFirst(32).prefix(32))
        guard isScalar(r), isScalar(s), (s - (order.modulus - s).value).atLeast == 0 else { throw Failure.invalidSignature }

        // Decompress R. As p = 3 mod 4, the square root exponent is (p + 1) / 4.
        let x = Coordinate(r)
        let yy = x * x * x + Coordinate(Limbs(7))
        let exponent = Limbs(0xffffffffbfffff0c, .max, .max, 0x3fffffffffffffff)
        var y = Coordinate(encoded: field.power(yy.value, exponent))
        guard (y * y).value == yy.value else { throw Failure.invalidPoint }
        if y.raw.a & 1 != UInt64(parity) { y = CurvePoint.zero - y }
        let point = CurvePoint(x: x, y: y, z: CurvePoint.one)

        // Q = r^-1 (sR - zG), with the scalar arithmetic modulo n.
        let z = Limbs(bytes: digest).reduced(order.modulus)
        let reciprocal = order.inverse(order.encode(r))
        let u = order.product(reciprocal, order.subtract(Limbs(0), z))
        let v = order.product(reciprocal, s)
        let publicPoint = CurvePoint.generator.multiplied(by: u) + point.multiplied(by: v)
        let coordinates = try publicPoint.affine()
        return try address(coordinates: coordinates.x.bytes + coordinates.y.bytes)
    }

    public static func verify(digest: Data, signature: Data, address: String) -> Bool {
        guard EthereumAddress.isValid(address), let signer = try? recoverAddress(digest: digest, signature: signature) else { return false }
        return signer.lowercased() == address.lowercased()
    }
}
