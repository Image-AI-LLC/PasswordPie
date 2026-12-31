import Foundation
import XCTest
@testable import PasswordPieCore

final class WalletCryptoTests: XCTestCase {
    private let key = Data(repeating: 0x46, count: 32)
    private let address = "0x9d8A62f656a8d1615C1294fd71e9CFb3E4855A4F"
    private let order = "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141"

    private func bytes(_ text: String) -> Data {
        Data(ethereumHex: text)!
    }

    func testEthereumHex() {
        XCTAssertEqual(bytes("0x010aFf"), Data([1, 10, 255]))
        XCTAssertEqual(bytes("010aff").ethereumHex, "010aff")
        XCTAssertEqual(bytes("0x"), Data())
        for bad in ["0", "f ", "+e", "0x01\n", "0X11", "aabbxx", "00🤔"] {
            XCTAssertNil(Data(ethereumHex: bad))
        }
    }

    func testEthereumKeccakNotSHA3AndRateBoundaries() {
        XCTAssertEqual(Keccak256.hash(Data()).ethereumHex, "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470")
        XCTAssertEqual(Keccak256.hash(Data("transfer(address,uint256)".utf8)).prefix(4).ethereumHex, "a9059cbb")
        // viem.keccak256(hex) for a3 repeated 135, 136, 137 and 500 times.
        for (count, expected) in [
            (135, "3d28d08c3dacab77392064a939f3e7f8d03f2e02e2c664ac08a05f63ac652626"),
            (136, "b82d89d96e5575d11a9e1f4cabb2a45e60899e69a19a724cd796bdcf13511018"),
            (137, "ec8008a74e50bc7d6b22c3ad85402bf10e6d4449f3c8618e36c461b8a44eeafb"),
            (500, "b20b9f7b4145e33320bcd46ff2de29d01a894bff6a876eb28e7955cdc1b31745")
        ] {
            XCTAssertEqual(Keccak256.hash(Data(repeating: 0xa3, count: count)).ethereumHex, expected)
        }
    }

    func testEIP55() throws {
        for example in [
            "0x52908400098527886E0F7030069857D2E4169EE7",
            "0xde709f2102306220921060314715629080e2fb77",
            "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed",
            "0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359",
            "0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB",
            "0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb"
        ] {
            XCTAssertEqual(try EthereumAddress.checksummed(example.lowercased()), example)
            XCTAssertTrue(EthereumAddress.isValid(example))
            XCTAssertTrue(EthereumAddress.isValid(example.lowercased()))
        }
        XCTAssertFalse(EthereumAddress.isValid("0x5aaeb6053F3E94C9b9A09f33669435E7Ef1BeAed"))
        for malformed in ["0x", String(address.dropFirst(2)), "0xzz" + address.dropFirst(4), address + "0"] {
            XCTAssertThrowsError(try EthereumAddress.checksummed(malformed))
            XCTAssertFalse(EthereumAddress.isValid(malformed))
        }
    }

    func testSEC2GeneratorPrivateKeyRangeAndRandomness() throws {
        XCTAssertEqual(try Secp256k1.publicKey(privateKey: bytes(String(repeating: "00", count: 31) + "01")).ethereumHex,
            "0479be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8")
        for invalid in [Data(), Data(count: 32), bytes(order), Data(repeating: 255, count: 32), key.dropFirst(), key + Data([1])] {
            XCTAssertFalse(Secp256k1.isValid(privateKey: invalid))
            XCTAssertThrowsError(try Secp256k1.address(privateKey: invalid))
            XCTAssertThrowsError(try Secp256k1.sign(digest: key, privateKey: invalid))
        }
        var first = try Secp256k1.generatePrivateKey()
        var second = try Secp256k1.generatePrivateKey()
        XCTAssertTrue(Secp256k1.isValid(privateKey: first))
        XCTAssertNotEqual(first, second)
        Secp256k1.wipe(&first)
        Secp256k1.wipe(&second)
        XCTAssertEqual(first, Data(count: 32))
        XCTAssertEqual(second, Data(count: 32))
    }

    func testRFC6979LowSAndRecovery() throws {
        // Published EIP-155 signing example, then viem/accounts privateKeyToAccount(...).sign({ hash }).
        // viem's trailing 1b/1c is written here as parity 00/01. The ff digest exercises bits2octets.
        let vectors = [
            (key, address, "daf5a779ae972f972197303d7b574746c7ef83eadac0f2791ad23db92e4c8e53",
             "28ef61340bd939bc2195fe537567866003e1a15d3c71ff63e1590620aa63627667cbe9d8997f761aecb703304b3800ccf555c9f3dc64214b297fb1966a3b6d8300"),
            (key, address, String(repeating: "ff", count: 32),
             "17884aecc9a888195524c5d53bdf8af29ba0bc8ab53aadb5d4ee7b39a474e52f17d8339a72a6b608d2a2f2a3e4403bb567934e92f04af792b01347709f49b09f00"),
            (bytes(String(repeating: "00", count: 31) + "01"), "0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf",
             "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470",
             "03925438bf9bdfed9cb8d9d9467f8fc624f389846f0db71f4f5c84b483077da62ca68cb1027ace392bc6a84fe0ba29288aa07942f571f56201dd33c009ee388601"),
            (bytes(order.dropLast() + "0"), "0x80C0dbf239224071c59dD8970ab9d542E3414aB2", String(repeating: "00", count: 32),
             "919026f3e239ea52cf530eb6d345dc2b56ef0928f1e9ad20d8f360284dc6504814395e7137e2204f15b69239010f3c34fbb3c858a29b0d106b1fa65bc004726300")
        ]
        for (privateKey, signer, digest, expected) in vectors {
            XCTAssertEqual(try Secp256k1.address(privateKey: privateKey), signer)
            let signature = try Secp256k1.sign(digest: bytes(digest), privateKey: privateKey)
            XCTAssertEqual(signature.ethereumHex, expected)
            XCTAssertEqual(try Secp256k1.recoverAddress(digest: bytes(digest), signature: signature), signer)
            XCTAssertTrue(Secp256k1.verify(digest: bytes(digest), signature: signature, address: signer))
        }
    }

    func testInvalidSignatureOrDigest() throws {
        let signature = try Secp256k1.sign(digest: key, privateKey: key)
        XCTAssertFalse(Secp256k1.verify(digest: Data(count: 32), signature: signature, address: address))
        XCTAssertThrowsError(try Secp256k1.sign(digest: key.dropFirst(), privateKey: key))
        XCTAssertThrowsError(try Secp256k1.recoverAddress(digest: key.dropFirst(), signature: signature))
        for invalid in [signature.dropLast(), signature.dropLast() + Data([2]), Data(count: 65),
                        bytes(order) + signature.suffix(33), signature.prefix(32) + Data(count: 33),
                        signature.prefix(32) + bytes(order.dropLast() + "0") + Data([0])] {
            XCTAssertThrowsError(try Secp256k1.recoverAddress(digest: key, signature: invalid))
        }
    }

    // Ethereum Web3 Secret Storage definition: PBKDF2-SHA-256 vector, with its published address added.
    private let vector = """
    {"address":"008aeeda4d805471df9b2a5b0f38a0c3bcba786b","version":3,"id":"3198bc9c-6672-5ab3-d995-4942343ae5b6",
     "crypto":{"cipher":"aes-128-ctr","cipherparams":{"iv":"6087dab2f9fdbbfaddc31a909735c1e6"},
     "ciphertext":"5318b4d5bcd28de64ee5559e671353e16f075ecae9f99c7a79a38af5f869aa46",
     "kdf":"pbkdf2","kdfparams":{"c":262144,"dklen":32,"prf":"hmac-sha256",
     "salt":"ae3cd4e7013836a3df6bd7241b12db061dbe2c6785853cce422d148a624ce0bd"},
     "mac":"517ead924a9d0dc3124507e3393d175ce3ff7c1e96529c6c555ce9e51205e9b2"}}
    """

    func testWeb3KeystorePublishedVectorAndTampering() throws {
        let password = "testpassword"
        XCTAssertEqual(try Web3Keystore.decrypt(json: vector, password: password).ethereumHex,
                       "7a28b5ba57c53603b0b07b56bba752f7784bf506fa95edc395f5cf6c7514fe9d")
        XCTAssertThrowsError(try Web3Keystore.decrypt(json: vector, password: "wrong"))
        for (before, after) in [
            ("008aeeda", "108aeeda"), ("6087dab2", "6087dab3"), ("5318b4d5", "5318b4d4"), ("1205e9b2", "1205e9b3"),
            ("262144", "1"), ("262144", "999999999"), ("128-ctr", "256-ctr"), ("pbkdf2", "scrypt"), ("256", "512"),
            ("\"version\":3", "\"version\":2"), ("\"dklen\":32", "\"dklen\":31"), ("6087dab2", ""), ("5318b4d5", "")
        ] {
            let modified = vector.replacingOccurrences(of: before, with: after)
            XCTAssertThrowsError(try Web3Keystore.decrypt(json: modified, password: password), before)
        }
    }

    func testKeystoreRejectsAmbiguousMetadata() throws {
        let duplicate = vector.replacingOccurrences(of: #""version":3"#, with: #""version":3,"version":1"#)
        XCTAssertThrowsError(try Web3Keystore.decrypt(json: duplicate, password: "testpassword"))
        let nested = vector.replacingOccurrences(of: #""dklen":32"#, with: #""dklen":32,"dklen":31"#)
        XCTAssertThrowsError(try Web3Keystore.decrypt(json: nested, password: "testpassword"))
    }

    func testKeystorePasswordChangeAndProductionFloor() throws {
        let json = try Web3Keystore.encrypt(privateKey: key, password: "sëcure🔐", address: address)
        XCTAssertTrue(json.contains("\"c\":600000"))
        XCTAssertFalse(json.contains(key.ethereumHex))
        XCTAssertFalse(json.contains("sëcure"))
        XCTAssertThrowsError(try Web3Keystore.changePassword(json: json, oldPassword: "bad", newPassword: "new"))
        let changed = try Web3Keystore.changePassword(json: json, oldPassword: "sëcure🔐", newPassword: "new")
        XCTAssertThrowsError(try Web3Keystore.decrypt(json: changed, password: "sëcure🔐"))
        XCTAssertEqual(try Web3Keystore.decrypt(json: changed, password: "new"), key)
        XCTAssertThrowsError(try Web3Keystore.encrypt(privateKey: key, password: "a", address: address, iterations: 599_999))
        XCTAssertThrowsError(try Web3Keystore.encrypt(privateKey: key, password: "", address: address))
        XCTAssertThrowsError(try Web3Keystore.encrypt(privateKey: key, password: "a", address: "0x" + String(repeating: "00", count: 20)))
    }

    #if DEBUG
    func testWeakIterationsOnlyForFixtures() throws {
        let codec = Web3Keystore.testing
        let json = try codec.encrypt(privateKey: key, password: "test", address: address, iterations: 10)
        XCTAssertEqual(try codec.decrypt(json: json, password: "test"), key)
        XCTAssertThrowsError(try Web3Keystore.decrypt(json: json, password: "test"))
    }
    #endif
}
