import CommonCrypto
import Foundation

/// Ethereum Web3 Secret Storage v3. Only the AES-128-CTR / PBKDF2-SHA256 profile is accepted.
/// Like other Web3 clients we write the lowercase address without a 0x prefix.
public enum Web3Keystore {
    public enum Failure: Error {
        case invalidFormat, invalidIterations, missingPassword, wrongPasswordOrDamaged, addressMismatch, cipher
    }

    private struct KeyFile: Codable {
        let version: Int
        let id: UUID
        let address: String
        let crypto: Crypto
    }

    private struct Crypto: Codable {
        let cipher: String
        let cipherparams: CipherParams
        let ciphertext: String
        let kdf: String
        let kdfparams: KDFParams
        let mac: String
    }

    private struct CipherParams: Codable {
        let iv: String
    }

    private struct KDFParams: Codable {
        let c: Int
        let dklen: Int
        let prf: String
        let salt: String
    }

    // Read the original Ethereum PBKDF2 test vector and existing v3 files, but never
    // produce a new file with fewer than 600,000 rounds. Bound the cost of untrusted input.
    private static let production = Codec(readFloor: 262_144, writeFloor: 600_000)
    #if DEBUG
    static let testing = Codec(readFloor: 1, writeFloor: 1)
    #endif

    public static func encrypt(privateKey: Data, password: String, address: String, iterations: Int = 600_000) throws -> String {
        try production.encrypt(privateKey: privateKey, password: password, address: address, iterations: iterations)
    }

    /// The owner must wipe the returned buffer (Secp256k1.wipe) immediately after use.
    public static func decrypt(json: String, password: String) throws -> Data {
        try production.decrypt(json: json, password: password)
    }

    public static func changePassword(json: String, oldPassword: String, newPassword: String) throws -> String {
        var key = try decrypt(json: json, password: oldPassword)
        defer { Secp256k1.wipe(&key) }
        return try encrypt(privateKey: key, password: newPassword, address: Secp256k1.address(privateKey: key))
    }

    struct Codec {
        fileprivate let readFloor: Int
        fileprivate let writeFloor: Int
        private static let maximumRounds = 5_000_000

        func encrypt(privateKey: Data, password: String, address: String, iterations: Int) throws -> String {
            guard (writeFloor...Self.maximumRounds).contains(iterations) else { throw Failure.invalidIterations }
            guard EthereumAddress.isValid(address), try Secp256k1.address(privateKey: privateKey).lowercased() == address.lowercased() else {
                throw Failure.addressMismatch
            }
            let salt = try Secp256k1.randomBytes(count: 32)
            let iv = try Secp256k1.randomBytes(count: 16)
            var derived = try derive(password, salt: salt, rounds: iterations)
            defer { Secp256k1.wipe(&derived) }
            let ciphertext = try crypt(privateKey, derived: derived, iv: iv)
            let params = KDFParams(c: iterations, dklen: 32, prf: "hmac-sha256", salt: salt.ethereumHex)
            let crypto = Crypto(cipher: "aes-128-ctr", cipherparams: CipherParams(iv: iv.ethereumHex),
                                ciphertext: ciphertext.ethereumHex, kdf: "pbkdf2", kdfparams: params,
                                mac: mac(derived, ciphertext).ethereumHex)
            let file = KeyFile(version: 3, id: UUID(), address: String(address.lowercased().dropFirst(2)), crypto: crypto)
            return String(decoding: try JSONEncoder().encode(file), as: UTF8.self)
        }

        func decrypt(json: String, password: String) throws -> Data {
            guard json.utf8.count <= 16_384 else { throw Failure.invalidFormat }
            let data = Data(json.utf8)
            // Reject duplicate keys before decoding: other v3 clients may pick a different value.
            guard (try? WalletJSON.parse(data)) != nil, let file = try? JSONDecoder().decode(KeyFile.self, from: data),
                  file.version == 3, EthereumAddress.isValid("0x" + file.address) else { throw Failure.invalidFormat }
            let crypto = file.crypto
            let params = crypto.kdfparams
            guard crypto.cipher == "aes-128-ctr", crypto.kdf == "pbkdf2", params.dklen == 32,
                  params.prf == "hmac-sha256" else { throw Failure.invalidFormat }
            guard (readFloor...Self.maximumRounds).contains(params.c) else { throw Failure.invalidIterations }
            let salt = try bytes(params.salt, count: 32)
            let iv = try bytes(crypto.cipherparams.iv, count: 16)
            let ciphertext = try bytes(crypto.ciphertext, count: 32)
            let expected = try bytes(crypto.mac, count: 32)
            var derived = try derive(password, salt: salt, rounds: params.c)
            defer { Secp256k1.wipe(&derived) }
            let actual = mac(derived, ciphertext)
            let matched = actual.withUnsafeBytes { a in
                expected.withUnsafeBytes { b in timingsafe_bcmp(a.baseAddress!, b.baseAddress!, 32) == 0 }
            }
            guard matched else { throw Failure.wrongPasswordOrDamaged }
            // v3's MAC does not cover the IV or the public address. Always recompute the address.
            var key = try crypt(ciphertext, derived: derived, iv: iv)
            guard let signer = try? Secp256k1.address(privateKey: key), signer.lowercased() == "0x" + file.address.lowercased() else {
                Secp256k1.wipe(&key)
                throw Failure.addressMismatch
            }
            return key
        }

        private func bytes(_ text: String, count: Int) throws -> Data {
            guard text.utf8.count == count * 2, let data = Data(ethereumHex: text), data.count == count else {
                throw Failure.invalidFormat
            }
            return data
        }

        private func derive(_ password: String, salt: Data, rounds: Int) throws -> Data {
            guard !password.isEmpty else { throw Failure.missingPassword }
            var bytes = Data(password.utf8)
            defer { Secp256k1.wipe(&bytes) }
            return try importPBKDF2(password: bytes, salt: salt, iterations: rounds, length: 32, sha512: false)
        }

        private func mac(_ derived: Data, _ ciphertext: Data) -> Data {
            var input = Data(capacity: 48)
            defer { Secp256k1.wipe(&input) }
            input.append(derived.suffix(16))
            input.append(ciphertext)
            return Keccak256.hash(input)
        }

        /// CTR is a stream cipher: encrypt and decrypt are the same operation. Only the
        /// first half of derived is passed as the AES key. No padding or partial blocks.
        private func crypt(_ input: Data, derived: Data, iv: Data) throws -> Data {
            var ref: CCCryptorRef?
            let status = derived.withUnsafeBytes { key in
                iv.withUnsafeBytes { counter in
                    CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                                            CCPadding(ccNoPadding), counter.baseAddress, key.baseAddress, kCCKeySizeAES128,
                                            nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &ref)
                }
            }
            guard status == kCCSuccess, let ref else { throw Failure.cipher }
            defer { CCCryptorRelease(ref) }
            var output = Data(count: input.count)
            var written = 0
            let result = input.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    CCCryptorUpdate(ref, source.baseAddress, source.count, destination.baseAddress, destination.count, &written)
                }
            }
            guard result == kCCSuccess, written == input.count else {
                Secp256k1.wipe(&output)
                throw Failure.cipher
            }
            return output
        }
    }
}
