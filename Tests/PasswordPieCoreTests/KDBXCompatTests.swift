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
        let bytes = try KDBX.testingKDBX3Database(
            rawXML: Data(damagedXML.utf8),
            password: "secret",
            rounds: 10,
            cipher: .twofish,
            innerAlgorithm: .none,
            compressed: false
        )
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
        let emptySource = dir.appendingPathComponent("empty.txt")
        try Data().write(to: emptySource)

        _ = try runCLI(["db-create", "-q", "-p", "-t", "100", legacyURL.path], stdin: ["secret", "secret"])
        _ = try runCLI(["add", "-q", "-u", "alice", "-p", legacyURL.path, "MyLogin"], stdin: ["secret", "first-pw"])
        _ = try runCLI(["attachment-import", "-q", legacyURL.path, "MyLogin", "sample.txt", attSource.path], stdin: ["secret"])
        _ = try runCLI(["attachment-import", "-q", legacyURL.path, "MyLogin", "empty.txt", emptySource.path], stdin: ["secret"])
        _ = try runCLI(["edit", "-q", "-p", legacyURL.path, "MyLogin"], stdin: ["secret", "second-pw"])

        let rawXC = try Data(contentsOf: legacyURL)
        let loadedXC = try KDBX.load(data: rawXC, password: "secret")
        XCTAssertTrue(loadedXC.isLegacyKDBX3, "Expected KeePassXC db-create to produce KDBX 3.1")
        let login = try XCTUnwrap(loadedXC.entries.first(where: { $0.title == "MyLogin" }))
        XCTAssertEqual(login.username, "alice")
        XCTAssertEqual(login.password, "second-pw")
        XCTAssertEqual(loadedXC.attachment(named: "sample.txt", of: login.id), attBytes)
        XCTAssertEqual(loadedXC.attachment(named: "empty.txt", of: login.id), Data())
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
        let exportedEmpty = dir.appendingPathComponent("exported-empty.txt")
        _ = try runCLI(["attachment-export", "-q", upgradedURL.path, "MyLogin", "empty.txt", exportedEmpty.path], stdin: ["secret"])
        XCTAssertEqual(try Data(contentsOf: exportedEmpty), Data())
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

    func testTwofishSliceSafetyAndInvalidPadding() throws {
        let rawKey = Data([0xAA, 0xBB]) + Data(repeating: 0x11, count: 32) + Data([0xCC])
        let keySlice = rawKey[2..<34]
        let rawIV = Data([0xEE]) + Data(repeating: 0x22, count: 16) + Data([0xFF])
        let ivSlice = rawIV[1..<17]
        let rawPlain = Data([0x01, 0x02, 0x03]) + Data("Twofish slice payload!".utf8) + Data([0x04])
        let plainSlice = rawPlain[3..<(rawPlain.count - 1)]

        let encrypted = try Twofish.cbcEncrypt(plainSlice, key: keySlice, iv: ivSlice)
        let wrapped = Data([0x99]) + encrypted + Data([0x88])
        let cipherSlice = wrapped[1..<(wrapped.count - 1)]
        XCTAssertEqual(try Twofish.cbcDecrypt(cipherSlice, key: keySlice, iv: ivSlice), Data(plainSlice))

        let blockInput = Data([0x00]) + Data(repeating: 0x42, count: 16)
        XCTAssertEqual(
            Twofish.encryptBlock(blockInput[1..<17], key: keySlice),
            Twofish.encryptBlock(Data(repeating: 0x42, count: 16), key: Data(keySlice))
        )

        // Malformed padding length (0) and mismatched padding byte must both be rejected.
        var badZeroPad = encrypted
        badZeroPad[badZeroPad.count - 1] = 0
        XCTAssertThrowsError(try Twofish.cbcDecrypt(badZeroPad, key: Data(keySlice), iv: Data(ivSlice)))
        var badMismatch = try Twofish.cbcEncrypt(Data("123456789012345".utf8), key: Data(keySlice), iv: Data(ivSlice))
        badMismatch[badMismatch.count - 2] ^= 0xFF
        XCTAssertThrowsError(try Twofish.cbcDecrypt(badMismatch, key: Data(keySlice), iv: Data(ivSlice)))
    }

    func testGzipDecompressLimitEnforced() throws {
        let compressed = try gzipCompress(Data(repeating: 0x41, count: 4096))
        XCTAssertEqual(try gzipDecompress(compressed, limit: 4096).count, 4096)
        XCTAssertThrowsError(try gzipDecompress(compressed, limit: 1024)) { error in
            XCTAssertEqual(error as? VaultOpenError, VaultOpenError.unsupported("This file is too large to read."))
        }
    }

    private func sampleKDBX3XML(headerHashPlaceholder: Bool) throws -> String {
        let base = try richKDBX3XML(
            compressedAttachment: Data("compressed-bytes".utf8),
            plainAttachment: Data("plain-bytes".utf8),
            historyAttachment: Data("history-bytes".utf8)
        )
        guard headerHashPlaceholder else { return base }
        return base.replacingOccurrences(of: "<Meta>", with: "<Meta><HeaderHash></HeaderHash>")
    }

    func testParseOuterV3RequiresInnerRandomStreamID() throws {
        let xml = try sampleKDBX3XML(headerHashPlaceholder: false)
        let missing = try KDBX.testingKDBX3Database(
            rawXML: Data(xml.utf8),
            password: "secret",
            innerAlgorithm: .none,
            compressed: false,
            omitFieldTypes: [10]
        )
        XCTAssertThrowsError(try KDBX.load(data: missing, password: "secret"))

        let truncated = try KDBX.testingKDBX3Database(
            rawXML: Data(xml.utf8),
            password: "secret",
            innerAlgorithm: .none,
            compressed: false,
            extraHeaderFields: [HeaderField(type: 10, payload: Data([0x02, 0x00]))],
            omitFieldTypes: [10]
        )
        XCTAssertThrowsError(try KDBX.load(data: truncated, password: "secret"))
    }

    func testDuplicateHeaderCipherUsesLastField() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>DupCipher</DatabaseName></Meta><Root><Group><UUID>\(id("10101010-1010-1010-1010-101010101010"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("20202020-2020-2020-2020-202020202020"))</UUID><String><Key>Title</Key><Value>Item</Value></String><String><Key>Password</Key><Value Protected="True">pw</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        // Construct a KDBX 4 vault whose header has [AES-256, ChaCha20] (last wins -> ChaCha20).
        var built = try KDBX.testingDatabase(
            xml: xml,
            password: "secret",
            cipher: .chacha20
        )
        var loaded = try KDBX.load(data: built, password: "secret")
        let preserve = try XCTUnwrap(loaded.preserve)
        preserve.headerFields.insert(HeaderField(type: 2, payload: KDBXOuterCipher.aes256.uuid), at: 0)
        XCTAssertEqual(preserve.outerCipher, .chacha20)
        built = try KDBX.save(vault: &loaded, password: "secret")
        let reopened = try KDBX.load(data: built, password: "secret")
        XCTAssertEqual(reopened.preserve?.outerCipher, .chacha20)
        XCTAssertEqual(reopened.entries.first?.password, "pw")
    }

    func testKDBX31HeaderHashMismatchAndHashedBlockTamperRejected() throws {
        let xml = try sampleKDBX3XML(headerHashPlaceholder: true)
            .replacingOccurrences(
                of: "<HeaderHash></HeaderHash>",
                with: "<HeaderHash>\(Data(repeating: 0xAA, count: 32).base64EncodedString())</HeaderHash>"
            )
        let badHeaderHash = try KDBX.testingKDBX3Database(
            xml: xml,
            password: "secret",
            includeHeaderHash: false
        )
        XCTAssertThrowsError(try KDBX.load(data: badHeaderHash, password: "secret"))

        let good = try KDBX.testingKDBX3Database(xml: try sampleKDBX3XML(headerHashPlaceholder: false), password: "secret")
        var tampered = good
        tampered[tampered.count - 5] ^= 0xFF
        XCTAssertThrowsError(try KDBX.load(data: tampered, password: "secret"))
    }

    func testKDBX31UpgradeRejectsInvalidBinaryReferencesAndMixes() throws {
        let baseMeta = "<Meta><DatabaseName>BadRefs</DatabaseName>"
        let groupHeader = "<Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>"
        let liveDanglingXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>\(baseMeta)<Binaries><Binary ID="5">\(Data("five".utf8).base64EncodedString())</Binary></Binaries></Meta>\(groupHeader)
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Live</Value></String><Binary><Key>ghost.bin</Key><Value Ref="0"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let liveDangling = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: liveDanglingXML, password: "secret"), password: "secret")
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: liveDangling, password: "secret", keyFile: nil, kdf: .fastTest))

        let histDanglingXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>\(baseMeta)<Binaries><Binary ID="5">\(Data("five".utf8).base64EncodedString())</Binary></Binaries></Meta>\(groupHeader)
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Hist</Value></String>
        <History><Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Old</Value></String><Binary><Key>old.bin</Key><Value Ref="0"/></Binary></Entry></History>
        </Entry></Group></Root></KeePassFile>
        """
        let histDangling = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: histDanglingXML, password: "secret"), password: "secret")
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: histDangling, password: "secret", keyFile: nil, kdf: .fastTest))

        let emptyPoolXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>\(baseMeta)<Binaries/></Meta>\(groupHeader)
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>EmptyPool</Value></String><Binary><Key>missing.bin</Key><Value Ref="0"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let emptyPool = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: emptyPoolXML, password: "secret"), password: "secret")
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: emptyPool, password: "secret", keyFile: nil, kdf: .fastTest))

        let duplicateIDXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>\(baseMeta)<Binaries><Binary ID="0">\(Data("a".utf8).base64EncodedString())</Binary><Binary ID="0">\(Data("b".utf8).base64EncodedString())</Binary></Binaries></Meta>\(groupHeader)
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Dup</Value></String><Binary><Key>a.bin</Key><Value Ref="0"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let duplicateID = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: duplicateIDXML, password: "secret"), password: "secret")
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: duplicateID, password: "secret", keyFile: nil, kdf: .fastTest))

        // Mixed KDBX 4 inner binary + <Meta><Binaries> rejected.
        let mixedVault = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: try sampleKDBX3XML(headerHashPlaceholder: false), password: "secret"), password: "secret")
        mixedVault.preserve?.pieces.append(.binary(flags: 0x01, data: Data("existing".utf8)))
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: mixedVault, password: "secret", keyFile: nil, kdf: .fastTest))
    }

    func testKDBX31UpgradeRejectsKDBX4InputsAndPendingEdits() throws {
        let xml4 = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>V4</DatabaseName></Meta><Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name></Group></Root></KeePassFile>
        """
        for version in [UInt32(0x00040000), UInt32(0x00040001)] {
            let extra = version == 0x00040001 ? [HeaderField(type: 12, payload: Data([0x01, 0x00, 0x00]))] : []
            let bytes4 = try KDBX.testingDatabase(xml: xml4, password: "secret", version: version, extraHeader: extra)
            let v4 = try KDBX.load(data: bytes4, password: "secret")
            XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: v4, password: "secret", keyFile: nil, kdf: .fastTest))
        }

        let legacyBytes = try KDBX.testingKDBX3Database(xml: try sampleKDBX3XML(headerHashPlaceholder: false), password: "secret")
        let loaded = try KDBX.load(data: legacyBytes, password: "secret")

        var editedTitle = loaded
        editedTitle.entries[0].title = "Renamed"
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedTitle, password: "secret", keyFile: nil, kdf: .fastTest))

        var addedEntry = loaded
        var extra = VaultEntry(); extra.title = "New"
        addedEntry.entries.append(extra)
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: addedEntry, password: "secret", keyFile: nil, kdf: .fastTest))

        var editedCustomData = loaded
        editedCustomData.customData["k"] = "v"
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedCustomData, password: "secret", keyFile: nil, kdf: .fastTest))

        var editedName = loaded
        editedName.name = "ChangedDB"
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedName, password: "secret", keyFile: nil, kdf: .fastTest))

        var editedRootName = loaded
        editedRootName.rootName = "ChangedRoot"
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedRootName, password: "secret", keyFile: nil, kdf: .fastTest))
    }

    func testKDBX31UpgradePreservesPluginTimestamps() throws {
        let pluginISO = "2024-06-15T12:34:56Z"
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>
        <Meta><DatabaseName>PluginTS</DatabaseName><DatabaseNameChanged>2023-01-10T08:00:00Z</DatabaseNameChanged>
        <EntryTemplatesGroupChanged>2023-02-11T09:00:00Z</EntryTemplatesGroupChanged>
        <CustomData><Item><Key>K</Key><Value>V</Value><LastModificationTime>2023-01-10T08:00:00Z</LastModificationTime></Item></CustomData>
        <CustomPlugin><Item><LastModificationTime>\(pluginISO)</LastModificationTime></Item></CustomPlugin>
        <PluginNested><KeePassFile><Meta><SettingsChanged>\(pluginISO)</SettingsChanged></Meta></KeePassFile></PluginNested>
        <PluginBinary><Binary><Value Ref="plugin-only"/></Binary></PluginBinary>
        <Binaries><Binary ID="5">\(Data("five".utf8).base64EncodedString())</Binary></Binaries>
        </Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID>
        <Times><LastModificationTime>2023-01-10T08:00:00Z</LastModificationTime></Times>
        <String><Key>Title</Key><Value>Item</Value></String>
        <Binary><Key>five.bin</Key><Value Ref="5"/></Binary>
        <PluginData><Binary><Value Ref="plugin-only"/></Binary><Binary><Value Ref="5"/></Binary></PluginData>
        <History><Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Old</Value></String><Binary><Key>old.bin</Key><Value Ref="5"/></Binary></Entry></History>
        </Entry></Group></Root></KeePassFile>
        """
        let legacyBytes = try KDBX.testingKDBX3Database(xml: xml, password: "secret")
        let legacy = try KDBX.load(data: legacyBytes, password: "secret")
        let upgradedBytes = try KDBX.upgradeToKDBX4(vault: legacy, password: "secret", keyFile: nil, kdf: .fastTest)
        let upgraded = try KDBX.load(data: upgradedBytes, password: "secret")
        let root = try XCTUnwrap(upgraded.preserve?.document.rootElement())
        let meta = try XCTUnwrap(direct(root, "Meta").first)
        XCTAssertNotEqual(direct(meta, "DatabaseNameChanged").first?.stringValue, "2023-01-10T08:00:00Z")
        XCTAssertNotEqual(direct(meta, "EntryTemplatesGroupChanged").first?.stringValue, "2023-02-11T09:00:00Z")
        let customItem = try XCTUnwrap(direct(direct(meta, "CustomData").first!, "Item").first)
        XCTAssertNotEqual(direct(customItem, "LastModificationTime").first?.stringValue, "2023-01-10T08:00:00Z")
        let pluginItem = try XCTUnwrap(direct(direct(meta, "CustomPlugin").first!, "Item").first)
        XCTAssertEqual(direct(pluginItem, "LastModificationTime").first?.stringValue, pluginISO)
        let nestedSettings = try XCTUnwrap(
            direct(direct(direct(direct(meta, "PluginNested").first!, "KeePassFile").first!, "Meta").first!, "SettingsChanged").first
        )
        XCTAssertEqual(nestedSettings.stringValue, pluginISO)
        let metaPluginRef = try XCTUnwrap(
            direct(direct(direct(meta, "PluginBinary").first!, "Binary").first!, "Value").first?.attribute(forName: "Ref")?.stringValue
        )
        XCTAssertEqual(metaPluginRef, "plugin-only")
        let entry = try XCTUnwrap(direct(direct(direct(root, "Root").first!, "Group").first!, "Entry").first)
        let entryPluginBinaries = direct(direct(entry, "PluginData").first!, "Binary")
        XCTAssertEqual(direct(entryPluginBinaries[0], "Value").first?.attribute(forName: "Ref")?.stringValue, "plugin-only")
        XCTAssertEqual(direct(entryPluginBinaries[1], "Value").first?.attribute(forName: "Ref")?.stringValue, "5")
        XCTAssertEqual(direct(direct(entry, "Binary").first!, "Value").first?.attribute(forName: "Ref")?.stringValue, "0")
        let histEntry = try XCTUnwrap(direct(direct(entry, "History").first!, "Entry").first)
        XCTAssertEqual(direct(direct(histEntry, "Binary").first!, "Value").first?.attribute(forName: "Ref")?.stringValue, "0")
    }

    func testKDBX31RejectsStreamProtectedMetaBinaryAndAllowsPluginProtectedBinary() throws {
        let protectedMetaXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>ProtBin</DatabaseName>
        <Binaries><Binary ID="0" Protected="True">\(Data("secret-bin".utf8).base64EncodedString())</Binary></Binaries>
        </Meta><Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Item</Value></String><String><Key>Password</Key><Value Protected="True">pw</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        let badBytes = try KDBX.testingKDBX3Database(rawXML: Data(protectedMetaXML.utf8), password: "secret", innerAlgorithm: .salsa20, compressed: false)
        XCTAssertThrowsError(try KDBX.load(data: badBytes, password: "secret")) { error in
            guard case KDBXError.unsupported = error else {
                return XCTFail("Expected KDBXError.unsupported, got \(error)")
            }
        }

        let pluginProtectedXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>PluginProt</DatabaseName>
        <Plugin><Binaries><Binary ID="0" Protected="True">\(Data("ok".utf8).base64EncodedString())</Binary></Binaries></Plugin>
        </Meta><Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Item</Value></String><String><Key>Password</Key><Value Protected="True">pw</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        let okBytes = try KDBX.testingKDBX3Database(xml: pluginProtectedXML, password: "secret")
        XCTAssertEqual(try KDBX.load(data: okBytes, password: "secret").entries.first?.password, "pw")
    }

    func testKDBX31UpgradeRejectsCanonicalUnicodeFieldEdits() throws {
        let precomposed = "caf\u{00E9}"
        let decomposed = "cafe\u{0301}"
        XCTAssertEqual(precomposed, decomposed)
        XCTAssertFalse(precomposed.utf8.elementsEqual(decomposed.utf8))

        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>\(precomposed)</DatabaseName>
        <CustomData><Item><Key>\(precomposed)</Key><Value>v</Value></Item></CustomData></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Item</Value></String><String><Key>Password</Key><Value Protected="True">\(precomposed)</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        let loaded = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: xml, password: "secret"), password: "secret")

        var editedPassword = loaded
        editedPassword.entries[0].password = decomposed
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedPassword, password: "secret", keyFile: nil, kdf: .fastTest))

        var editedName = loaded
        editedName.name = decomposed
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedName, password: "secret", keyFile: nil, kdf: .fastTest))

        var editedCustomKey = loaded
        editedCustomKey.customData = [decomposed: "v"]
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedCustomKey, password: "secret", keyFile: nil, kdf: .fastTest))
    }

    func testPackFileEnforcesInnerPayloadLimitForCompressedAndUncompressed() throws {
        let xml = Data("<KeePassFile/>".utf8)
        let streamKey = Data(repeating: 1, count: 64)
        let binary = Data(repeating: 0x42, count: 64)
        let exactSize = 9 + (5 + streamKey.count) + (6 + binary.count) + 5 + xml.count
        let fields = [HeaderField(type: 0, payload: Data([0x0d, 0x0a, 0x0d, 0x0a]))]

        for compressed in [false, true] {
            XCTAssertNoThrow(try packFile(
                version: 0x00040000,
                outerCipher: .aes256,
                fields: fields,
                masterSeed: Data(repeating: 2, count: 32),
                transformed: Data(repeating: 3, count: 32),
                iv: Data(repeating: 4, count: 16),
                compressed: compressed,
                xml: xml,
                streamKey: streamKey,
                pieces: [.binary(flags: 0x01, data: binary)],
                innerLimit: exactSize
            ))
            XCTAssertThrowsError(try packFile(
                version: 0x00040000,
                outerCipher: .aes256,
                fields: fields,
                masterSeed: Data(repeating: 2, count: 32),
                transformed: Data(repeating: 3, count: 32),
                iv: Data(repeating: 4, count: 16),
                compressed: compressed,
                xml: xml,
                streamKey: streamKey,
                pieces: [.binary(flags: 0x01, data: binary)],
                innerLimit: exactSize - 1
            )) { error in
                guard case KDBXError.unsupported = error else {
                    return XCTFail("Expected KDBXError.unsupported, got \(error)")
                }
            }
        }
    }

    func testLegacyAttachmentNamesDoNotDecodeCorruptPoolAndOnlyDecodeRequestedIDs() throws {
        let validBytes = Data("good-attachment".utf8)
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>LazyPool</DatabaseName>
        <Binaries>
        <Binary ID="0" Compressed="False">\(validBytes.base64EncodedString())</Binary>
        <Binary ID="1" Compressed="True">\(Data("not-valid-gzip".utf8).base64EncodedString())</Binary>
        </Binaries></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>A</Value></String><Binary><Key>a.bin</Key><Value Ref="0"/></Binary></Entry>
        <Entry><UUID>\(id("33333333-3333-3333-3333-333333333333"))</UUID><String><Key>Title</Key><Value>B</Value></String><Binary><Key>b.bin</Key><Value Ref="1"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let vault = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: xml, password: "secret"), password: "secret")
        let entryA = try XCTUnwrap(vault.entries.first { $0.title == "A" })
        let entryB = try XCTUnwrap(vault.entries.first { $0.title == "B" })
        // Names-only lookup succeeds even when the referenced binary has corrupt gzip.
        XCTAssertEqual(vault.attachmentNames(of: entryB.id), ["b.bin"])
        XCTAssertEqual(vault.attachment(named: "a.bin", of: entryA.id), validBytes)
        XCTAssertNil(vault.attachment(named: "", of: entryA.id))
        XCTAssertEqual(vault.preserve?.metaBinaries(onlyIDs: ["0"]), ["0": validBytes])
        XCTAssertEqual(vault.preserve?.metaBinaries(onlyIDs: []), [:])
    }

    func testKDBX31RejectsProtectedInlineBinaryInLiveAndHistoryEntries() throws {
        let nonUTF8 = Data([0xFF, 0xFE, 0x00, 0x80]).base64EncodedString()
        let liveXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>ProtInline</DatabaseName></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Item</Value></String>
        <Binary><Key>secret.bin</Key><Value Protected="True">\(nonUTF8)</Value></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let liveBytes = try KDBX.testingKDBX3Database(rawXML: Data(liveXML.utf8), password: "secret", innerAlgorithm: .salsa20, compressed: false)
        XCTAssertThrowsError(try KDBX.load(data: liveBytes, password: "secret")) { error in
            guard case KDBXError.unsupported = error else {
                return XCTFail("Expected KDBXError.unsupported, got \(error)")
            }
        }

        let histXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>ProtInlineHist</DatabaseName></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Item</Value></String>
        <History><Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Old</Value></String>
        <Binary><Key>secret.bin</Key><Value Protected="True">\(nonUTF8)</Value></Binary></Entry></History>
        </Entry></Group></Root></KeePassFile>
        """
        let histBytes = try KDBX.testingKDBX3Database(rawXML: Data(histXML.utf8), password: "secret", innerAlgorithm: .salsa20, compressed: false)
        XCTAssertThrowsError(try KDBX.load(data: histBytes, password: "secret")) { error in
            guard case KDBXError.unsupported = error else {
                return XCTFail("Expected KDBXError.unsupported, got \(error)")
            }
        }
    }

    func testStrictBase64RejectsMalformedAttachmentsOnReadAndUpgrade() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>BadB64</DatabaseName>
        <Binaries><Binary ID="5">!!!!</Binary></Binaries></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Item</Value></String>
        <Binary><Key>bad.bin</Key><Value Ref="5"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let loaded = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: xml, password: "secret"), password: "secret")
        XCTAssertNil(loaded.attachment(named: "bad.bin", of: loaded.entries[0].id))
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: loaded, password: "secret", keyFile: nil, kdf: .fastTest)) { error in
            guard case KDBXError.crypto = error else {
                return XCTFail("Expected KDBXError.crypto, got \(error)")
            }
        }
    }

    func testReadHashedBlocksEnforcesLimitAndUpgradeValidatesAndTracksKDF() throws {
        let blockData = Data(repeating: 0x41, count: 128)
        var framed = Data()
        var idx: UInt32 = 0
        withUnsafeBytes(of: &idx) { framed.append(contentsOf: $0) }
        framed.append(Data(SHA256.hash(data: blockData)))
        var size: UInt32 = UInt32(blockData.count)
        withUnsafeBytes(of: &size) { framed.append(contentsOf: $0) }
        framed.append(blockData)
        var termIdx: UInt32 = 1
        withUnsafeBytes(of: &termIdx) { framed.append(contentsOf: $0) }
        framed.append(Data(repeating: 0, count: 32))
        var zero: UInt32 = 0
        withUnsafeBytes(of: &zero) { framed.append(contentsOf: $0) }

        XCTAssertEqual(try readHashedBlocks(framed, limit: 128), blockData)
        XCTAssertThrowsError(try readHashedBlocks(framed, limit: 64)) { error in
            XCTAssertEqual(error as? VaultOpenError, VaultOpenError.unsupported("This file is too large to read."))
        }

        let legacy = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: try sampleKDBX3XML(headerHashPlaceholder: false), password: "secret"), password: "secret")
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: legacy, password: "secret", keyFile: nil, kdf: KDFParameters(kind: .aes(rounds: 0))))
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: legacy, password: "secret", keyFile: nil, kdf: KDFParameters(kind: .argon2id(memoryKiB: 0, iterations: 1, parallelism: 1, version: 0x13))))

        var editedKDF = legacy
        editedKDF.kdf = KDFParameters(kind: .aes(rounds: 999))
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: editedKDF, password: "secret", keyFile: nil, kdf: .fastTest))
    }

    func testKDBX31UpgradeChaCha20TwofishPreservesCipherAndKeyFile() throws {
        let keyFile = Data((0..<32).map { UInt8($0 + 1) })
        for cipher in [KDBXOuterCipher.chacha20, KDBXOuterCipher.twofish] {
            let legacyBytes = try KDBX.testingKDBX3Database(
                xml: try sampleKDBX3XML(headerHashPlaceholder: false),
                password: "secret",
                keyFile: keyFile,
                cipher: cipher
            )
            let legacy = try KDBX.load(data: legacyBytes, password: "secret", keyFile: keyFile)
            let upgradedBytes = try KDBX.upgradeToKDBX4(vault: legacy, password: "secret", keyFile: keyFile, kdf: .fastTest, cipher: nil)
            let upgraded = try KDBX.load(data: upgradedBytes, password: "secret", keyFile: keyFile)
            XCTAssertEqual(upgraded.preserve?.outerCipher, cipher)
            XCTAssertEqual(upgraded.preserve?.headerFields.last(where: { $0.type == 7 })?.payload.count, cipher.ivSize)
            XCTAssertEqual(upgraded.entries.first?.password, "salsa-live-pw")
        }
    }

    func testKDBX31MergeMoveAndRekeyRefusedWithoutSideEffects() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kdbx3-refuse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyURL = dir.appendingPathComponent("Legacy.kdbx")
        let legacyBytes = try KDBX.testingKDBX3Database(xml: try sampleKDBX3XML(headerHashPlaceholder: false), password: "secret")
        try legacyBytes.write(to: legacyURL)
        var legacy = try VaultFile.openRecovering(url: legacyURL, password: "secret", keyFile: nil)

        var kdbx4 = Vault(name: "V4", entries: [], kdf: .fastTest)
        let kdbx4Bytes = try KDBX.save(vault: &kdbx4, password: "secret")
        kdbx4 = try KDBX.load(data: kdbx4Bytes, password: "secret")

        // Merge refused both directions.
        XCTAssertThrowsError(try VaultMerge.merge(legacy, into: kdbx4))
        XCTAssertThrowsError(try VaultMerge.merge(kdbx4, into: legacy))

        // Move refused both directions and on remove (even for an entry without attachments).
        let noAttachXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>NoAttach</DatabaseName></Meta><Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>Plain</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        let plainLegacy = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: noAttachXML, password: "secret"), password: "secret")
        let plainID = plainLegacy.entries[0].id
        XCTAssertThrowsError(try VaultMove.place(plainID, from: plainLegacy, into: kdbx4, keepingHistory: true, now: Date()))
        XCTAssertThrowsError(try VaultMove.remove(plainID, from: plainLegacy, now: Date()))
        var moveItem = VaultEntry()
        moveItem.title = "MoveMe"
        moveItem.username = "u"
        moveItem.password = "p"
        var v4WithItem = Vault(name: "V4Item", entries: [moveItem], kdf: .fastTest)
        let v4ItemBytes = try KDBX.save(vault: &v4WithItem, password: "secret")
        v4WithItem = try KDBX.load(data: v4ItemBytes, password: "secret")
        XCTAssertThrowsError(try VaultMove.place(v4WithItem.entries[0].id, from: v4WithItem, into: plainLegacy, keepingHistory: true, now: Date()))

        // VaultFile.save refuses KDBX 3.1 without creating .before-merge-* backup.
        XCTAssertThrowsError(try VaultFile.save(legacy, to: legacyURL, password: "secret", keyFile: nil, merging: kdbx4))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Legacy.kdbx"])
        XCTAssertEqual(try Data(contentsOf: legacyURL), legacyBytes)

        // VaultFile.rekey refuses KDBX 3.1 without touching disk.
        XCTAssertThrowsError(try VaultFile.rekey(legacyURL, vault: &legacy, password: "new-secret", keyFile: nil, baseline: legacyBytes))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Legacy.kdbx"])
        XCTAssertEqual(try Data(contentsOf: legacyURL), legacyBytes)
    }

    func testStrictBase64CRLFAndHeaderHashAndMultiMemberGzip() throws {
        // 1. CRLF-wrapped base64 attachment in KDBX 3.1 decodes and upgrades losslessly.
        let payload = Data("crlf-wrapped-attachment-payload-bytes".utf8)
        let b64 = payload.base64EncodedString()
        let split = b64.index(b64.startIndex, offsetBy: 12)
        let wrapped = "\(b64[..<split])&#xD;\n\(b64[split...])"
        let crlfXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>CRLF</DatabaseName>
        <Binaries><Binary ID="0" Compressed="False">\(wrapped)</Binary></Binaries></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>CRLFItem</Value></String>
        <Binary><Key>note.txt</Key><Value Ref="0"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let crlfLegacyBytes = try KDBX.testingKDBX3Database(xml: crlfXML, password: "secret")
        let crlfLegacy = try KDBX.load(data: crlfLegacyBytes, password: "secret")
        XCTAssertEqual(crlfLegacy.attachment(named: "note.txt", of: crlfLegacy.entries[0].id), payload)
        let crlfUpgradedBytes = try KDBX.upgradeToKDBX4(vault: crlfLegacy, password: "secret", keyFile: nil, kdf: .fastTest)
        let crlfUpgraded = try KDBX.load(data: crlfUpgradedBytes, password: "secret")
        XCTAssertEqual(crlfUpgraded.attachment(named: "note.txt", of: crlfUpgraded.entries[0].id), payload)

        // 2. <Meta><HeaderHash> rejects non-base64 garbage instead of ignoring unknown characters.
        let badHashDB = try KDBX.testingKDBX3Database(
            xml: try sampleKDBX3XML(headerHashPlaceholder: false),
            password: "secret",
            includeHeaderHash: true,
            headerHashPrefix: "!"
        )
        XCTAssertThrowsError(try KDBX.load(data: badHashDB, password: "secret")) { error in
            guard case KDBXError.crypto = error else {
                return XCTFail("Expected KDBXError.crypto, got \(error)")
            }
        }
        XCTAssertNil(strictBase64Decode("!AAAA"))
        XCTAssertNil(strictBase64Decode("===="))
        XCTAssertNil(strictBase64Decode("QUJD===="))
        XCTAssertNil(strictBase64Decode("YR=="))
        XCTAssertEqual(strictBase64Decode("YQ=="), Data("a".utf8))
        XCTAssertNotNil(strictBase64Decode("AA\r\nAA"))

        // Synthetic empty compressed <Binary ID="0" Compressed="True"/> attachment preserves empty Data() and upgrades cleanly.
        let emptyBinXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>EmptyCompressed</DatabaseName>
        <Binaries><Binary ID="0" Compressed="True"/></Binaries></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>EmptyAtt</Value></String>
        <Binary><Key>empty.txt</Key><Value Ref="0"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let emptyLegacy = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: emptyBinXML, password: "secret"), password: "secret")
        XCTAssertEqual(emptyLegacy.attachmentNames(of: emptyLegacy.entries[0].id), ["empty.txt"])
        XCTAssertEqual(emptyLegacy.attachment(named: "empty.txt", of: emptyLegacy.entries[0].id), Data())
        let emptyUpgraded = try KDBX.load(data: try KDBX.upgradeToKDBX4(vault: emptyLegacy, password: "secret", keyFile: nil, kdf: .fastTest), password: "secret")
        XCTAssertEqual(emptyUpgraded.attachment(named: "empty.txt", of: emptyUpgraded.entries[0].id), Data())

        // 3. Multi-member gzip concatenation, cumulative limit, trailing junk, truncated member, and empty input.
        let member1 = try gzipCompress(Data("Hello".utf8))
        let member2 = try gzipCompress(Data("World".utf8))
        let combined = member1 + member2
        XCTAssertEqual(try gzipDecompress(combined), Data("HelloWorld".utf8))
        XCTAssertThrowsError(try gzipDecompress(combined, limit: 8)) { error in
            XCTAssertEqual(error as? VaultOpenError, VaultOpenError.unsupported("This file is too large to read."))
        }
        XCTAssertThrowsError(try gzipDecompress(member1 + Data([0xDE, 0xAD]))) { error in
            guard case GzipError.failed = error else { return XCTFail("Expected GzipError.failed, got \(error)") }
        }
        XCTAssertThrowsError(try gzipDecompress(member1 + Data([0x1F]))) { error in
            guard case GzipError.failed = error else { return XCTFail("Expected GzipError.failed, got \(error)") }
        }
        XCTAssertThrowsError(try gzipDecompress(Data())) { error in
            guard case GzipError.failed = error else { return XCTFail("Expected GzipError.failed, got \(error)") }
        }

        // KDBX 3.1 attachment containing concatenated gzip members upgrades losslessly to "HelloWorld".
        let multiXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>MultiGzip</DatabaseName>
        <Binaries><Binary ID="0" Compressed="True">\(combined.base64EncodedString())</Binary></Binaries></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>GzipItem</Value></String>
        <Binary><Key>msg.txt</Key><Value Ref="0"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let multiLegacy = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: multiXML, password: "secret"), password: "secret")
        XCTAssertEqual(multiLegacy.attachment(named: "msg.txt", of: multiLegacy.entries[0].id), Data("HelloWorld".utf8))
        let multiUpgraded = try KDBX.load(data: try KDBX.upgradeToKDBX4(vault: multiLegacy, password: "secret", keyFile: nil, kdf: .fastTest), password: "secret")
        XCTAssertEqual(multiUpgraded.attachment(named: "msg.txt", of: multiUpgraded.entries[0].id), Data("HelloWorld".utf8))

        // KDBX 3.1 attachment with trailing non-gzip junk fails upgrade rather than silently truncating.
        let junkXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>JunkGzip</DatabaseName>
        <Binaries><Binary ID="0" Compressed="True">\((member1 + Data([0xDE, 0xAD])).base64EncodedString())</Binary></Binaries></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>JunkItem</Value></String>
        <Binary><Key>msg.txt</Key><Value Ref="0"/></Binary></Entry>
        </Group></Root></KeePassFile>
        """
        let junkLegacy = try KDBX.load(data: try KDBX.testingKDBX3Database(xml: junkXML, password: "secret"), password: "secret")
        XCTAssertThrowsError(try KDBX.upgradeToKDBX4(vault: junkLegacy, password: "secret", keyFile: nil, kdf: .fastTest))
        // F3: KDBX 3.1 rejects malformed protected base64 ("!!!!") and invalid decrypted UTF-8.
        for bad in ["!!!!", Data(repeating: 0xFF, count: 64).base64EncodedString()] {
            let xml = "<KeePassFile><Meta/><Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>R</Name><Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Password</Key><Value Protected=\"True\">\(bad)</Value></String></Entry></Group></Root></KeePassFile>"
            XCTAssertThrowsError(try KDBX.load(data: try KDBX.testingKDBX3Database(rawXML: Data(xml.utf8), password: "secret", innerAlgorithm: .salsa20, compressed: false), password: "secret"))
        }
    }

    func testKDBX4IgnoresLegacyMetaBinariesAndPreventsHijack() throws {
        let legacyPayload = Data("legacy-meta-bytes".utf8)
        let newPayload = Data("new-v4-bytes".utf8)
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>V4Meta</DatabaseName>
        <Binaries><Binary ID="0" Compressed="False">\(legacyPayload.base64EncodedString())</Binary></Binaries></Meta>
        <Root><Group><UUID>\(id("11111111-1111-1111-1111-111111111111"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("22222222-2222-2222-2222-222222222222"))</UUID><String><Key>Title</Key><Value>LegacyRef</Value></String>
        <Binary><Key>legacy.bin</Key><Value Ref="0"/></Binary></Entry>
        <Entry><UUID>\(id("33333333-3333-3333-3333-333333333333"))</UUID><String><Key>Title</Key><Value>Other</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        let bytes = try KDBX.testingDatabase(xml: xml, password: "secret")
        var vault = try KDBX.load(data: bytes, password: "secret")
        let legacyEntryID = try XCTUnwrap(vault.entries.first { $0.title == "LegacyRef" }?.id)
        let otherIndex = try XCTUnwrap(vault.entries.firstIndex { $0.title == "Other" })

        XCTAssertEqual(vault.preserve?.metaBinaries(), [:])
        XCTAssertNil(vault.attachment(named: "legacy.bin", of: legacyEntryID))
        XCTAssertEqual(vault.attachmentNames(of: legacyEntryID), [])

        vault.entries[otherIndex].attachments = [VaultAttachment(name: "new.bin", data: newPayload)]
        let saved = try KDBX.save(vault: &vault, password: "secret")
        let reloaded = try KDBX.load(data: saved, password: "secret")
        XCTAssertEqual(reloaded.preserve?.metaBinaries(), [:])
        let reloadedOtherID = try XCTUnwrap(reloaded.entries.first { $0.title == "Other" }?.id)
        let reloadedLegacyID = try XCTUnwrap(reloaded.entries.first { $0.title == "LegacyRef" }?.id)
        XCTAssertEqual(reloaded.attachment(named: "new.bin", of: reloadedOtherID), newPayload)
        XCTAssertNotEqual(reloaded.attachment(named: "legacy.bin", of: reloadedLegacyID), legacyPayload)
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
