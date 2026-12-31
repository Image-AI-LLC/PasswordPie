import CommonCrypto
import CryptoKit
import Foundation
@testable import PasswordPieCore
import XCTest

final class KDBXCompatTests: XCTestCase {
    // MARK: - Salsa20 & Twofish Crypto Primitives

    func testSalsa20MatchesECRYPTSet1Vector0() {
        // Bernstein / ECRYPT Salsa20/20 verified test vector (Set 1, vector 0):
        // 32-byte key [0x80, 0, ..., 0], 8-byte nonce all zeros, block 0.
        var key = Data(repeating: 0, count: 32)
        key[0] = 0x80
        let nonce = Data(repeating: 0, count: 8)
        var cipher = Salsa20(key: key, nonce: nonce, counter: 0)
        let stream = cipher.xor(Data(repeating: 0, count: 64))
        XCTAssertEqual(
            hex(stream),
            "E3BE8FDD8BECA2E3EA8EF9475B29A6E7003951E1097A5C38D23B7A5FAD9F6844B22C97559E2723C7CBBD3FE4FC8D9A0744652A83E72A9C461876AF4D7EF1A117"
        )

        // Multi-block stream check (spans block boundary > 64 bytes) and symmetric XOR roundtrip.
        let plaintext = Data((0..<150).map { UInt8($0 & 0xff) })
        var enc = Salsa20(protectedStreamKey: Data("keepass-salsa20-seed".utf8))
        let ct = enc.xor(plaintext)
        XCTAssertNotEqual(ct, plaintext)
        var dec = Salsa20(protectedStreamKey: Data("keepass-salsa20-seed".utf8))
        XCTAssertEqual(dec.xor(ct), plaintext)
    }

    func testTwofishCBCEncryptDecryptAndKnownBlockVector() throws {
        // Known AES-submission vector: Twofish-256 zero key, zero block -> 57FF739D4DC92C1BD7FC01700CC8216F.
        // With IV = 0 and 16-byte all-zero plaintext, CBC block 0 = E(0 ^ 0) = 57FF739D4DC92C1BD7FC01700CC8216F.
        let zeroKey = Data(repeating: 0, count: 32)
        let zeroIV = Data(repeating: 0, count: 16)
        let zeroBlock = Data(repeating: 0, count: 16)
        let cbc = try Twofish.cbcEncrypt(zeroBlock, key: zeroKey, iv: zeroIV)
        XCTAssertEqual(cbc.count, 32) // 16B data + 16B full PKCS#7 pad block
        XCTAssertEqual(hex(cbc.prefix(16)), "57FF739D4DC92C1BD7FC01700CC8216F")
        XCTAssertEqual(try Twofish.cbcDecrypt(cbc, key: zeroKey, iv: zeroIV), zeroBlock)

        // Roundtrip across edge lengths (0, 1, 15, 16, 17, 63, 64, 100 bytes).
        let key = Data(SHA256.hash(data: Data("twofish-test-key".utf8)))
        let iv = Data((0..<16).map { UInt8($0 + 1) })
        for length in [0, 1, 15, 16, 17, 63, 64, 100] {
            let input = Data((0..<length).map { UInt8(($0 * 37) & 0xff) })
            let encrypted = try Twofish.cbcEncrypt(input, key: key, iv: iv)
            XCTAssertEqual(encrypted.count % 16, 0)
            let decrypted = try Twofish.cbcDecrypt(encrypted, key: key, iv: iv)
            XCTAssertEqual(decrypted, input, "Twofish CBC failed for length \(length)")
        }
    }

    // MARK: - KDBX 4 Outer Ciphers (ChaCha20 & Twofish) Lossless R/W

    func testKDBX4ChaCha20OuterCipherLosslessRoundtripAndPreservesCipherUUID() throws {
        let attachment = Data("chacha20 attachment bytes".utf8)
        let initial = try KDBX.testingDatabase(
            xml: richKDBX4XML(),
            binaries: [attachment],
            password: "secret",
            cipher: .chacha20
        )

        // Wrong password must fail cleanly.
        XCTAssertThrowsError(try KDBX.load(data: initial, password: "wrong")) { error in
            XCTAssertEqual(error as? KDBXError, .wrongPassword)
        }

        var vault = try KDBX.load(data: initial, password: "secret")
        XCTAssertFalse(vault.isLegacyKDBX3)
        XCTAssertEqual(vault.outerCipher, .chacha20)
        XCTAssertEqual(vault.preserve?.headerFields.first(where: { $0.type == 2 })?.payload, KDBXOuterCipher.chacha20.uuid)
        let initialNonce = try XCTUnwrap(vault.preserve?.headerFields.first(where: { $0.type == 7 })?.payload)
        XCTAssertEqual(initialNonce.count, 12, "ChaCha20 outer cipher uses a 12-byte nonce")
        XCTAssertEqual(vault.entries.first(where: { $0.title == "Cafe" })?.password, "live-secret")
        let cafeID = try XCTUnwrap(vault.entries.first(where: { $0.title == "Cafe" })?.id)
        XCTAssertEqual(vault.attachment(named: "note.txt", of: cafeID), attachment)

        // Edit and save: must NEVER silently convert ChaCha20 to AES-256!
        let idx = try XCTUnwrap(vault.entries.firstIndex(where: { $0.title == "Cafe" }))
        vault.entries[idx].password = "chacha-updated"
        let resaved = try KDBX.save(vault: &vault, password: "secret")

        let reloaded = try KDBX.load(data: resaved, password: "secret")
        XCTAssertEqual(reloaded.outerCipher, .chacha20)
        XCTAssertEqual(reloaded.preserve?.headerFields.first(where: { $0.type == 2 })?.payload, KDBXOuterCipher.chacha20.uuid)
        let nextNonce = try XCTUnwrap(reloaded.preserve?.headerFields.first(where: { $0.type == 7 })?.payload)
        XCTAssertEqual(nextNonce.count, 12)
        XCTAssertNotEqual(nextNonce, initialNonce)
        XCTAssertEqual(reloaded.entries.first(where: { $0.title == "Cafe" })?.password, "chacha-updated")
        XCTAssertEqual(reloaded.versions(of: cafeID).last?.fields.first(where: { $0.key == "Password" })?.value, "live-secret")
        XCTAssertEqual(reloaded.attachment(named: "note.txt", of: cafeID), attachment)
        XCTAssertTrue(reloaded.preserve?.document.xmlString.contains("CustomPluginAttr=\"keep\"") == true)
    }

    func testKDBX4TwofishOuterCipherLosslessRoundtripAndPreservesCipherUUID() throws {
        let attachment = Data("twofish attachment bytes".utf8)
        let initial = try KDBX.testingDatabase(
            xml: richKDBX4XML(),
            binaries: [attachment],
            password: "secret",
            cipher: .twofish
        )

        XCTAssertThrowsError(try KDBX.load(data: initial, password: "wrong")) { error in
            XCTAssertEqual(error as? KDBXError, .wrongPassword)
        }

        var vault = try KDBX.load(data: initial, password: "secret")
        XCTAssertFalse(vault.isLegacyKDBX3)
        XCTAssertEqual(vault.outerCipher, .twofish)
        XCTAssertEqual(vault.preserve?.headerFields.first(where: { $0.type == 2 })?.payload, KDBXOuterCipher.twofish.uuid)
        let initialIV = try XCTUnwrap(vault.preserve?.headerFields.first(where: { $0.type == 7 })?.payload)
        XCTAssertEqual(initialIV.count, 16, "Twofish outer cipher uses a 16-byte IV")
        let cafeID = try XCTUnwrap(vault.entries.first(where: { $0.title == "Cafe" })?.id)
        XCTAssertEqual(vault.attachment(named: "note.txt", of: cafeID), attachment)

        // Edit and save: must NEVER silently convert Twofish to AES-256!
        let idx = try XCTUnwrap(vault.entries.firstIndex(where: { $0.title == "Cafe" }))
        vault.entries[idx].password = "twofish-updated"
        let resaved = try KDBX.save(vault: &vault, password: "secret")

        let reloaded = try KDBX.load(data: resaved, password: "secret")
        XCTAssertEqual(reloaded.outerCipher, .twofish)
        XCTAssertEqual(reloaded.preserve?.headerFields.first(where: { $0.type == 2 })?.payload, KDBXOuterCipher.twofish.uuid)
        let nextIV = try XCTUnwrap(reloaded.preserve?.headerFields.first(where: { $0.type == 7 })?.payload)
        XCTAssertEqual(nextIV.count, 16)
        XCTAssertNotEqual(nextIV, initialIV)
        XCTAssertEqual(reloaded.entries.first(where: { $0.title == "Cafe" })?.password, "twofish-updated")
        XCTAssertEqual(reloaded.versions(of: cafeID).last?.fields.first(where: { $0.key == "Password" })?.value, "live-secret")
        XCTAssertEqual(reloaded.attachment(named: "note.txt", of: cafeID), attachment)
        XCTAssertTrue(reloaded.preserve?.document.xmlString.contains("CustomPluginAttr=\"keep\"") == true)
    }

    func testNewDatabaseStillDefaultsToAES256() throws {
        var entry = VaultEntry()
        entry.title = "Fresh"
        entry.password = "pw"
        var vault = Vault(name: "Default", entries: [entry], kdf: .fastTest)
        let data = try KDBX.save(vault: &vault, password: "secret")
        let loaded = try KDBX.load(data: data, password: "secret")
        XCTAssertEqual(loaded.outerCipher, .aes256)
        XCTAssertEqual(loaded.preserve?.headerFields.first(where: { $0.type == 7 })?.payload.count, 16)
    }

    func testKDBX4SupportsOptionalSalsa20InnerStream() throws {
        let streamKey = Data((0..<32).map { UInt8($0 + 7) })
        let doc = try parseKDBXDocument(xml: richKDBX4XML())
        try cryptProtectedValues(in: doc, streamKey: streamKey, algorithm: .salsa20, encrypting: true)
        let data = try KDBX.testingDatabase(
            rawXML: doc.xmlData(),
            streamKey: streamKey,
            password: "secret",
            cipher: .chacha20,
            innerAlgorithm: .salsa20
        )
        let loaded = try KDBX.load(data: data, password: "secret")
        XCTAssertEqual(loaded.outerCipher, .chacha20)
        XCTAssertEqual(loaded.entries.first(where: { $0.title == "Cafe" })?.password, "live-secret")
        let cafeID = try XCTUnwrap(loaded.entries.first(where: { $0.title == "Cafe" })?.id)
        XCTAssertEqual(loaded.versions(of: cafeID).first?.fields.first(where: { $0.key == "Password" })?.value, "old-secret")
    }

    // MARK: - KDBX 3.1 Read-Only & Lossless Upgrade to KDBX 4

    func testKDBX31ReadOnlyAndExplicitLosslessUpgradeToKDBX4() throws {
        let compressedAttachment = Data(repeating: 0x41, count: 4096) + Data("compressed-payload-end".utf8)
        let plainAttachment = Data("plain-uncompressed-attachment".utf8)
        let historyAttachment = Data("historical-attachment-v1".utf8)

        let kdbx3Bytes = try KDBX.testingKDBX3Database(
            xml: try richKDBX3XML(
                compressedAttachment: compressedAttachment,
                plainAttachment: plainAttachment,
                historyAttachment: historyAttachment
            ),
            password: "secret",
            rounds: 120,
            cipher: .aes256,
            innerAlgorithm: .salsa20,
            compressed: true,
            includeHeaderHash: true
        )

        // Header KDF inspection works on KDBX 3.1 too.
        XCTAssertEqual(KDBX.kdf(ofHeader: kdbx3Bytes), .aes(rounds: 120))

        // Wrong password fails cleanly.
        XCTAssertThrowsError(try KDBX.load(data: kdbx3Bytes, password: "wrong")) { error in
            XCTAssertEqual(error as? KDBXError, .wrongPassword)
        }

        // Open KDBX 3.1 read-only.
        var legacy = try KDBX.load(data: kdbx3Bytes, password: "secret")
        XCTAssertTrue(legacy.isLegacyKDBX3)
        XCTAssertEqual(legacy.kdbxFormatVersion, 0x00030001)
        XCTAssertEqual(legacy.outerCipher, .aes256)
        XCTAssertEqual(legacy.name, "Legacy Vault")
        XCTAssertEqual(legacy.rootName, "Root3")
        XCTAssertEqual(legacy.customData["PasswordPie.AgentSharing"], "v1:shared-folder-uuid")
        XCTAssertEqual(legacy.customData["OtherApp.Setting"], "keep-this")

        let cafe = try XCTUnwrap(legacy.entries.first(where: { $0.title == "Cafe" }))
        XCTAssertEqual(cafe.password, "salsa-live-pw")
        XCTAssertEqual(cafe.otp, "otpauth://totp/Cafe?secret=JBSWY3DPEHPK3PXP")
        XCTAssertEqual(cafe.groupPath, ["Work"])
        XCTAssertEqual(legacy.attachmentNames(of: cafe.id), ["report.bin", "readme.txt"])
        XCTAssertEqual(legacy.attachment(named: "report.bin", of: cafe.id), compressedAttachment)
        XCTAssertEqual(legacy.attachment(named: "readme.txt", of: cafe.id), plainAttachment)

        let historyVersions = legacy.versions(of: cafe.id)
        XCTAssertEqual(historyVersions.count, 1)
        XCTAssertEqual(historyVersions.first?.fields.first(where: { $0.key == "Password" })?.value, "salsa-hist-pw")
        let expectedModified = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-06-15T12:34:56Z"))
        let expectedHistModified = try XCTUnwrap(ISO8601DateFormatter().date(from: "2023-01-10T08:00:00Z"))
        XCTAssertEqual(legacy.modified(cafe.id), expectedModified)
        XCTAssertEqual(historyVersions.first?.modified, expectedHistModified)

        // KDBX 3.1 write-back is strictly refused.
        XCTAssertThrowsError(try KDBX.save(vault: &legacy, password: "secret")) { error in
            guard case KDBXError.unsupported = error else {
                return XCTFail("Expected KDBXError.unsupported, got \(error)")
            }
        }

        // Write original KDBX 3.1 file to disk, then create explicit KDBX 4 copy via VaultFile.createKDBX4Copy.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kdbx3-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyURL = dir.appendingPathComponent("Legacy.kdbx")
        try kdbx3Bytes.write(to: legacyURL)
        let upgradedURL = VaultFile.upgradedKDBX4URL(beside: legacyURL)
        XCTAssertEqual(upgradedURL.lastPathComponent, "Legacy (KDBX 4).kdbx")

        let upgradeKDF = KDFParameters(kind: .argon2id(memoryKiB: 1024, iterations: 2, parallelism: 1, version: 0x13))
        let upgradedVault = try VaultFile.createKDBX4Copy(
            from: legacy,
            to: upgradedURL,
            password: "secret",
            keyFile: nil,
            kdf: upgradeKDF
        )

        // Original 3.1 file on disk must be completely untouched!
        XCTAssertEqual(try Data(contentsOf: legacyURL), kdbx3Bytes)
        XCTAssertTrue(legacy.isLegacyKDBX3, "Original in-memory vault stays untouched")

        // Reload upgraded KDBX 4 file from disk and verify 100% lossless preservation.
        let upgradedBytes = try Data(contentsOf: upgradedURL)
        var reloaded = try KDBX.load(data: upgradedBytes, password: "secret")
        XCTAssertFalse(reloaded.isLegacyKDBX3)
        XCTAssertEqual(reloaded.kdbxFormatVersion, 0x00040000)
        XCTAssertEqual(reloaded.kdf, upgradeKDF)
        XCTAssertEqual(reloaded.outerCipher, .aes256)
        XCTAssertEqual(reloaded.name, "Legacy Vault")
        XCTAssertEqual(reloaded.rootName, "Root3")
        XCTAssertEqual(reloaded.rootGroupID, legacy.rootGroupID)
        XCTAssertEqual(reloaded.customData, legacy.customData)
        XCTAssertEqual(reloaded.customData["PasswordPie.AgentSharing"], "v1:shared-folder-uuid")

        // <Meta><Binaries> and <Meta><HeaderHash> must be removed; payloads moved into KDBX 4 InnerPiece.binary.
        let preserve = try XCTUnwrap(reloaded.preserve)
        let rootEl = try XCTUnwrap(preserve.document.rootElement())
        let metaEl = try XCTUnwrap(direct(rootEl, "Meta").first)
        XCTAssertTrue(direct(metaEl, "Binaries").isEmpty, "<Meta><Binaries> must be removed on KDBX 4 upgrade")
        XCTAssertTrue(direct(metaEl, "HeaderHash").isEmpty, "<Meta><HeaderHash> must be removed on KDBX 4 upgrade")
        XCTAssertEqual(preserve.binaryPayloads, [compressedAttachment, plainAttachment, historyAttachment])

        // Verify live attachments AND remapped non-contiguous Ref ("5" -> "2") in history!
        let upgradedCafe = try XCTUnwrap(reloaded.entries.first(where: { $0.id == cafe.id }))
        XCTAssertEqual(upgradedCafe.password, "salsa-live-pw")
        XCTAssertEqual(upgradedCafe.otp, "otpauth://totp/Cafe?secret=JBSWY3DPEHPK3PXP")
        XCTAssertEqual(reloaded.attachment(named: "report.bin", of: cafe.id), compressedAttachment)
        XCTAssertEqual(reloaded.attachment(named: "readme.txt", of: cafe.id), plainAttachment)

        // Check history entry's remapped binary Ref points to index 2 (`historyAttachment`).
        let xmlText = preserve.document.xmlString
        XCTAssertTrue(xmlText.contains("<CustomPluginElement attr=\"preserve-me\">plugin-value</CustomPluginElement>"))
        XCTAssertTrue(xmlText.contains("<Key>old-doc.txt</Key><Value Ref=\"2\""))

        // Timestamps survived accurately and were converted to KDBX 4 binary base64.
        XCTAssertEqual(reloaded.modified(cafe.id), expectedModified)
        XCTAssertEqual(reloaded.versions(of: cafe.id).first?.modified, expectedHistModified)
        XCTAssertEqual(reloaded.versions(of: cafe.id).first?.fields.first(where: { $0.key == "Password" })?.value, "salsa-hist-pw")
        XCTAssertFalse(preserve.firstTimeText(named: "LastModificationTime")?.contains("T") ?? true)

        // Upgraded KDBX 4 vault can now be edited and saved normally!
        let idx = try XCTUnwrap(reloaded.entries.firstIndex(where: { $0.id == cafe.id }))
        reloaded.entries[idx].password = "post-upgrade-pw"
        let editedBytes = try KDBX.save(vault: &reloaded, password: "secret")
        let afterEdit = try KDBX.load(data: editedBytes, password: "secret")
        XCTAssertEqual(afterEdit.entries.first(where: { $0.id == cafe.id })?.password, "post-upgrade-pw")
        XCTAssertEqual(afterEdit.attachment(named: "report.bin", of: cafe.id), compressedAttachment)
        XCTAssertEqual(upgradedVault.entries.map(\.id), reloaded.entries.map(\.id))
    }

    func testKDBX31SupportsChaCha20TwofishUncompressedAndChaCha20InnerStream() throws {
        let minimalXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>
        <Meta><DatabaseName>V3Variants</DatabaseName></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID>
        <String><Key>Title</Key><Value>Item</Value></String>
        <String><Key>Password</Key><Value Protected="True">variant-secret</Value></String>
        </Entry></Group></Root></KeePassFile>
        """
        let combos: [(KDBXOuterCipher, KDBXInnerStreamAlgorithm, Bool)] = [
            (.chacha20, .salsa20, true),
            (.twofish, .salsa20, true),
            (.aes256, .chacha20, false),
            (.chacha20, .chacha20, false)
        ]
        for (cipher, inner, compressed) in combos {
            let data = try KDBX.testingKDBX3Database(
                xml: minimalXML,
                password: "pw",
                rounds: 50,
                cipher: cipher,
                innerAlgorithm: inner,
                compressed: compressed
            )
            let loaded = try KDBX.load(data: data, password: "pw")
            XCTAssertTrue(loaded.isLegacyKDBX3)
            XCTAssertEqual(loaded.outerCipher, cipher)
            XCTAssertEqual(loaded.entries.first?.password, "variant-secret")
        }
    }

    func testOpenRecoveringNeverRewritesLegacyKDBX31File() throws {
        let damagedXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>Damaged3</DatabaseName></Meta><Root><Group><UUID>\(id("33333333-3333-3333-3333-333333333333"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("44444444-4444-4444-4444-444444444444"))</UUID>
        <String><Key>Title</Key><Value>Tom & Jerry</Value></String>
        <String><Key>Password</Key><Value Protected="True">pw</Value></String>
        </Entry></Group></Root></KeePassFile>
        """
        // Build a KDBX 3.1 file with unescaped `&` directly (bypassing XML parser).
        let bytes = try buildRawKDBX3(xmlData: Data(damagedXML.utf8), password: "secret")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kdbx3-recover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("LegacyDamaged.kdbx")
        try bytes.write(to: url)

        let opened = try VaultFile.openRecovering(url: url, password: "secret", keyFile: nil)
        XCTAssertTrue(opened.isLegacyKDBX3)
        XCTAssertNotNil(opened.recovery)
        XCTAssertEqual(opened.entries.first?.title, "Tom & Jerry")
        XCTAssertEqual(try Data(contentsOf: url), bytes, "Damaged KDBX 3.1 file must never be rewritten on disk")
    }

    // MARK: - KeePassXC Real-Binary Interoperability Cross-Check

    func testKeePassXCInteropChaCha20TwofishAndKDBX31Upgrade() throws {
        let cli = "/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: cli), "KeePassXC CLI is not installed")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kdbx-compat-xc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Verify KeePassXC reads & edits BOTH our KDBX 4 ChaCha20 AND KDBX 4 Twofish databases!
        for (name, cipher) in [("chacha20.kdbx", KDBXOuterCipher.chacha20), ("twofish.kdbx", KDBXOuterCipher.twofish)] {
            let dbURL = dir.appendingPathComponent(name)
            let bytes = try KDBX.testingDatabase(
                xml: richKDBX4XML(),
                binaries: [Data("hello-\(name)".utf8)],
                password: "secret",
                cipher: cipher
            )
            try bytes.write(to: dbURL)

            let shown = try runCLI(["show", "-q", "-s", dbURL.path, "Work/Cafe"], stdin: ["secret"])
            XCTAssertTrue(shown.contains("Password: live-secret"), "KeePassXC could not read \(name): \(shown)")

            // Let KeePassXC edit the database and verify PasswordPie reads it back and preserves the cipher!
            _ = try runCLI(["edit", "-q", "-p", dbURL.path, "Work/Cafe"], stdin: ["secret", "from-keepassxc-\(name)"])
            let reloaded = try KDBX.load(data: Data(contentsOf: dbURL), password: "secret")
            XCTAssertEqual(reloaded.outerCipher, cipher)
            XCTAssertEqual(reloaded.entries.first(where: { $0.title == "Cafe" })?.password, "from-keepassxc-\(name)")
        }

        // 2. Create a REAL KDBX 3.1 database with `keepassxc-cli db-create`, attach a file, edit to create history,
        //    open it with PasswordPie, upgrade to KDBX 4, and verify KeePassXC reads the upgraded KDBX 4 file + attachment!
        let legacyURL = dir.appendingPathComponent("from-xc-v3.kdbx")
        let attSource = dir.appendingPathComponent("sample.txt")
        let attBytes = Data("Real KeePassXC 3.1 attachment payload\n".utf8)
        try attBytes.write(to: attSource)

        _ = try runCLI(["db-create", "-q", "-p", "-t", "100", legacyURL.path], stdin: ["secret", "secret"])
        _ = try runCLI(["add", "-q", "-u", "alice", "-p", legacyURL.path, "MyLogin"], stdin: ["secret", "first-pw"])
        _ = try runCLI(["attachment-import", "-q", legacyURL.path, "MyLogin", "sample.txt", attSource.path], stdin: ["secret"])
        _ = try runCLI(["edit", "-q", "-p", legacyURL.path, "MyLogin"], stdin: ["secret", "second-pw"])

        let rawXC = try Data(contentsOf: legacyURL)
        let loadedXC = try KDBX.load(data: rawXC, password: "secret")
        XCTAssertTrue(loadedXC.isLegacyKDBX3, "Expected KeePassXC db-create to produce KDBX 3.1")
        let login = try XCTUnwrap(loadedXC.entries.first(where: { $0.title == "MyLogin" }))
        XCTAssertEqual(login.username, "alice")
        XCTAssertEqual(login.password, "second-pw")
        XCTAssertEqual(loadedXC.attachment(named: "sample.txt", of: login.id), attBytes)
        XCTAssertEqual(loadedXC.versions(of: login.id).first?.fields.first(where: { $0.key == "Password" })?.value, "first-pw")

        let upgradedURL = VaultFile.upgradedKDBX4URL(beside: legacyURL)
        _ = try VaultFile.createKDBX4Copy(
            from: loadedXC,
            to: upgradedURL,
            password: "secret",
            keyFile: nil,
            kdf: KDFParameters(kind: .argon2id(memoryKiB: 1024, iterations: 2, parallelism: 1, version: 0x13))
        )
        XCTAssertEqual(try Data(contentsOf: legacyURL), rawXC)

        let xcShownUpgraded = try runCLI(["show", "-q", "-s", upgradedURL.path, "MyLogin"], stdin: ["secret"])
        XCTAssertTrue(xcShownUpgraded.contains("Password: second-pw"), "KeePassXC failed to show upgraded KDBX 4: \(xcShownUpgraded)")

        let exportedAtt = dir.appendingPathComponent("exported-sample.txt")
        _ = try runCLI(["attachment-export", "-q", upgradedURL.path, "MyLogin", "sample.txt", exportedAtt.path], stdin: ["secret"])
        XCTAssertEqual(try Data(contentsOf: exportedAtt), attBytes)
    }

    // MARK: - Helpers

    private func richKDBX4XML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>
        <Meta>
        <DatabaseName>Compat4</DatabaseName>
        <HistoryMaxItems>10</HistoryMaxItems>
        </Meta>
        <Root>
        <Group>
        <UUID>\(id("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"))</UUID>
        <Name>Passwords</Name>
        <Group>
        <UUID>\(id("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"))</UUID>
        <Name>Work</Name>
        <Entry CustomPluginAttr="keep">
        <UUID>\(id("cccccccc-cccc-cccc-cccc-cccccccccccc"))</UUID>
        <Times><CreationTime>pVSf1Q4AAAA=</CreationTime><LastModificationTime>pVSf1Q4AAAA=</LastModificationTime><LastAccessTime>pVSf1Q4AAAA=</LastAccessTime><ExpiryTime>pVSf1Q4AAAA=</ExpiryTime><Expires>False</Expires><UsageCount>0</UsageCount><LocationChanged>pVSf1Q4AAAA=</LocationChanged></Times>
        <String><Key>Title</Key><Value>Cafe</Value></String>
        <String><Key>UserName</Key><Value>ada</Value></String>
        <String><Key>Password</Key><Value Protected="True">live-secret</Value></String>
        <Binary><Key>note.txt</Key><Value Ref="0"/></Binary>
        <History>
        <Entry>
        <UUID>\(id("cccccccc-cccc-cccc-cccc-cccccccccccc"))</UUID>
        <Times><LastModificationTime>pVSf1Q4AAAA=</LastModificationTime></Times>
        <String><Key>Title</Key><Value>Cafe</Value></String>
        <String><Key>Password</Key><Value Protected="True">old-secret</Value></String>
        </Entry>
        </History>
        </Entry>
        </Group>
        </Group>
        </Root>
        </KeePassFile>
        """
    }

    private func richKDBX3XML(
        compressedAttachment: Data,
        plainAttachment: Data,
        historyAttachment: Data
    ) throws -> String {
        let gzipped0 = try gzipCompress(compressedAttachment).base64EncodedString()
        let raw1 = plainAttachment.base64EncodedString()
        let gzipped5 = try gzipCompress(historyAttachment).base64EncodedString()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>
        <Meta>
        <Generator>KeePass</Generator>
        <DatabaseName>Legacy Vault</DatabaseName>
        <DatabaseNameChanged>2024-06-15T12:34:56Z</DatabaseNameChanged>
        <HistoryMaxItems>10</HistoryMaxItems>
        <Binaries>
        <Binary ID="0" Compressed="True">\(gzipped0)</Binary>
        <Binary ID="1" Compressed="False">\(raw1)</Binary>
        <Binary ID="5" Compressed="True">\(gzipped5)</Binary>
        </Binaries>
        <CustomData>
        <Item><Key>PasswordPie.AgentSharing</Key><Value>v1:shared-folder-uuid</Value></Item>
        <Item><Key>OtherApp.Setting</Key><Value>keep-this</Value></Item>
        </CustomData>
        <CustomPluginElement attr="preserve-me">plugin-value</CustomPluginElement>
        </Meta>
        <Root>
        <Group>
        <UUID>\(id("10101010-1010-1010-1010-101010101010"))</UUID>
        <Name>Root3</Name>
        <Group>
        <UUID>\(id("20202020-2020-2020-2020-202020202020"))</UUID>
        <Name>Work</Name>
        <Entry>
        <UUID>\(id("30303030-3030-3030-3030-303030303030"))</UUID>
        <Times>
        <CreationTime>2023-01-10T08:00:00Z</CreationTime>
        <LastModificationTime>2024-06-15T12:34:56Z</LastModificationTime>
        <LastAccessTime>2024-06-15T12:34:56Z</LastAccessTime>
        <ExpiryTime>2030-01-01T00:00:00Z</ExpiryTime>
        <Expires>False</Expires>
        <UsageCount>3</UsageCount>
        <LocationChanged>2023-01-10T08:00:00Z</LocationChanged>
        </Times>
        <String><Key>Title</Key><Value>Cafe</Value></String>
        <String><Key>UserName</Key><Value>ada</Value></String>
        <String><Key>Password</Key><Value Protected="True">salsa-live-pw</Value></String>
        <String><Key>otp</Key><Value Protected="True">otpauth://totp/Cafe?secret=JBSWY3DPEHPK3PXP</Value></String>
        <Binary><Key>report.bin</Key><Value Ref="0"/></Binary>
        <Binary><Key>readme.txt</Key><Value Ref="1"/></Binary>
        <History>
        <Entry>
        <UUID>\(id("30303030-3030-3030-3030-303030303030"))</UUID>
        <Times><LastModificationTime>2023-01-10T08:00:00Z</LastModificationTime></Times>
        <String><Key>Title</Key><Value>Cafe</Value></String>
        <String><Key>Password</Key><Value Protected="True">salsa-hist-pw</Value></String>
        <Binary><Key>old-doc.txt</Key><Value Ref="5"/></Binary>
        </Entry>
        </History>
        </Entry>
        </Group>
        </Group>
        </Root>
        </KeePassFile>
        """
    }

    private func buildRawKDBX3(xmlData: Data, password: String) throws -> Data {
        // Use testingKDBX3Database with a placeholder, or pack raw XML with InnerRandomStreamID = 0 (None)
        // so damaged XML bytes can be stored verbatim without XML parsing first.
        let masterSeed = Data(repeating: 0x11, count: 32)
        let transformSeed = Data(repeating: 0x22, count: 32)
        let iv = Data(repeating: 0x33, count: 16)
        let streamStart = Data(repeating: 0x44, count: 32)
        var roundsData = Data()
        var r: UInt64 = 10
        withUnsafeBytes(of: &r) { roundsData.append(contentsOf: $0) }
        var compData = Data()
        var c: UInt32 = 0
        withUnsafeBytes(of: &c) { compData.append(contentsOf: $0) }
        var irsData = Data()
        var irs: UInt32 = 0
        withUnsafeBytes(of: &irs) { irsData.append(contentsOf: $0) }

        func appendU16LE(_ v: UInt16, to d: inout Data) {
            d.append(UInt8(v & 0xff))
            d.append(UInt8(v >> 8))
        }
        func appendU32LE(_ v: UInt32, to d: inout Data) {
            d.append(UInt8(v & 0xff))
            d.append(UInt8((v >> 8) & 0xff))
            d.append(UInt8((v >> 16) & 0xff))
            d.append(UInt8((v >> 24) & 0xff))
        }

        var header = Data()
        appendU32LE(0x9AA2D903, to: &header)
        appendU32LE(0xB54BFB67, to: &header)
        appendU32LE(0x00030001, to: &header)
        let fields: [(UInt8, Data)] = [
            (2, KDBXOuterCipher.twofish.uuid),
            (3, compData),
            (4, masterSeed),
            (5, transformSeed),
            (6, roundsData),
            (7, iv),
            (9, streamStart),
            (10, irsData),
            (0, Data([0x0d, 0x0a, 0x0d, 0x0a]))
        ]
        for (type, payload) in fields {
            header.append(type)
            appendU16LE(UInt16(payload.count), to: &header)
            header.append(payload)
        }
        var plain = streamStart
        appendU32LE(0, to: &plain)
        plain.append(Data(SHA256.hash(data: xmlData)))
        appendU32LE(UInt32(xmlData.count), to: &plain)
        plain.append(xmlData)
        appendU32LE(1, to: &plain)
        plain.append(Data(repeating: 0, count: 32))
        appendU32LE(0, to: &plain)

        // Transform composite key using 10 rounds of AES-ECB via KDBX.testingKDBX3Database? No, we can derive directly via CommonCrypto or just use KDBX.testingKDBX3Database with Twofish & rounds=10?
        // Actually we can just use Twofish outer cipher + 0-round? No, rounds must be > 0. Let's use AES-KDF directly via CommonCrypto!
        let comp = try compositeKey(password: password, keyFile: nil)
        let transformed = try aesKDF(comp, seed: transformSeed, rounds: 10)
        let key = Data(SHA256.hash(data: masterSeed + transformed))
        let ct = try Twofish.cbcEncrypt(plain, key: key, iv: iv)
        return header + ct
    }

    private func aesKDF(_ composite: Data, seed: Data, rounds: Int) throws -> Data {
        var block = composite
        for _ in 0..<rounds {
            let outCount = block.count
            var out = Data(count: outCount)
            var written = 0
            let status = block.withUnsafeBytes { inPtr in
                seed.withUnsafeBytes { keyPtr in
                    out.withUnsafeMutableBytes { outPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode),
                            keyPtr.baseAddress, seed.count,
                            nil,
                            inPtr.baseAddress, block.count,
                            outPtr.baseAddress, outCount,
                            &written
                        )
                    }
                }
            }
            XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))
            block = out
        }
        return Data(SHA256.hash(data: block))
    }

    private func id(_ uuidString: String) -> String {
        base64UUID(UUID(uuidString: uuidString)!)
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    @discardableResult
    private func runCLI(_ arguments: [String], stdin lines: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli")
        process.arguments = arguments
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        try process.run()
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let stdout = output.fileHandleForReading.readDataToEndOfFile()
        let stderr = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: stdout, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            let err = String(data: stderr, encoding: .utf8) ?? ""
            XCTFail("keepassxc-cli \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): \(err)\n\(text)")
        }
        return text
    }
}
