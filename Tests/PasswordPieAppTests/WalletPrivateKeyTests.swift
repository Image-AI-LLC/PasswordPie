import AppKit
import PasswordPieCore
import SwiftUI
import XCTest
@testable import PasswordPie

@MainActor
final class WalletPrivateKeyTests: XCTestCase {
    private final class Board: WalletKeyPasteboard {
        var changeCount = 0
        var options: NSPasteboard.ContentsOptions = []
        var item: NSPasteboardItem?
        var writable = true

        func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
            self.options = options
            return clearContents()
        }

        func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
            guard writable, objects.count == 1 else { return false }
            changeCount += 1
            item = objects.first as? NSPasteboardItem
            return item != nil
        }

        func clearContents() -> Int {
            changeCount += 1
            item = nil
            return changeCount
        }
    }

    // Published Web3 v3 test vector. Deliberately enable quick signing and give the database field a different password.
    private let key = "0x7a28b5ba57c53603b0b07b56bba752f7784bf506fa95edc395f5cf6c7514fe9d"
    private let password = "testpassword"
    private let board = Board()
    private let notifications = NotificationCenter()
    private var timers: [(TimeInterval, @MainActor () -> Void)] = []

    private func entry() throws -> VaultEntry {
        var entry = VaultEntry()
        entry.title = "Studio Wallet"
        entry.password = "not-the-wallet-password"
        let wallet = try CryptoWallet(address: "0x008aeeda4d805471df9b2a5b0f38a0c3bcba786b", network: "Polygon", quickSign: true)
        wallet.write(into: &entry, keystore: """
        {"address":"008aeeda4d805471df9b2a5b0f38a0c3bcba786b","version":3,"id":"3198bc9c-6672-5ab3-d995-4942343ae5b6",
         "crypto":{"cipher":"aes-128-ctr","cipherparams":{"iv":"6087dab2f9fdbbfaddc31a909735c1e6"},
         "ciphertext":"5318b4d5bcd28de64ee5559e671353e16f075ecae9f99c7a79a38af5f869aa46",
         "kdf":"pbkdf2","kdfparams":{"c":262144,"dklen":32,"prf":"hmac-sha256",
         "salt":"ae3cd4e7013836a3df6bd7241b12db061dbe2c6785853cce422d148a624ce0bd"},
         "mac":"517ead924a9d0dc3124507e3393d175ce3ff7c1e96529c6c555ce9e51205e9b2"}}
        """)
        return entry
    }

    private func model(_ entry: VaultEntry) -> WalletPrivateKeyModel {
        WalletPrivateKeyModel(entry: entry, pasteboard: board, notifications: notifications) { [unowned self] in
            timers.append(($0, $1))
        }
    }

    func testOnlyWalletPasswordUnlocksAndErrorStaysInline() async throws {
        let wallet = try entry()
        let sheet = model(wallet)
        XCTAssertFalse(sheet.canUnlock)
        XCTAssertNil(sheet.perform(.reveal))
        for action in [WalletPrivateKeyModel.Action.reveal, .copy] {
            sheet.password = wallet.password
            await sheet.perform(action, close: { XCTFail("wrong password must keep the sheet open") })?.value
            XCTAssertTrue(sheet.password.isEmpty)
            XCTAssertNotNil(sheet.problem)
            XCTAssertTrue(sheet.revealedKey == nil)
            XCTAssertFalse(sheet.canUnlock)
            XCTAssertNil(board.item)
            XCTAssertTrue(timers.isEmpty)
        }
    }

    func testRejectsTrashedAndUnprotectedEntriesBeforeDecryption() throws {
        var trashed = try entry()
        trashed.trashed = true
        var unprotected = try entry()
        unprotected.setValue(unprotected.value(for: CryptoWallet.keystoreKey), for: CryptoWallet.keystoreKey, protected: false)
        for entry in [trashed, unprotected] {
            let sheet = model(entry)
            sheet.password = password
            XCTAssertNil(sheet.wallet)
            XCTAssertFalse(sheet.canUnlock)
            XCTAssertNil(sheet.perform(.copy))
            XCTAssertNil(sheet.perform(.reveal))
        }
    }

    func testRevealIsForFifteenSecondsAndCannotAuthorizeCopy() async throws {
        let sheet = model(try entry())
        sheet.password = password
        let task = try XCTUnwrap(sheet.perform(.reveal))
        XCTAssertFalse(sheet.canUnlock)
        XCTAssertTrue(sheet.password.isEmpty)
        await task.value
        XCTAssertNil(sheet.problem)
        XCTAssertTrue(sheet.revealedKey == key)
        XCTAssertEqual(try XCTUnwrap(sheet.revealUntil).timeIntervalSinceNow, 15, accuracy: 1)
        XCTAssertNil(sheet.perform(.copy))
        XCTAssertNil(board.item)
        let timer = try XCTUnwrap(timers.first)
        XCTAssertEqual(timer.0, 15)
        timer.1()
        XCTAssertNil(sheet.revealUntil)
        XCTAssertTrue(sheet.revealedKey == nil)
        XCTAssertFalse(sheet.canUnlock)
    }

    func testResigningKeyClearsAndInvalidatesPendingCryptoAndEarlierExpiry() async throws {
        let sheet = model(try entry())
        sheet.password = password
        sheet.clear()
        XCTAssertTrue(sheet.password.isEmpty)
        for action in [WalletPrivateKeyModel.Action.copy, .reveal] {
            sheet.password = password
            let pending = try XCTUnwrap(sheet.perform(action, close: { XCTFail("cleared while decrypting") }))
            sheet.clear()
            await pending.value
            XCTAssertTrue(sheet.revealedKey == nil)
            XCTAssertNil(board.item)
            XCTAssertTrue(timers.isEmpty)
        }
        sheet.password = password
        await sheet.perform(.reveal)?.value
        let previous = try XCTUnwrap(timers.first)
        sheet.clear()
        XCTAssertTrue(sheet.revealedKey == nil)
        sheet.password = password
        await sheet.perform(.reveal)?.value
        previous.1()
        XCTAssertTrue(sheet.revealedKey == key)
        sheet.clear()
    }

    func testCopyIsMarkedAndExpiresAfterSheetClosesWithoutErasingLaterCopies() async throws {
        for changed in [false, true] {
            var closed = false
            var sheet: WalletPrivateKeyModel? = model(try entry())
            let released = { [weak sheet] in sheet == nil }
            sheet?.password = password
            await sheet?.perform(.copy, close: { closed = true })?.value
            XCTAssertTrue(closed)
            XCTAssertTrue(sheet?.revealedKey == nil)
            XCTAssertEqual(sheet?.password, "")
            sheet?.clear()
            sheet = nil
            XCTAssertTrue(released())
            XCTAssertEqual(board.options, .currentHostOnly)
            let item = try XCTUnwrap(board.item)
            XCTAssertTrue(item.string(forType: .string) == key)
            for marker in ["ConcealedType", "TransientType"] {
                XCTAssertTrue(item.types.contains(NSPasteboard.PasteboardType("org.nspasteboard." + marker)))
            }
            if changed { board.changeCount += 1 }
            let timer = try XCTUnwrap(timers.last)
            XCTAssertEqual(timer.0, 15)
            timer.1()
            XCTAssertEqual(board.item != nil, changed)
        }
    }

    func testMismatchedAddressAndClipboardFailureNeverReveal() async throws {
        var different = try entry()
        different.setValue("0x" + String(repeating: "12", count: 20), for: CryptoWallet.addressKey)
        let wrong = model(different)
        wrong.password = password
        await wrong.perform(.reveal)?.value
        XCTAssertNotNil(wrong.problem)
        XCTAssertTrue(wrong.revealedKey == nil)
        board.writable = false
        let sheet = model(try entry())
        sheet.password = password
        await sheet.perform(.copy, close: { XCTFail("failed copy") })?.value
        XCTAssertNotNil(sheet.problem)
        XCTAssertTrue(sheet.revealedKey == nil)
        XCTAssertNil(board.item)
        XCTAssertTrue(timers.isEmpty)
    }

    func testQuittingBeforeExpiryClearsOnlyOurCopy() async throws {
        for changed in [false, true] {
            let sheet = model(try entry())
            sheet.password = password
            await sheet.perform(.copy)?.value
            XCTAssertNotNil(board.item)
            if changed { board.changeCount += 1 }
            notifications.post(name: NSApplication.willTerminateNotification, object: nil)
            XCTAssertEqual(board.item != nil, changed)
            let count = board.changeCount
            try XCTUnwrap(timers.last).1()
            XCTAssertEqual(board.changeCount, count)
        }
    }

    func testSheetKeepsTheApprovedWidthInLightAndDark() async throws {
        for dark in [false, true] {
            for state in ["prompt", "error", "revealed"] {
                let sheet = model(try entry())
                defer { sheet.clear() }
                sheet.password = state == "error" ? "wrong" : password
                if state != "prompt" { await sheet.perform(.reveal)?.value }
                let host = NSHostingView(rootView: WalletPrivateKeySheet(model: sheet, close: {}))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for _ in 0..<4 {
                    host.setFrameSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(nanoseconds: 25_000_000)
                }
                XCTAssertEqual(host.bounds.width, 440, accuracy: 1)
                XCTAssertGreaterThan(host.bounds.height, 205)
                XCTAssertLessThan(host.bounds.height, 360)
                if state == "prompt", let directory = ProcessInfo.processInfo.environment["PP_TEST_DUMP"] {
                    let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: image)
                    let file = URL(fileURLWithPath: directory).appendingPathComponent("wallet-key-\(state)-\(dark ? "dark" : "light").png")
                    try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
                }
            }
        }
    }
}
