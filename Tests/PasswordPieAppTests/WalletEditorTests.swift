import AppKit
import PasswordPieCore
import SwiftUI
import XCTest
@testable import PasswordPie

@MainActor
final class WalletEditorTests: XCTestCase {
    // Public EIP-155 example, never a real wallet.
    private let example = String(repeating: "46", count: 32)
    private let address = "0x9d8A62f656a8d1615C1294fd71e9CFb3E4855A4F"

    private func create() -> WalletEditorModel {
        let model = WalletEditorModel(entry: nil)
        model.title = "Studio Wallet"
        model.network = "Polygon"
        model.password = "sample password"
        model.confirmation = model.password
        return model
    }

    private func save(_ model: WalletEditorModel, binding: String? = nil, verified: Bool = true) async throws -> VaultEntry {
        var result: VaultEntry?
        await model.submit { entry, password, proof, finish in
            XCTAssertEqual(proof, verified)
            XCTAssertEqual(password, binding)
            result = entry
            finish(nil)
        }?.value
        return try XCTUnwrap(result)
    }

    private func entry(quick: Bool = false, paused: Bool = false) throws -> VaultEntry {
        var entry = VaultEntry(groupPath: ["Test"], tags: "Favorite")
        entry.title = "Studio Wallet"
        let wallet = try CryptoWallet(address: address, network: "Base", paused: paused, quickSign: quick)
        let json = try Web3Keystore.encrypt(privateKey: Data(repeating: 0x46, count: 32), password: "original", address: address)
        wallet.write(into: &entry, keystore: json)
        return entry
    }

    func testGenerateAndSaveOnlyEncryptedKey() async throws {
        let model = create()
        let address = model.address
        XCTAssertTrue(EthereumAddress.isValid(address))
        XCTAssertFalse(model.quickSign)
        let saved = try await save(model)
        let wallet = try CryptoWallet(entry: saved)
        XCTAssertEqual(wallet.address, address)
        XCTAssertEqual(wallet.network, "Polygon")
        XCTAssertEqual(wallet.dailyLimitMicros, 1_000_000_000)
        XCTAssertFalse(wallet.quickSign)
        XCTAssertTrue(saved.password.isEmpty)
        XCTAssertTrue(saved.fields.contains { $0.key == CryptoWallet.keystoreKey && $0.protected })
        var key = try Web3Keystore.decrypt(json: saved.value(for: CryptoWallet.keystoreKey), password: "sample password")
        defer { Secp256k1.wipe(&key) }
        XCTAssertEqual(try Secp256k1.address(privateKey: key), address)
        XCTAssertFalse(model.hasKey)
        XCTAssertEqual(model.password, "")
        XCTAssertEqual(model.confirmation, "")
        XCTAssertFalse(model.canSave)
    }

    func testPasteRejectsBadKeysAndNeverWritesHexOrPasswords() async throws {
        let model = create()
        model.source = .paste
        XCTAssertTrue(model.address.isEmpty)
        for bad in ["0x", "xy", String(repeating: "0", count: 64), String(repeating: "f", count: 64), example + "00"] {
            model.paste(bad)
            XCTAssertFalse(model.canSave)
            XCTAssertFalse(model.hasKey)
        }
        model.paste("0x" + example)
        XCTAssertEqual(model.address, address)
        XCTAssertTrue(model.keyInput.isEmpty)
        XCTAssertTrue(model.canSave)
        let saved = try await save(model)
        XCTAssertFalse(saved.fields.contains { $0.value.contains(example) || $0.value.contains("sample password") })
        XCTAssertEqual(try CryptoWallet(entry: saved).address, address)
        XCTAssertFalse(model.hasKey)
    }

    func testSwitchSourceCancelAndInvalidConfirmation() {
        let model = create()
        model.confirmation = "wrong"
        XCTAssertFalse(model.canSave)
        model.password = "é"
        model.confirmation = "e\u{301}"
        XCTAssertFalse(model.canSave, "Wallet passwords must match as bytes.")
        model.source = .paste
        model.paste(example)
        model.source = .generate
        XCTAssertNotEqual(model.address, address)
        model.source = .paste
        model.paste(example)
        model.paste("bad")
        XCTAssertFalse(model.hasKey)
        XCTAssertTrue(model.address.isEmpty)
        model.clear()
        XCTAssertTrue(model.keyInput.isEmpty)
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertTrue(model.confirmation.isEmpty)
        XCTAssertFalse(model.hasKey)
        model.paste(example)
        XCTAssertFalse(model.hasKey)
    }

    func testBadAmountAndMissingTitleNeverSave() {
        let model = create()
        for amount in ["", "-1", "1e6", "9,00", "1,000.0000001", "1,000.0,0", "18446744073710"] {
            model.limit = amount
            XCTAssertFalse(model.canSave, amount)
        }
        model.limit = "$1,000.000001"
        XCTAssertTrue(model.canSave)
        model.title = "   "
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.submit { _, _, _, _ in XCTFail() })
        model.clear()
    }

    func testEditsPreserveIdentityAndKeystoreButRaiseNeedsProof() async throws {
        let original = try entry()
        let lower = WalletEditorModel(entry: original)
        lower.title = "Renamed"
        lower.network = "Arbitrum"
        lower.limit = "99.000001"
        lower.paste(example)
        XCTAssertFalse(lower.hasKey)
        let saved = try await save(lower, verified: false)
        XCTAssertEqual(saved.title, "Renamed")
        XCTAssertEqual(saved.id, original.id)
        XCTAssertEqual(saved.tags, original.tags)
        XCTAssertEqual(saved.groupPath, original.groupPath)
        XCTAssertEqual(try CryptoWallet(entry: saved).network, "Arbitrum")
        XCTAssertEqual(try CryptoWallet(entry: saved).dailyLimitMicros, 99_000_001)
        XCTAssertEqual(saved.value(for: CryptoWallet.keystoreKey), original.value(for: CryptoWallet.keystoreKey))

        let raise = WalletEditorModel(entry: saved)
        raise.limit = "99.000002"
        XCTAssertTrue(raise.requiresCurrent)
        XCTAssertFalse(raise.canSave)
        raise.currentPassword = "bad"
        await raise.submit { _, _, _, _ in XCTFail() }?.value
        XCTAssertNotNil(raise.error)
        raise.currentPassword = "original"
        let raised = try await save(raise)
        XCTAssertEqual(try CryptoWallet(entry: raised).dailyLimitMicros, 99_000_002)
    }

    func testWrongWalletAndIncompleteWalletFailClosed() async throws {
        let incomplete = WalletEditorModel(entry: VaultEntry())
        XCTAssertFalse(incomplete.canSave)
        XCTAssertNotNil(incomplete.error)
        var changed = try entry()
        changed.setValue("0x0000000000000000000000000000000000000000", for: CryptoWallet.addressKey)
        let model = WalletEditorModel(entry: changed)
        model.limit = "1500"
        model.currentPassword = "original"
        await model.submit { _, _, _, _ in XCTFail() }?.value
        XCTAssertNotNil(model.error)
    }

    func testChangingPasswordRequiresOldAndRevokesQuickSign() async throws {
        let original = try entry(quick: true)
        let model = WalletEditorModel(entry: original)
        model.hasLocalBinding = true
        model.changingPassword = true
        model.password = "replacement"
        model.confirmation = model.password
        XCTAssertFalse(model.canSave)
        model.currentPassword = "wrong"
        await model.submit { _, _, _, _ in XCTFail() }?.value
        XCTAssertNotNil(model.error)
        model.currentPassword = "original"
        let saved = try await save(model)
        XCTAssertFalse(try CryptoWallet(entry: saved).quickSign)
        let json = saved.value(for: CryptoWallet.keystoreKey)
        XCTAssertThrowsError(try Web3Keystore.decrypt(json: json, password: "original"))
        var key = try Web3Keystore.decrypt(json: json, password: "replacement")
        defer { Secp256k1.wipe(&key) }
        XCTAssertEqual(key.ethereumHex, example)
    }

    #if PP_DIRECT
    func testBindingPasswordOnlyForExplicitEnrollment() async throws {
        let model = create()
        model.quickSign = true
        let saved = try await save(model, binding: "sample password")
        XCTAssertTrue(try CryptoWallet(entry: saved).quickSign)
        let remote = WalletEditorModel(entry: saved)
        remote.title = "Another Mac"
        let unchanged = try await save(remote, verified: false)
        XCTAssertTrue(try CryptoWallet(entry: unchanged).quickSign)
        let newMac = WalletEditorModel(entry: saved)
        XCTAssertFalse(newMac.quickSign)
        newMac.quickSign = true
        XCTAssertFalse(newMac.canSave)
        newMac.currentPassword = "wrong"
        await newMac.submit { _, _, _, _ in XCTFail() }?.value
        newMac.currentPassword = "sample password"
        _ = try await save(newMac, binding: "sample password")
        let local = WalletEditorModel(entry: saved)
        local.hasLocalBinding = true
        XCTAssertTrue(local.quickSign)
        local.quickSign = false
        let disabled = try await save(local, verified: false)
        XCTAssertFalse(try CryptoWallet(entry: disabled).quickSign)
    }

    func testPausedCannotEnableQuickSigning() async throws {
        let model = WalletEditorModel(entry: try entry(quick: true, paused: true))
        model.hasLocalBinding = true
        XCTAssertFalse(model.canEnableQuickSign)
        let saved = try await save(model, verified: false)
        let wallet = try CryptoWallet(entry: saved)
        XCTAssertTrue(wallet.paused)
        XCTAssertFalse(wallet.quickSign)
    }

    func testStaleQuickSignEnrollmentDoesNotWriteABinding() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WalletQuickSignStore(folder: folder, backing: UnusedWalletBacking())
        let json = try entry().value(for: CryptoWallet.keystoreKey)
        var checked = false
        do {
            let install = try await store.prepare(address: address, keystore: json, password: "original") {
                checked = true
                return false
            }
            try install()
            XCTFail("Stale enrollment succeeded")
        } catch WalletQuickSignStore.Problem.unavailable {}
        XCTAssertTrue(checked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
    #endif

    func testClosingDuringEncryptionDiscardsTheResultAndRejectsDoubleSubmit() async throws {
        let model = create()
        let pending = try XCTUnwrap(model.submit { _, _, _, _ in XCTFail("Closed editor saved") })
        XCTAssertTrue(model.saving)
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.submit { _, _, _, _ in XCTFail("Submitted twice") })
        model.clear()
        await pending.value
        XCTAssertFalse(model.saving)
        XCTAssertFalse(model.hasKey)
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.error)
        XCTAssertTrue(model.password.isEmpty)
    }

    func testCancelledVerificationCannotAuthorizeAnEdit() async throws {
        let model = WalletEditorModel(entry: try entry())
        model.limit = "2000"
        model.currentPassword = "original"
        let pending = try XCTUnwrap(model.submit { _, _, _, _ in XCTFail("Cancelled edit saved") })
        XCTAssertTrue(model.saving)
        pending.cancel()
        await pending.value
        XCTAssertFalse(model.saving)
        XCTAssertFalse(model.canSave)
        XCTAssertTrue(model.currentPassword.isEmpty)
    }

    func testPendingWritePreventsSecondSaveAndRetriesTheSameWallet() async throws {
        let model = create()
        let address = model.address
        var completion: ((String?) -> Void)?
        var firstID: UUID?
        await model.submit { draft, _, _, finish in
            firstID = draft.id
            completion = finish
        }?.value
        XCTAssertFalse(model.hasKey)
        XCTAssertTrue(model.saving)
        await model.submit { _, _, _, _ in XCTFail() }?.value
        try XCTUnwrap(completion)("Disk full.")
        completion?(nil) // A late duplicate completion must not close the draft.
        XCTAssertEqual(model.error, "Disk full.")
        model.password = "other password"
        model.confirmation = model.password
        await model.submit { _, _, _, _ in XCTFail() }?.value
        model.password = "sample password"
        model.confirmation = model.password
        let saved = try await save(model)
        XCTAssertEqual(saved.id, firstID)
        XCTAssertEqual(try CryptoWallet(entry: saved).address, address)
    }

    func testValidationIssuesAndFieldHighlightsOnSaveAttempt() {
        let model = WalletEditorModel(entry: nil)
        defer { model.clear() }
        XCTAssertFalse(model.canSave)
        XCTAssertTrue(model.canAttemptSave)
        XCTAssertFalse(model.validationRevealed)
        XCTAssertFalse(model.showsInvalid(.title))
        XCTAssertFalse(model.showsInvalid(.password))
        XCTAssertFalse(model.showsInvalid(.confirmation))
        XCTAssertFalse(model.showsInvalid(.limit))
        XCTAssertEqual(model.validationIssues.map(\.message), [
            "Enter a wallet name",
            "Enter and confirm the wallet master password",
        ])
        let initialTooltip = try? XCTUnwrap(model.saveTooltipText)
        XCTAssertTrue(initialTooltip?.contains("Enter a wallet name") == true)
        XCTAssertTrue(initialTooltip?.contains("Enter and confirm the wallet master password") == true)

        XCTAssertNil(model.submit { _, _, _, _ in XCTFail("Incomplete wallet must not save") })
        XCTAssertTrue(model.validationRevealed)
        XCTAssertTrue(model.showsInvalid(.title))
        XCTAssertTrue(model.showsInvalid(.password))
        XCTAssertTrue(model.showsInvalid(.confirmation))
        XCTAssertFalse(model.showsInvalid(.limit))
        XCTAssertEqual(model.firstInvalidField, .title)

        model.title = "Treasury"
        XCTAssertFalse(model.showsInvalid(.title))
        XCTAssertEqual(model.firstInvalidField, .password)

        model.source = .paste
        XCTAssertTrue(model.showsInvalid(.privateKey))
        XCTAssertEqual(model.firstInvalidField, .privateKey)
        XCTAssertTrue(model.saveTooltipText?.contains("Paste a valid 64-digit private key") == true)
        model.paste(example)
        XCTAssertFalse(model.showsInvalid(.privateKey))

        model.confirmation = "typed-first"
        XCTAssertFalse(model.passwordsMismatch)
        XCTAssertTrue(model.showsInvalid(.password))
        XCTAssertFalse(model.showsInvalid(.confirmation))
        XCTAssertEqual(model.validationIssues.map(\.message), ["Enter the wallet master password"])
        model.confirmation = ""

        model.password = "wallet-secret"
        XCTAssertFalse(model.showsInvalid(.password))
        XCTAssertTrue(model.showsInvalid(.confirmation))
        XCTAssertEqual(model.validationIssues.map(\.message), ["Confirm the wallet master password"])

        model.confirmation = "wrong"
        XCTAssertTrue(model.showsInvalid(.password))
        XCTAssertTrue(model.showsInvalid(.confirmation))
        XCTAssertEqual(model.validationIssues.map(\.message), ["Passwords must match"])

        model.confirmation = "wallet-secret"
        XCTAssertFalse(model.showsInvalid(.password))
        XCTAssertFalse(model.showsInvalid(.confirmation))
        XCTAssertTrue(model.canSave)
        XCTAssertNil(model.saveTooltipText)

        model.limit = "   "
        XCTAssertTrue(model.showsInvalid(.limit))
        XCTAssertEqual(model.validationIssues.map(\.message), ["Enter a daily limit"])

        model.limit = "not-a-number"
        XCTAssertTrue(model.showsInvalid(.limit))
        XCTAssertEqual(model.validationIssues.map(\.message), ["Daily limit must be a valid dollar amount"])

        model.limit = "250"
        XCTAssertFalse(model.showsInvalid(.limit))
        XCTAssertTrue(model.canSave)
        XCTAssertTrue(model.validationIssues.isEmpty)
        XCTAssertNil(model.saveTooltipText)
    }

    func testEditModeValidationHighlightsCurrentAndNewPasswords() throws {
        let model = WalletEditorModel(entry: try entry())
        defer { model.clear() }
        XCTAssertTrue(model.canSave)
        XCTAssertTrue(model.canAttemptSave)
        XCTAssertNil(model.saveTooltipText)

        model.limit = "2000"
        XCTAssertTrue(model.requiresCurrent)
        XCTAssertFalse(model.canSave)
        XCTAssertFalse(model.showsInvalid(.currentPassword))
        XCTAssertEqual(model.validationIssues.map(\.message), ["Enter the current wallet master password"])

        XCTAssertNil(model.submit { _, _, _, _ in XCTFail() })
        XCTAssertTrue(model.validationRevealed)
        XCTAssertTrue(model.showsInvalid(.currentPassword))
        XCTAssertEqual(model.firstInvalidField, .currentPassword)

        model.changingPassword = true
        XCTAssertTrue(model.showsInvalid(.password))
        XCTAssertTrue(model.showsInvalid(.confirmation))
        XCTAssertEqual(model.validationIssues.map(\.message), [
            "Enter the current wallet master password",
            "Enter and confirm the new wallet master password",
        ])

        let incomplete = WalletEditorModel(entry: VaultEntry())
        XCTAssertFalse(incomplete.canSave)
        XCTAssertFalse(incomplete.canAttemptSave)
        XCTAssertEqual(incomplete.validationIssues.map(\.message), [
            "This wallet is incomplete or its network isn’t supported.",
        ])
    }

    func testLiveInvalidFormatHighlightsBeforeSaveAttempt() {
        let model = WalletEditorModel(entry: nil)
        defer { model.clear() }
        XCTAssertFalse(model.validationRevealed)
        model.limit = "abc"
        XCTAssertTrue(model.showsInvalid(.limit))
        XCTAssertFalse(model.showsInvalid(.title))

        model.password = "secret"
        model.confirmation = "sec"
        XCTAssertFalse(model.showsInvalid(.password))
        XCTAssertTrue(model.showsInvalid(.confirmation))

        model.source = .paste
        XCTAssertFalse(model.showsInvalid(.privateKey))
        model.paste(String(repeating: "0", count: 64))
        XCTAssertTrue(model.showsInvalid(.privateKey))
    }

    func testEditorFitsAt450InLightAndDark() async throws {
        let new = create()
        let edit = WalletEditorModel(entry: try entry())
        edit.changingPassword = true
        let invalidNew = WalletEditorModel(entry: nil)
        invalidNew.source = .paste
        invalidNew.limit = "bad"
        _ = invalidNew.submit { _, _, _, _ in XCTFail() }
        let invalidEdit = WalletEditorModel(entry: try entry())
        invalidEdit.changingPassword = true
        _ = invalidEdit.submit { _, _, _, _ in XCTFail() }
        defer { new.clear(); edit.clear(); invalidNew.clear(); invalidEdit.clear() }

        let cases: [(WalletEditorModel, Bool, Bool, String)] = [
            (new, false, false, "light"),
            (new, true, false, "dark"),
            (edit, false, false, "change"),
            (invalidNew, false, true, "invalid-light"),
            (invalidNew, true, true, "invalid-dark"),
            (invalidEdit, false, true, "invalid-edit-light"),
        ]
        var sizeWithoutTooltip: CGSize?
        var sizeWithTooltip: CGSize?
        for (model, dark, tooltip, name) in cases {
            let sheet = WalletEditorSheet(model: model, save: { _, _, _, _ in XCTFail() }, cancel: {}, previewSaveTooltip: tooltip)
            let host = NSHostingView(rootView: sheet)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for _ in 0..<4 {
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            XCTAssertEqual(host.bounds.width, 450, accuracy: 0.5)
            XCTAssertGreaterThan(host.bounds.height, 350)
            if name == "invalid-light" {
                sizeWithTooltip = host.bounds.size
                let plainHost = NSHostingView(rootView: WalletEditorSheet(model: model, save: { _, _, _, _ in XCTFail() }, cancel: {}, previewSaveTooltip: false))
                plainHost.appearance = NSAppearance(named: .aqua)
                for _ in 0..<4 {
                    plainHost.setFrameSize(plainHost.fittingSize)
                    plainHost.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds: 25_000_000)
                }
                sizeWithoutTooltip = plainHost.bounds.size
            }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let directory = ProcessInfo.processInfo.environment["PP_TEST_DUMP"] {
                let output = URL(fileURLWithPath: directory).appendingPathComponent("wallet-editor-\(name).png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
            }
        }
        XCTAssertEqual(sizeWithTooltip?.width ?? 0, sizeWithoutTooltip?.width ?? -1, accuracy: 0.5)
        XCTAssertEqual(sizeWithTooltip?.height ?? 0, sizeWithoutTooltip?.height ?? -1, accuracy: 0.5)
    }
}

#if PP_DIRECT
@MainActor
private final class UnusedWalletBacking: WalletBindingBacking {
    func save(_ value: Data, account: String) throws { XCTFail() }
    func load(_ account: String) throws -> Data { XCTFail(); return Data() }
    func delete(_ account: String) throws { XCTFail() }
}
#endif
