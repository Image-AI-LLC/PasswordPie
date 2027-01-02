#if PP_DIRECT
import AppKit
import SwiftUI
@testable import PasswordPieAgent
@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// Saves agents proposed, with the real session, store and a database file on disk (docs/AGENTS.md, "Saving a secret";
/// docs/UX.md, "Agents save a new secret"). Every value an agent hands over starts with "PLANTED-".
@MainActor
final class AgentSavesTests: XCTestCase {
    private var directory: URL!
    private var socketFolder: URL!
    private var database: URL { directory.appendingPathComponent("agents.kdbx") }
    private let value = "PLANTED-sk_live_new_51f0"
    private let caller = AgentCaller(
        cli: AgentProcess(pid: 200, startTime: 2, path: "/x/passwordpie", name: "passwordpie"),
        chain: [], agent: AgentProcess(pid: 100, startTime: 1, path: "/usr/local/bin/claude", name: "Claude Code"),
        sessionKey: "agent:100:1", cwd: "/tmp/shop", project: "/tmp/shop"
    )

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-saves-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketFolder = URL(fileURLWithPath: "/tmp").appendingPathComponent("pps-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", database.path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(database.path)")
        // The switch is turned on by the test's database, not by the migration (AgentSwitchTests).
        VaultSession.agentDefaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
    }

    override func tearDownWithError() throws {
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        for key in ["touchIDDeclined", "touchIDEnabled", "touchIDUnlockedAt", "touchIDStale"] {
            UserDefaults.standard.removeObject(forKey: "\(key).\(database.path)")
        }
        VaultSession.agentDefaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        VaultSession.agentDefaults.removeObject(forKey: VaultSession.agentHintsKey)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: socketFolder)
    }

    /// Unlocked, with "Agents may use this database" turned on.
    private func unlocked(pasteboard: PasteboardLike? = nil) -> VaultSession {
        let session = VaultSession(pasteboard: pasteboard, writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.setAgentsMayUse(database.path, true)
        return session
    }

    /// A database with Agents/Stripe (a username, a URL, the field API key) and Personal/Bank, Agents shared.
    private func populated() -> VaultSession {
        let session = unlocked()
        var stripe = VaultEntry(groupPath: ["Agents"])
        stripe.title = "Stripe"
        stripe.username = "shop@example.com"
        stripe.url = "https://dashboard.stripe.com"
        stripe.setValue("PLANTED-old-key", for: "API key", protected: true)
        session.saveEditing(stripe)
        var bank = VaultEntry(groupPath: ["Personal"])
        bank.title = "Bank"
        bank.password = "bank-pw"
        session.saveEditing(bank)
        session.setFolderSharedWithAgents(["Agents"], true)
        return session
    }

    func testWalletDetailsAndWindowRouting() async throws {
        let session = unlocked()
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("wallet.sqlite"))
        let service = WalletService(session: session, ledger: ledger)
        defer { withExtendedLifetime(service) {} }
        let windows = WalletWindows(session: session, present: { _ in })
        session.walletWindows = windows
        session.newEntry(.cryptoWallet)
        XCTAssertNil(session.editing)
        let editor = try XCTUnwrap(windows.editor)
        XCTAssertTrue(editor.hasKey)
        windows.close()
        XCTAssertFalse(editor.hasKey)

        var key = Data(repeating: 0x46, count: 32)
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        let wallet = try CryptoWallet(address: address, network: "Polygon")
        var entry = VaultEntry()
        entry.title = "Studio Wallet"
        wallet.write(into: &entry, keystore: try Web3Keystore.encrypt(privateKey: key, password: "owner", address: address))
        session.saveWallet(entry, replacing: nil, in: database.path, bindingPassword: nil) { XCTAssertNil($0) }
        entry = try XCTUnwrap(session.storedEntry(entry.id))
        session.setSharedWithAgents(entry.id, true)
        for (nonce, raw) in [40_000_000, 80_000_000].enumerated() {
            let data = "0xa9059cbb" + String(repeating: "0", count: 24) + String(repeating: "35", count: 20)
                + String(format: "%064x", raw)
            let tx = #"{"chainId":137,"nonce":\#(nonce),"gasPrice":1,"gasLimit":65000,"to":"0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359","data":"\#(data)"}"#
            let request = try DecodedSigningRequest(transaction: Data(tx.utf8))
            let review = ledger.review(wallet: wallet, request: request)
            _ = try ledger.sign(wallet: wallet, request: request, authorized: .walletPassword, reviewed: review, privateKey: key)
        }
        XCTAssertEqual(try ledger.signedToday(address: address), 120_000_000)
        let details = DetailsModel(entry: entry, session: session, done: {})
        XCTAssertEqual(details.wallet?.address, address)
        XCTAssertTrue(details.previous.isEmpty)
        XCTAssertFalse(details.optionHeld)
        for dark in [false, true] {
            let host = NSHostingView(rootView: DetailsView(model: details))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for _ in 0..<6 {
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            XCTAssertEqual(host.bounds.width, 400, accuracy: 0.5)
            XCTAssertTrue((340...500).contains(host.bounds.height), "\(host.bounds)")
            if let directory = ProcessInfo.processInfo.environment["PP_TEST_DUMP"] {
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let file = URL(fileURLWithPath: directory).appendingPathComponent("wallet-details-\(dark ? "dark" : "light").png")
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: file)
            }
        }
        details.edit()
        XCTAssertNil(session.editing)
        XCTAssertEqual(windows.editor?.address, address)
        windows.close()
        windows.reveal(entry.id)
        let model = try XCTUnwrap(windows.privateKey)
        model.password = "owner"
        windows.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: windows.panel))
        XCTAssertTrue(model.password.isEmpty)
        session.lock()
        XCTAssertNil(windows.panel)
        XCTAssertNil(windows.privateKey)
    }

    func testFirstWalletEditRetargetsImportedDatabaseBeforeInstallingBinding() async throws {
        let csv = directory.appendingPathComponent("Imported.csv")
        let source = Data("name,url,username,password\nLogin,https://example.org,ada,fixture\n".utf8)
        try source.write(to: csv)
        // A sibling with the obvious name already exists: use the actual destination, not a guess.
        let occupied = csv.deletingPathExtension().appendingPathExtension("kdbx")
        try Data("untouched".utf8).write(to: occupied)
        let destination = ImportDestination.url(source: csv, pending: nil)
        setenv("PASSWORDPIE_DB", csv.path, 1)
        defer { setenv("PASSWORDPIE_DB", database.path, 1) }
        let session = VaultSession(keyFileMemory: MemoryKeyFileKeychain(), secretStore: MemoryKeyFileKeychain(), writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.unlock()
        let opened = await waitUntil { !session.locked && !session.unlocking }
        XCTAssertTrue(opened)
        XCTAssertEqual(session.databaseURL.path, csv.path)
        let backing = TestWalletKeychain()
        let service = WalletService(session: session, ledger: WalletSigningLedger(url: directory.appendingPathComponent("ledger.sqlite")))
        service.quickSign = WalletQuickSignStore(folder: directory.appendingPathComponent("bindings"), backing: backing)
        let windows = WalletWindows(session: session, present: { _ in })
        session.walletWindows = windows
        windows.edit(nil)
        defer { windows.close() }
        let editor = try XCTUnwrap(windows.editor)
        editor.title = "First edit"
        editor.quickSign = true
        editor.password = "owner"
        editor.confirmation = "owner"
        guard editor.canSave else { return XCTFail("Editor cannot submit the wallet") }
        let problem: String? = await withCheckedContinuation { continuation in
            editor.submit { entry, password, verified, finish in
                XCTAssertNotNil(password)
                session.saveWallet(entry, replacing: nil, in: csv.path, bindingPassword: password, verified: verified,
                                   stillValid: { windows.editor === editor }) { problem in
                    XCTAssertTrue(windows.editor === editor, "Publishing the sibling must not dismiss the pending editor")
                    finish(problem)
                    continuation.resume(returning: problem)
                }
            }
        }
        XCTAssertNil(problem)
        XCTAssertEqual(session.databaseURL.path, destination.path)
        let saved = try KDBX.load(data: Data(contentsOf: destination), password: "pw")
        let wallet = try XCTUnwrap(saved.entries.first(where: CryptoWallet.isWallet))
        XCTAssertEqual(session.listPaths[wallet.id], destination.path)
        XCTAssertTrue(try CryptoWallet(entry: wallet).quickSign)
        XCTAssertEqual(backing.writes, 1)
        XCTAssertTrue(service.store?.available(address: editor.address, keystore: wallet.value(for: CryptoWallet.keystoreKey)) == true)
        XCTAssertEqual(try Data(contentsOf: csv), source)
        XCTAssertEqual(try Data(contentsOf: occupied), Data("untouched".utf8))
    }

    func testWalletCanBeFirstItemInANewDatabase() async throws {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("ledger.sqlite"))
        let service = WalletService(session: session, ledger: ledger)
        defer { withExtendedLifetime(service) {} }
        let editor = WalletEditorModel(entry: nil)
        editor.title = "First"
        editor.password = "owner"
        editor.confirmation = "owner"
        await editor.submit { entry, password, verified, finish in
            session.saveWallet(entry, replacing: nil, in: self.database.path, bindingPassword: password, verified: verified, then: finish)
        }?.value
        XCTAssertNil(editor.error)
        let entry = try XCTUnwrap(try onDisk().entries.first)
        XCTAssertEqual(try CryptoWallet(entry: entry).address, editor.address)
        XCTAssertEqual(try ledger.signedToday(address: editor.address), 0)
    }

    func testWalletBindingAndLifecycle() async throws {
        let session = unlocked()
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("wallet.sqlite"))
        let service = WalletService(session: session, ledger: ledger)
        let backing = TestWalletKeychain()
        let store = WalletQuickSignStore(folder: directory.appendingPathComponent("bindings"), backing: backing)
        service.quickSign = store
        var key = try Secp256k1.generatePrivateKey()
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        let password = "wallet-password-only"
        var json = try Web3Keystore.encrypt(privateKey: key, password: password, address: address)
        var wallet = try CryptoWallet(address: address, network: "Polygon", quickSign: true)
        var entry = VaultEntry()
        entry.title = "Studio"
        wallet.write(into: &entry, keystore: json)
        do {
            let install = try await store.prepare(address: address, keystore: json, password: "wrong")
            try install()
            XCTFail("Incorrect password accepted")
        } catch {}
        XCTAssertTrue(backing.values.isEmpty)
        func save(_ original: VaultEntry?, password: String? = nil) async throws {
            let result: String? = await withCheckedContinuation { continuation in
                session.saveWallet(entry, replacing: original, in: database.path, bindingPassword: password) { continuation.resume(returning: $0) }
            }
            XCTAssertNil(result)
            entry = try XCTUnwrap(session.storedEntry(entry.id))
        }
        try await save(nil, password: password)
        XCTAssertEqual(try ledger.signedToday(address: address), 0)
        XCTAssertTrue(store.available(address: address, keystore: json))
        XCTAssertFalse(store.available(address: address, keystore: json + " "))
        XCTAssertFalse(store.available(address: "0x" + String(repeating: "00", count: 20), keystore: json))
        XCTAssertEqual(backing.reads, 0)
        XCTAssertNotEqual(backing.values.first?.value, key)
        XCTAssertNotEqual(backing.values.first?.value, Data(password.utf8))
        var opened = try store.privateKey(address: address, keystore: json)
        defer { Secp256k1.wipe(&opened) }
        XCTAssertEqual(opened, key)
        let old = entry
        session.setWalletPaused(true, entry: entry, password: "") { XCTAssertNil($0) }
        XCTAssertTrue(backing.values.isEmpty)
        entry = try XCTUnwrap(session.storedEntry(entry.id))
        XCTAssertTrue(try CryptoWallet(entry: entry).paused)
        session.saveWallet(old, replacing: old, in: database.path, bindingPassword: password) { XCTAssertNotNil($0) }
        try FileManager.default.removeItem(at: ledger.url)
        await session.setWalletPaused(false, entry: entry, password: "bad") { XCTAssertNotNil($0) }?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.url.path))
        XCTAssertTrue(try CryptoWallet(entry: XCTUnwrap(session.storedEntry(entry.id))).paused)
        await session.setWalletPaused(false, entry: entry, password: password) { XCTAssertNil($0) }?.value
        XCTAssertEqual(try ledger.signedToday(address: address), 0)
        entry = try XCTUnwrap(session.storedEntry(entry.id))
        XCTAssertFalse(try CryptoWallet(entry: entry).paused)
        XCTAssertFalse(try CryptoWallet(entry: entry).quickSign)
        XCTAssertTrue(backing.values.isEmpty)
        for action in ["disable", "change", "delete"] {
            let original = entry
            wallet.quickSign = true
            wallet.write(into: &entry, keystore: json)
            try await save(original, password: action == "delete" ? "changed" : password)
            XCTAssertEqual(backing.values.count, 1)
            let enabled = entry
            if action == "change" { json = try Web3Keystore.changePassword(json: json, oldPassword: password, newPassword: "changed") }
            wallet.quickSign = false
            wallet.write(into: &entry, keystore: json)
            if action == "delete" {
                session.trashWallet(enabled) { XCTAssertTrue($0) }
                XCTAssertNil(session.storedEntry(entry.id))
            } else {
                try await save(enabled)
            }
            XCTAssertTrue(backing.values.isEmpty)
        }
        XCTAssertEqual(try ledger.signedToday(address: address), 0)
    }

    func testWalletServiceInlineRetryNeverReadsQuickKeyForEscalations() async throws {
        let session = unlocked()
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("ledger.sqlite"))
        let service = WalletService(session: session, ledger: ledger)
        let backing = TestWalletKeychain()
        service.quickSign = WalletQuickSignStore(folder: directory.appendingPathComponent("bindings"), backing: backing)
        let confirmation = Reasons()
        service.makeConfirmation = { confirmation }
        let editor = WalletEditorModel(entry: nil)
        editor.title = "Studio"
        editor.network = "Polygon"
        editor.quickSign = true
        editor.password = "owner"
        editor.confirmation = "owner"
        var id: UUID?
        await withCheckedContinuation { (saved: CheckedContinuation<Void, Never>) in
            editor.submit { entry, password, verified, finished in
                id = entry.id
                session.saveWallet(entry, replacing: nil, in: self.database.path, bindingPassword: password, verified: verified) {
                    finished($0)
                    saved.resume()
                }
            }
        }
        let walletID = try XCTUnwrap(id)
        session.setSharedWithAgents(walletID, true)
        let (broker, _) = broker(session, answer: .deny)
        broker.wallets = service
        var decisions: [WalletPolicyDecision] = []
        service.approver = WalletSignApprovalWindow { model in
            decisions.append(model.prompt.decision)
            Task { @MainActor in
                if !model.touchID {
                    model.password = "pw" // The database password must not approve a signature.
                    await model.sign()?.value
                    XCTAssertNotNil(model.error)
                    XCTAssertTrue(model.password.isEmpty)
                    model.password = "owner"
                }
                await model.sign()?.value
                XCTAssertTrue(model.password.isEmpty)
                model.deny() // Never leave the continuation hanging on a failed assertion.
            }
            return {}
        }
        func tx(_ nonce: Int, selector: String = "a9059cbb", recipient: String = "35",
                amount: Int = 250, gasPrice: Int = 1) -> String {
            let data = "0x" + selector + String(repeating: "0", count: 24) + String(repeating: recipient, count: 20)
                + String(format: "%064x", amount * 1_000_000)
            return #"{"chainId":137,"nonce":\#(nonce),"gasPrice":\#(gasPrice),"gasLimit":65000,"to":"0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359","data":"\#(data)"}"#
        }
        let cases: [(String?, WalletPolicyDecision)] = [
            (tx(9), .touchID),
            (tx(10, selector: "095ea7b3"), .walletPassword(reasons: [.approval])),
            (tx(9, recipient: "36"), .walletPassword(reasons: [.nonceConflict])),
            (tx(11, gasPrice: 200_000_000_000_000), .walletPassword(reasons: [.gasCap])),
            (tx(12, amount: 300), .walletPassword(reasons: [.overLimit(today: 750_000_000, amount: 300_000_000, limit: 1_000_000_000)])),
            (nil, .walletPassword(reasons: [.typedData]))
        ]
        for (transaction, expected) in cases {
            var request = AgentRequest(type: .walletSign, id: 1)
            request.walletRef = AgentReference.id(walletID)
            request.transaction = transaction
            if transaction == nil {
                request.typedData = #"{"types":{"Order":[{"name":"price","type":"uint256"}]},"domain":{"chainId":137},"primaryType":"Order","message":{"price":7}}"#
            }
            let answer = await broker.handle(request, from: caller)
            XCTAssertNil(answer.errorCode)
            let result = try XCTUnwrap(answer.walletSignature)
            let signature = try XCTUnwrap(Data(ethereumHex: result.signature))
            XCTAssertEqual(signature.count, 65)
            if transaction == nil {
                guard signature.count == 65, [27, 28].contains(signature[64]) else { return XCTFail("Expected typed-data v") }
                XCTAssertNil(result.signedTransaction)
                var canonical = signature
                canonical[64] -= 27
                XCTAssertEqual(try Secp256k1.recoverAddress(digest: XCTUnwrap(Data(ethereumHex: result.digest)), signature: canonical), result.address)
            } else {
                XCTAssertTrue([0, 1].contains(try XCTUnwrap(signature.last)))
                XCTAssertNotNil(result.signedTransaction)
            }
            XCTAssertEqual(decisions.last, expected)
            XCTAssertEqual(backing.reads, 1)
            XCTAssertEqual(confirmation.asked.count, 1)
        }
        XCTAssertEqual(decisions.count, cases.count)
        XCTAssertEqual(try ledger.log(address: editor.address).count, cases.count)
    }

    private func syncedWallet(_ session: VaultSession) throws -> (VaultEntry, AgentRequest) {
        var key = Data(repeating: 0x46, count: 32)
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        var entry = VaultEntry()
        entry.title = "Synced"
        let wallet = try CryptoWallet(address: address, network: "Ethereum")
        wallet.write(into: &entry, keystore: try Web3Keystore.encrypt(privateKey: key, password: "owner", address: address))
        entry.setValue(address.lowercased(), for: CryptoWallet.addressKey)
        // Simulate a wallet imported without local setup, outside the generic login editor.
        session.changeDatabase(at: session.databaseURL.path) { $0.entries.append(entry); return true }
        var request = AgentRequest(type: .walletSign, id: 1)
        request.walletRef = AgentReference.id(entry.id)
        request.transaction = #"{"chainId":1,"nonce":9,"gasPrice":"20000000000","gasLimit":21000,"to":"0x3535353535353535353535353535353535353535","value":1}"#
        request.wait = 0
        return (try XCTUnwrap(session.storedEntry(entry.id)), request)
    }

    func testWalletKeyboardAndReturnCopyValidateAndChecksumAddresses() async throws {
        let board = FakePasteboard(), session = unlocked(pasteboard: board)
        let (entry, _) = try syncedWallet(session)
        let address = try CryptoWallet(entry: entry).address
        let target = CopyTarget.custom(CryptoWallet.addressKey)
        XCTAssertNotEqual(address, entry.value(for: CryptoWallet.addressKey))
        XCTAssertEqual(session.value(of: target, in: entry), address)
        XCTAssertEqual(session.runCopyShortcut(.copyPrimary, of: entry.id), .copied)
        let details = DetailsModel(entry: entry, session: session, done: {})
        details.activateFocused()
        let copied = await waitUntil { board.writes.count == 2 }
        XCTAssertTrue(copied)
        XCTAssertEqual(board.writes, [address, address])

        var mixed = entry
        mixed.username = "login field"
        mixed.password = "not a login"
        XCTAssertEqual(quickAccessPrimaryCopy(mixed), target)
        XCTAssertNil(quickAccessLargeTypeText(of: mixed))
        session.changeEntry(entry.id) { current in
            current.setValue("invalid address", for: CryptoWallet.addressKey)
            return true
        }
        let invalid = try XCTUnwrap(session.storedEntry(entry.id))
        XCTAssertNil(session.value(of: target, in: invalid))
        session.copy(target, of: entry.id)
        XCTAssertEqual(session.runCopyShortcut(.copyPrimary, of: entry.id), .nothingToCopy)
        var incomplete = entry
        incomplete.setValue("", for: CryptoWallet.keystoreKey, protected: true)
        XCTAssertNil(session.value(of: target, in: incomplete))
        XCTAssertEqual(board.writes, [address, address])
    }

    func testWalletCopyUsesTheDisplayedChecksumRatherThanTheStoredCase() throws {
        let board = FakePasteboard(), session = unlocked(pasteboard: board)
        let (entry, _) = try syncedWallet(session)
        let model = DetailsModel(entry: entry, session: session, done: {})
        let shown = try XCTUnwrap(model.wallet?.address)
        XCTAssertNotEqual(shown, entry.value(for: CryptoWallet.addressKey))
        let details = WalletDetails(model: model, session: session)
        details.copyAddress()
        XCTAssertEqual(board.writes, [shown])
        session.lock()
        details.copyAddress()
        XCTAssertEqual(board.writes, [shown])
    }

    func testConcurrentOnDiskRenameCannotSilentlyRejectResume() async throws {
        let session = unlocked()
        let (entry, _) = try syncedWallet(session)
        let service = WalletService(session: session, ledger: WalletSigningLedger(url: directory.appendingPathComponent("local.sqlite")))
        defer { withExtendedLifetime(service) {} }
        session.setWalletPaused(true, entry: entry, password: "") { XCTAssertNil($0) }
        let paused = try XCTUnwrap(session.storedEntry(entry.id))
        var peer = try onDisk()
        peer.entries[0].title = "Renamed elsewhere"
        try KDBX.save(vault: &peer, password: "pw").write(to: database, options: .atomic)
        var problem: String?
        await session.setWalletPaused(false, entry: paused, password: "owner") { problem = $0 }?.value
        XCTAssertTrue(problem?.contains("conflict") == true)
        XCTAssertTrue(try CryptoWallet(entry: XCTUnwrap(session.storedEntry(entry.id))).paused)
        XCTAssertTrue(try CryptoWallet(entry: XCTUnwrap(onDisk().entries.first)).paused)
    }

    func testConcurrentOnDiskWalletRestrictionReportsConflictWithoutInstallingBinding() async throws {
        let session = unlocked()
        let (entry, _) = try syncedWallet(session)
        let service = WalletService(session: session, ledger: WalletSigningLedger(url: directory.appendingPathComponent("local.sqlite")))
        let backing = TestWalletKeychain()
        service.quickSign = WalletQuickSignStore(folder: directory.appendingPathComponent("bindings"), backing: backing)
        let windows = WalletWindows(session: session, present: { _ in })
        session.walletWindows = windows
        windows.edit(entry)
        defer { windows.close() }
        let editor = try XCTUnwrap(windows.editor)
        editor.quickSign = true
        editor.currentPassword = "owner"

        var peer = try onDisk()
        var wallet = try CryptoWallet(entry: entry)
        wallet.paused = true
        wallet.dailyLimitMicros = 50_000_000
        wallet.write(into: &peer.entries[0], keystore: "rotated")
        try KDBX.save(vault: &peer, password: "pw").write(to: database, options: .atomic)

        let problem: String? = await withCheckedContinuation { continuation in
            editor.submit { draft, password, verified, finish in
                session.saveWallet(draft, replacing: entry, in: self.database.path, bindingPassword: password, verified: verified) {
                    finish($0)
                    continuation.resume(returning: $0)
                }
            }
        }
        XCTAssertTrue(problem?.contains("conflict") == true)
        XCTAssertTrue(windows.editor === editor)
        XCTAssertEqual(editor.error, problem)
        XCTAssertEqual(backing.writes, 0)
        let stored = try XCTUnwrap(session.storedEntry(entry.id))
        XCTAssertEqual(try CryptoWallet(entry: stored), wallet)
        XCTAssertEqual(stored.value(for: CryptoWallet.keystoreKey), "rotated")
        XCTAssertTrue(service.beginChange(wallet.address))
        service.endChange(wallet.address)
    }

    func testWalletSharingEnrollsWithoutQuickSignAndReadOrSignNeverRecreatesLedger() async throws {
        let session = unlocked()
        let (entry, request) = try syncedWallet(session)
        let wallet = try CryptoWallet(entry: entry)
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("local/ledger.sqlite"))
        let service = WalletService(session: session, ledger: ledger)
        let (broker, _) = broker(session, answer: .deny)
        broker.wallets = service
        let ui = WalletTestApprover()
        service.approver = ui
        ui.answer = .walletPassword
        ui.password = "owner"
        XCTAssertFalse(wallet.quickSign)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.url.path))
        session.setSharedWithAgents(entry.id, true) { XCTAssertTrue($0) }
        XCTAssertEqual(try ledger.signedToday(address: wallet.address), 0)
        let item = try XCTUnwrap(service.sharedWallets().first)
        let lowercase = entry.value(for: CryptoWallet.addressKey)
        XCTAssertNotEqual(lowercase, wallet.address)
        XCTAssertTrue(service.beginChange(lowercase))
        XCTAssertFalse(service.beginChange(wallet.address))
        XCTAssertEqual(service.summary(for: item)?.signingPaused, true)
        let blocked = await broker.handle(request, from: caller)
        XCTAssertEqual(blocked.errorCode, .signingPaused)
        service.endChange(wallet.address)
        XCTAssertEqual(service.summary(for: item)?.signingPaused, false)
        let signed = await broker.handle(request, from: caller)
        XCTAssertEqual(signed.walletSignature?.address, wallet.address)
        XCTAssertEqual(try ledger.log(address: wallet.address).count, 1)
        try FileManager.default.removeItem(at: ledger.url)
        ui.last = nil
        var read = AgentRequest(type: .walletRead, id: 2)
        read.walletRef = request.walletRef
        read.walletAction = .address
        let result = await broker.handle(read, from: caller)
        XCTAssertEqual(result.wallet?.address, wallet.address)
        XCTAssertNil(result.wallet?.signedTodayUsd)
        let missing = await broker.handle(request, from: caller)
        XCTAssertEqual(missing.errorCode, .appUnavailable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.url.path))
        try Data(repeating: 0x46, count: 512).write(to: ledger.url)
        for _ in 0..<4 {
            let corrupt = await broker.handle(request, from: caller)
            XCTAssertEqual(corrupt.errorCode, .appUnavailable)
            XCTAssertNotNil(corrupt.detail)
        }
        XCTAssertNil(ui.last)
        session.setSharedWithAgents(entry.id, false) { XCTAssertTrue($0) }
        session.setSharedWithAgents(entry.id, true) { XCTAssertFalse($0) }
        XCTAssertFalse(session.isSharedWithAgents(entry.id))
        try FileManager.default.removeItem(at: ledger.url)
        let editor = WalletEditorModel(entry: entry)
        editor.limit = "1001"
        editor.currentPassword = "owner"
        await editor.submit { amended, password, verified, done in
            XCTAssertTrue(verified)
            XCTAssertNil(password)
            session.saveWallet(amended, replacing: entry, in: self.database.path, bindingPassword: password, verified: verified, then: done)
        }?.value
        XCTAssertNil(editor.error)
        XCTAssertEqual(try ledger.signedToday(address: wallet.address), 0)
    }

    func testWalletDuplicateUUIDInOneDatabaseNeverResolvesByTitleOrID() async throws {
        let session = unlocked()
        let (entry, request) = try syncedWallet(session)
        let service = WalletService(session: session, ledger: WalletSigningLedger(url: directory.appendingPathComponent("ledger")))
        session.setSharedWithAgents(entry.id, true)
        var other = entry
        other.title = "Different"
        other.setValue("different-key", for: CryptoWallet.keystoreKey, protected: true)
        session.openedFiles[0].vault.entries.append(other)
        session.publishCatalog()
        let (broker, _) = broker(session, answer: .deny)
        broker.wallets = service
        let ui = WalletTestApprover()
        service.approver = ui
        let items = service.sharedWallets()
        XCTAssertEqual(items.count, 2)
        for item in items { XCTAssertNil(session.sharedWalletEntry(item)) }
        for ref in ["pp://Different", "pp://Synced", AgentReference.id(entry.id)] {
            var sign = request
            sign.walletRef = ref
            let answer = await broker.handle(sign, from: caller)
            XCTAssertEqual(answer.errorCode, .duplicate, ref)
        }
        XCTAssertNil(ui.last)
    }

    /// The first prompt stays open while another request is approved for the same wallet.
    /// Both use the wallet password; even that stronger authorization is specific to one review.
    func testWalletConcurrentPasswordApprovalsReconfirmOverLimitSpend() async throws {
        try await concurrentApprovals(conflict: false)
    }

    func testWalletConcurrentPasswordApprovalsCanDenyNewNonceConflict() async throws {
        try await concurrentApprovals(conflict: true)
    }

    private func concurrentApprovals(conflict: Bool) async throws {
        let session = unlocked()
        let (entry, template) = try syncedWallet(session)
        let wallet = try CryptoWallet(entry: entry)
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent(UUID().uuidString))
        let service = WalletService(session: session, ledger: ledger)
        session.setSharedWithAgents(entry.id, true)
        let (first, _) = broker(session, answer: .deny)
        let (other, _) = broker(session, answer: .deny)
        first.wallets = service
        other.wallets = service
        func payment(_ nonce: Int) -> String {
            let data = "0xa9059cbb" + String(repeating: "0", count: 24) + String(repeating: "35", count: 20)
                + String(format: "%064x", 600_000_000)
            return #"{"chainId":137,"nonce":\#(nonce),"gasPrice":1,"gasLimit":65000,"to":"0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359","data":"\#(data)"}"#
        }
        var original = template, concurrent = template
        if conflict {
            concurrent.transaction = template.transaction?.replacingOccurrences(of: #""value":1"#, with: #""value":2"#)
        } else {
            original.transaction = payment(1)
            concurrent.transaction = payment(2)
        }
        let caller = self.caller
        var seen = [WalletApproval]()
        var decryptions = 0
        let open = service.openKey
        service.openKey = { json, password, address in
            decryptions += 1
            return try await open(json, password, address)
        }
        service.approver = WalletSignApprovalWindow { model in
            seen.append(model.prompt)
            let index = seen.count
            Task { @MainActor in
                XCTAssertTrue(model.password.isEmpty)
                XCTAssertFalse(model.canSign)
                if index == 1 {
                    let result = await other.handle(concurrent, from: caller)
                    XCTAssertNotNil(result.walletSignature)
                } else if index == 3 {
                    XCTAssertEqual(try? ledger.log(address: wallet.address).count, 1)
                    XCTAssertTrue(model.prompt.needsReconfirmation)
                    let expired = await seen[0].verifyPassword("owner")
                    XCTAssertFalse(expired, "A previous panel cannot authorize a renewed review")
                    if conflict { model.deny(); return }
                } else if index > 3 {
                    XCTFail("Repeated an unchanged review")
                    model.deny()
                    return
                }
                model.password = "owner"
                await model.sign()?.value
                model.deny()
            }
            return {}
        }
        let result = await first.handle(original, from: caller)
        guard seen.count == 3 else { return XCTFail("Expected two initial approvals and one renewed approval") }
        XCTAssertFalse(seen[0].needsReconfirmation)
        XCTAssertEqual(seen[0].id, seen[2].id)
        XCTAssertEqual(seen[0].signedToday, 0)
        XCTAssertEqual(seen[1].signedToday, 0)
        XCTAssertEqual(seen[2].signedToday, conflict ? 0 : 600_000_000)
        let risk: WalletRisk = conflict ? .nonceConflict : .overLimit(today: 600_000_000, amount: 600_000_000, limit: 1_000_000_000)
        guard case .walletPassword(let warnings) = seen[2].decision else { return XCTFail() }
        XCTAssertTrue(warnings.contains(risk))
        XCTAssertEqual(decryptions, conflict ? 2 : 3)
        XCTAssertEqual(result.errorCode, conflict ? .denied : nil)
        XCTAssertEqual(result.walletSignature?.signedTodayUsd, conflict ? nil : "1200")
        XCTAssertEqual(try ledger.log(address: wallet.address).count, conflict ? 1 : 2)
        service.approver = nil
        session.lock()
    }

    func testWalletLockDuringPasswordVerificationDiscardsTheResult() async throws {
        let session = unlocked()
        let (entry, request) = try syncedWallet(session)
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("ledger"))
        let service = WalletService(session: session, ledger: ledger)
        session.setSharedWithAgents(entry.id, true)
        let (broker, _) = broker(session, answer: .deny)
        broker.wallets = service
        var verification: Task<Void, Never>?
        var closed = false
        service.approver = WalletSignApprovalWindow { model in
            model.password = "owner"
            verification = model.sign()
            return { closed = true }
        }
        let open = service.openKey
        service.openKey = { json, password, address in
            session.lock()
            XCTAssertTrue(closed)
            return try await open(json, password, address)
        }
        let answer = await broker.handle(request, from: caller)
        let task = try XCTUnwrap(verification)
        await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertEqual(answer.errorCode, .locked)
        XCTAssertNil(answer.walletSignature)
        XCTAssertEqual(try ledger.log(address: CryptoWallet(entry: entry).address), [])
    }

    func testWalletSingleDecryptionIsDiscardedIfLedgerFailsBeforeSigning() async throws {
        let session = unlocked()
        let (entry, request) = try syncedWallet(session)
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("ledger"))
        let service = WalletService(session: session, ledger: ledger)
        session.setSharedWithAgents(entry.id, true)
        let (broker, _) = broker(session, answer: .deny)
        broker.wallets = service
        let ui = WalletTestApprover()
        service.approver = ui
        ui.answer = .walletPassword
        ui.password = "owner"
        var checks = 0
        let open = service.openKey
        service.openKey = { json, password, address in
            checks += 1
            let key = try await open(json, password, address)
            if checks == 2 { try FileManager.default.removeItem(at: ledger.url) }
            return key
        }
        let signed = await broker.handle(request, from: caller)
        XCTAssertNotNil(signed.walletSignature)
        XCTAssertEqual(checks, 1)
        let unavailable = await broker.handle(request, from: caller)
        XCTAssertEqual(unavailable.errorCode, .appUnavailable)
        XCTAssertNil(unavailable.walletSignature)
        XCTAssertEqual(checks, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledger.url.path))
    }

    func testWalletQuickSigningRequiresLocalBindingAndOwnerConfirmationEveryTime() async throws {
        let session = unlocked()
        let binding = TestQuickSign()
        var key = try binding.privateKey(address: "", keystore: "")
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        let wallet = try CryptoWallet(address: address, network: "Polygon", dailyLimitMicros: 500_000_000, quickSign: true)
        var entry = VaultEntry(groupPath: ["Agents"])
        entry.title = "Studio"
        wallet.write(into: &entry, keystore: "bound")
        session.changeDatabase(at: session.databaseURL.path) { $0.entries.append(entry); return true }
        let (broker, _) = broker(session, answer: .allow([0]))
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("ledger.sqlite"))
        let service = WalletService(session: session, ledger: ledger)
        session.setSharedWithAgents(entry.id, true)
        let ui = WalletTestApprover()
        let confirmation = Reasons()
        service.approver = ui
        service.makeConfirmation = { confirmation }
        broker.wallets = service
        var request = AgentRequest(type: .walletSign, id: 1)
        request.walletRef = "pp://Agents/Studio"
        request.transaction = #"{"chainId":137,"nonce":9,"gasPrice":1,"gasLimit":65000,"to":"0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359","data":"0xa9059cbb0000000000000000000000003535353535353535353535353535353535353535000000000000000000000000000000000000000000000000000000000ee6b280"}"#
        ui.answer = .touchID
        var answer = await broker.handle(request, from: caller)
        XCTAssertEqual(answer.errorCode, .appUnavailable)
        XCTAssertEqual(ui.last?.decision, .walletPassword(reasons: [.quickSignDisabled]))
        XCTAssertTrue(confirmation.asked.isEmpty)
        service.quickSign = binding
        for total in ["250", "500"] {
            answer = await broker.handle(request, from: caller)
            XCTAssertEqual(ui.last?.decision, .touchID)
            XCTAssertEqual(answer.walletSignature?.signedTodayUsd, total)
        }
        answer = await broker.handle(request, from: caller)
        XCTAssertNil(answer.walletSignature)
        XCTAssertEqual(ui.last?.decision, .walletPassword(reasons: [.overLimit(today: 500_000_000, amount: 250_000_000, limit: 500_000_000)]))
        XCTAssertEqual(confirmation.asked.count, 2)
        XCTAssertEqual(try ledger.log(address: address).count, 2)
    }

    func testWalletIsExplicitOnlyAndTheSignedAnswerContainsNoSecrets() async throws {
        let session = unlocked()
        var key = Data(repeating: 0x46, count: 32)
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        let encrypted = try Web3Keystore.encrypt(privateKey: key, password: "wallet-only", address: address)
        let wallet = try CryptoWallet(address: address, network: "Ethereum", quickSign: true)
        var entry = VaultEntry(groupPath: ["Agents"])
        entry.title = "Studio"
        entry.password = "PLANTED-WALLET-PASSWORD"
        entry.setValue("Seed Phrase", for: "Mnemonic", protected: true)
        wallet.write(into: &entry, keystore: encrypted)
        session.changeDatabase(at: session.databaseURL.path) { $0.entries.append(entry); return true }
        session.setFolderSharedWithAgents(["Agents"], true)
        let (broker, _) = broker(session, answer: .allow([0]))
        let ledger = WalletSigningLedger(url: directory.appendingPathComponent("ledger.sqlite"))
        try ledger.enroll(address: address)
        let service = WalletService(session: session, ledger: ledger)
        let ui = WalletTestApprover()
        service.approver = ui
        broker.wallets = service
        XCTAssertEqual(service.sharedWallets().count, 1, "wallets in agent-enabled databases default to visible")
        session.setWalletHiddenFromAgents(entry.id, true) { XCTAssertTrue($0) }
        XCTAssertTrue(service.sharedWallets().isEmpty)
        session.setWalletHiddenFromAgents(entry.id, false) { XCTAssertTrue($0) }
        let item = try XCTUnwrap(service.sharedWallets().first)
        XCTAssertTrue(item.isWallet)
        XCTAssertFalse(item.has(.password))
        XCTAssertFalse(item.listed(covered: true).covered)
        XCTAssertEqual(DetailsModel.detailFields(of: entry).map(\.value), [address, "Ethereum"])
        XCTAssertEqual(session.value(of: .custom(CryptoWallet.addressKey), in: entry), address)
        for target in [CopyTarget.password, .custom("Mnemonic"), .custom(CryptoWallet.keystoreKey)] {
            XCTAssertNil(session.value(of: target, in: entry))
        }
        session.edit(entry.id)
        XCTAssertNil(session.editing)
        XCTAssertTrue(session.agentSharedItems().isEmpty)
        XCTAssertNil(session.agentEntry(item))
        XCTAssertNil(session.agentSecret(item, field: .password))
        XCTAssertNil(session.agentSecret(item, field: .custom(CryptoWallet.keystoreKey)))
        XCTAssertTrue(VaultSession.agentFieldNames(entry).isEmpty)
        XCTAssertNil(session.agentSharedFolder(of: entry.id))
        for ref in [AgentReference.id(entry.id), "pp://Agents/Studio/password", "pp://Agents/Studio/PasswordPie.Wallet.Keystore"] {
            let saved = await save(ref, Data(value.utf8), with: broker)
            XCTAssertNotNil(saved.errorCode)
        }
        XCTAssertEqual(try onDisk().entries.count, 1)
        XCTAssertEqual(try onDisk().entries.first?.value(for: CryptoWallet.keystoreKey), encrypted)
        var request = AgentRequest(type: .walletSign, id: 10)
        request.walletRef = AgentReference.id(entry.id)
        request.transaction = #"{"chainId":1,"nonce":9,"gasPrice":"20000000000","gasLimit":21000,"to":"0x3535353535353535353535353535353535353535","value":1000000000000000000}"#
        request.reason = "Agent claims zero"
        request.wait = 0
        ui.answer = .touchID
        var answer = await broker.handle(request, from: caller)
        XCTAssertEqual(answer.errorCode, .appUnavailable)
        XCTAssertEqual(ui.last?.request.nativeValueWei, "1000000000000000000")
        let expired = await ui.last!.verifyPassword("wallet-only")
        XCTAssertFalse(expired, "Expired prompts cannot check passwords")
        XCTAssertEqual(ui.last?.decision, .walletPassword(reasons: [.nativeTransfer]))
        XCTAssertEqual(try ledger.log(address: address), [])
        ui.answer = .walletPassword // Returning the decision without a verified key must fail.
        answer = await broker.handle(request, from: caller)
        XCTAssertEqual(answer.errorCode, .appUnavailable)
        ui.password = "wallet-only"
        answer = await broker.handle(request, from: caller)
        let signed = try XCTUnwrap(answer.walletSignature)
        XCTAssertEqual(signed.digest, "0xdaf5a779ae972f972197303d7b574746c7ef83eadac0f2791ad23db92e4c8e53")
        XCTAssertNotNil(signed.signedTransaction)
        XCTAssertEqual(try Secp256k1.recoverAddress(digest: XCTUnwrap(Data(ethereumHex: signed.digest)),
                                                   signature: XCTUnwrap(Data(ethereumHex: signed.signature))), address)
        let raw = String(decoding: AgentCoding.encode(answer), as: UTF8.self)
        for secret in [key.ethereumHex, "keystore", "wallet-only", "PLANTED", "Mnemonic", "Seed Phrase"] {
            XCTAssertFalse(raw.contains(secret))
        }
        XCTAssertEqual(try ledger.log(address: address).map(\.status), ["signed"])
        ui.onApproval = {
            session.setWalletPaused(true, entry: session.storedEntry(entry.id)!, password: "") { XCTAssertNil($0) }
            XCTAssertTrue(ui.withdrawn)
        }
        answer = await broker.handle(request, from: caller)
        XCTAssertTrue(ui.withdrawn)
        XCTAssertNil(answer.walletSignature)
        XCTAssertEqual(try ledger.log(address: address).count, 1)
        XCTAssertEqual(answer.errorCode, .signingPaused)
        await session.setWalletPaused(false, entry: try XCTUnwrap(session.storedEntry(entry.id)), password: "wallet-only") { XCTAssertNil($0) }?.value
        ui.withdrawn = false
        ui.onApproval = { session.lock() }
        answer = await broker.handle(request, from: caller)
        XCTAssertEqual(answer.errorCode, .locked)
        XCTAssertTrue(session.locked)
        XCTAssertTrue(ui.withdrawn)
        let afterLock = await ui.last!.verifyPassword("wallet-only")
        XCTAssertFalse(afterLock)
        XCTAssertNil(answer.walletSignature)
        XCTAssertEqual(try ledger.log(address: address).count, 1)
    }

    /// The file as it is on disk now.
    private func onDisk() throws -> Vault {
        try KDBX.load(data: try Data(contentsOf: database), password: "pw", keyFile: nil)
    }

    private func broker(_ session: VaultSession, answer: AgentApprovalDecision) -> (VaultBroker, AgentSaves) {
        let broker = VaultBroker(vault: session, approver: Answers(answer), grants: NoAgentGrants(), activity: Lines()) { true }
        let saves = AgentSaves(session: session)
        broker.saves = saves
        broker.mac = "this-mac"
        return (broker, saves)
    }

    private func save(_ ref: String, _ bytes: Data, with broker: VaultBroker) async -> AgentResponse {
        var request = AgentRequest(type: .save, id: 1)
        request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        request.setSaved(bytes)
        request.wait = 0
        return await broker.handle(request, from: caller)
    }

    // MARK: Saving in the window

    func testANewItemIsWrittenSharedAndTheProposalKeepsNoValue() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .allow([0]))
        let answer = await save("pp://Agents/Cloudflare/API token", Data(value.utf8), with: broker)
        XCTAssertEqual(answer.save?.outcome, .saved, answer.detail ?? "")
        let file = try onDisk()
        let made = try XCTUnwrap(file.entries.first { $0.title == "Cloudflare" })
        XCTAssertEqual(made.groupPath, ["Agents"])
        XCTAssertEqual(made.value(for: "API token"), value)
        XCTAssertEqual(made.fields.first { $0.key == "API token" }?.protected, true, "a saved field is protected")
        XCTAssertTrue(AgentSharing(customData: file.customData).covers(made))
        XCTAssertEqual(AgentSharing(customData: file.customData).items, [], "its folder shares it: no share of its own")
        XCTAssertEqual(answer.save?.ref, AgentReference.id(made.id, field: .custom("API token")))
        let kept = AgentProposals(customData: file.customData).all
        XCTAssertEqual(kept.map(\.state), [.saved])
        XCTAssertEqual(kept.first?.savedItem, made.id)
        XCTAssertFalse(file.customData.values.joined().contains(value), "the saved proposal holds no value")
        XCTAssertEqual(kept.first?.savedInWindow, true)
    }

    func testANewItemOutsideASharedFolderIsSharedOnItsOwn() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .allow([0]))
        let answer = await save("pp://Tools/Deploy/token", Data(value.utf8), with: broker)
        XCTAssertEqual(answer.save?.outcome, .saved)
        let file = try onDisk()
        let made = try XCTUnwrap(file.entries.first { $0.title == "Deploy" })
        XCTAssertEqual(made.groupPath, ["Tools"], "the folder is made")
        XCTAssertEqual(AgentSharing(customData: file.customData).items, [made.id])
        XCTAssertNotNil(session.agentSharedItems().first { $0.id == made.id }, "the agent can ask for it, with the usual approval")
    }

    /// A change keeps the value before in the item's history, and leaves everything else of the item as it was.
    func testAChangeKeepsTheOldValueInTheHistory() async throws {
        let session = populated()
        let before = try XCTUnwrap(try onDisk().entries.first { $0.title == "Stripe" })
        let (broker, _) = broker(session, answer: .allow([0]))
        let answer = await save("pp://Agents/Stripe/API key", Data(value.utf8), with: broker)
        XCTAssertEqual(answer.save?.change, .changed)
        let file = try onDisk()
        let stripe = try XCTUnwrap(file.entries.first { $0.id == before.id })
        XCTAssertEqual(stripe.value(for: "API key"), value)
        XCTAssertEqual(stripe.title, "Stripe")
        XCTAssertEqual(stripe.username, "shop@example.com")
        XCTAssertEqual(stripe.url, "https://dashboard.stripe.com")
        XCTAssertEqual(stripe.groupPath, ["Agents"])
        let versions = file.versions(of: stripe.id)
        XCTAssertEqual(versions.last?.fields.first { $0.key == "API key" }?.value, "PLANTED-old-key", "the old value is in the history")
        XCTAssertEqual(file.entries.count, 2, "nothing made, nothing removed")
    }

    func testAChangedPasswordIsAlsoAPreviousPassword() async throws {
        let session = populated()
        session.setSharedWithAgents(try XCTUnwrap(session.entries.first { $0.title == "Bank" }).id, true)
        let (broker, _) = broker(session, answer: .allow([0]))
        let answer = await save("pp://Personal/Bank", Data("PLANTED-bank-new".utf8), with: broker)
        XCTAssertEqual(answer.save?.change, .changed)
        let bank = try XCTUnwrap(try onDisk().entries.first { $0.title == "Bank" })
        XCTAssertEqual(bank.password, "PLANTED-bank-new")
        XCTAssertEqual(PreviousPasswords.items(of: bank, now: Date()).map(\.value), ["bank-pw"], "listed among the previous passwords")
    }

    func testAnAttachedFileIsSavedAsItsBytes() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .allow([0]))
        let key = Data([0x30, 0x82, 0x01, 0xFF, 0x00, 0x0A])
        let answer = await save("pp://Agents/Stripe/attachment/key.der", key, with: broker)
        XCTAssertEqual(answer.save?.change, .newField)
        let file = try onDisk()
        let stripe = try XCTUnwrap(file.entries.first { $0.title == "Stripe" })
        XCTAssertEqual(file.attachment(named: "key.der", of: stripe.id), key)
        XCTAssertEqual(stripe.value(for: "API key"), "PLANTED-old-key", "the fields stay")
    }

    // MARK: Waiting, and the list

    /// Decide Later keeps the proposal in the file: it is there after a restart, and saving it from the list writes the
    /// item and drops the value.
    func testAWaitingProposalOutlivesARestartAndIsSavedFromTheList() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .later)
        let answer = await save("pp://Agents/Night/token", Data(value.utf8), with: broker)
        XCTAssertEqual(answer.save?.outcome, .pending)
        let id = try XCTUnwrap(answer.save?.proposal)
        XCTAssertTrue(try onDisk().customData[AgentProposals.customDataKey]?.contains(id) ?? false, "kept in the file")
        XCTAssertNil(try onDisk().entries.first { $0.title == "Night" }, "not an item yet")
        session.lock()

        let restarted = VaultSession(writes: .inline)
        restarted.restore()
        restarted.passwordDraft = "pw"
        restarted.unlock()
        for _ in 0..<500 where restarted.agentVaultLocked { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(restarted.agentVaultLocked)
        let suite = "agent-saves-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = AgentAccess(
            session: restarted, defaults: defaults, socketPath: socketFolder.appendingPathComponent("a.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"), approver: AgentApprovalController(show: { _ in {} }),
            confirmation: Confirmation(true), mac: "this-mac", linkFolder: directory.appendingPathComponent("bin")
        )
        access.setEnabled(true)
        defer { access.stop() }
        access.refreshSaves()
        XCTAssertEqual(access.waitingSaves.map(\.id), [id])
        guard !access.waitingSaves.isEmpty else { return }
        XCTAssertEqual(access.macText(access.waitingSaves[0]), "on this Mac")
        XCTAssertEqual(restarted.agentSavePreview(access.waitingSaves[0], in: restarted.agentDatabasePath), .success(.newItem))
        await access.saveProposal(access.waitingSaves[0])
        XCTAssertTrue(access.waitingSaves.isEmpty)
        let file = try onDisk()
        XCTAssertEqual(file.entries.first { $0.title == "Night" }?.value(for: "token"), value)
        XCTAssertFalse(file.customData.values.joined().contains(value))
        let line = try XCTUnwrap(access.activity.first)
        XCTAssertEqual(line.outcome, .savedFromList)
        XCTAssertEqual(line.agent, "Claude Code")
        let log = try String(contentsOf: directory.appendingPathComponent("activity.jsonl"), encoding: .utf8)
        XCTAssertFalse(log.contains("PLANTED"), "no value in Activity")
    }

    func testSavingFromTheListNeedsTheOwnersConfirmation() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .later)
        _ = await save("pp://Agents/Night/token", Data(value.utf8), with: broker)
        let suite = "agent-saves-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = AgentAccess(
            session: session, defaults: defaults, socketPath: socketFolder.appendingPathComponent("b.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"), approver: AgentApprovalController(show: { _ in {} }),
            confirmation: Confirmation(false), mac: "this-mac", linkFolder: directory.appendingPathComponent("bin")
        )
        access.setEnabled(true)
        defer { access.stop() }
        access.refreshSaves()
        await access.saveProposal(try XCTUnwrap(access.waitingSaves.first))
        XCTAssertEqual(access.waitingSaves.count, 1, "not confirmed: still waiting")
        XCTAssertNil(try onDisk().entries.first { $0.title == "Night" })
        await access.rejectProposal(access.waitingSaves[0])
        XCTAssertTrue(access.waitingSaves.isEmpty)
        XCTAssertEqual(AgentProposals(customData: try onDisk().customData).all.map(\.state), [.rejected])
        XCTAssertFalse(try onDisk().customData.values.joined().contains(value))
    }

    /// An item unshared while its change waited is not written; the list says why.
    func testAChangeToAnItemNoLongerSharedIsNotWritten() async throws {
        let session = populated()
        let (broker, saves) = broker(session, answer: .later)
        let answer = await save("pp://Agents/Stripe/API key", Data(value.utf8), with: broker)
        let id = try XCTUnwrap(answer.save?.proposal)
        session.setFolderSharedWithAgents(["Agents"], false)
        let proposal = try XCTUnwrap(saves.proposals?.first)
        guard case .failure? = session.agentSavePreview(proposal, in: session.agentDatabasePath) else { return XCTFail("the list should say it cannot be saved") }
        let result = await broker.saveProposal(id)
        guard case .failed = result else { return XCTFail("\(result)") }
        XCTAssertEqual(try onDisk().entries.first { $0.title == "Stripe" }?.value(for: "API key"), "PLANTED-old-key")
        XCTAssertEqual(saves.proposals?.first?.state, .pending, "it still waits, for Reject")
    }

    /// An item renamed and moved while its change waited: the list shows where the save writes now, and that is where it goes.
    func testAChangeToAnItemMovedWhileItWaitedShowsTheNewPlace() async throws {
        let session = populated()
        let (broker, saves) = broker(session, answer: .later)
        let answer = await save("pp://Agents/Stripe/API key", Data(value.utf8), with: broker)
        let id = try XCTUnwrap(answer.save?.proposal)
        var stripe = try XCTUnwrap(session.entries.first { $0.title == "Stripe" })
        stripe.title = "Stripe (test mode)"
        stripe.groupPath = ["Agents", "Archive"]
        session.saveEditing(stripe)
        let proposal = try XCTUnwrap(saves.proposals?.first)
        let shown = session.agentSavePlaced(proposal, in: session.agentDatabasePath)
        XCTAssertEqual(shown.title, "Stripe (test mode)")
        XCTAssertEqual(shown.folder, ["Agents", "Archive"])
        guard case .saved(let item, _) = await broker.saveProposal(id) else { return XCTFail("not saved") }
        let written = try XCTUnwrap(try onDisk().entries.first { $0.id == item })
        XCTAssertEqual(written.title, shown.title)
        XCTAssertEqual(written.groupPath, shown.folder)
        XCTAssertEqual(written.value(for: "API key"), value)
    }

    /// Two waiting proposals for one new place: the second one saved changes the item the first made.
    func testTheSecondProposalForANewPlaceChangesTheItemTheFirstMade() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .later)
        let first = await save("pp://Agents/Twice/token", Data("PLANTED-one".utf8), with: broker)
        let second = await save("pp://Agents/Twice/token", Data("PLANTED-two".utf8), with: broker)
        guard case .saved(_, .newItem) = await broker.saveProposal(try XCTUnwrap(first.save?.proposal)) else { return XCTFail("first") }
        guard case .saved(_, .changed) = await broker.saveProposal(try XCTUnwrap(second.save?.proposal)) else { return XCTFail("second") }
        let file = try onDisk()
        let items = file.entries.filter { $0.title == "Twice" }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.value(for: "token"), "PLANTED-two")
    }

    // MARK: Saved in the window: one write

    private func proposal(_ id: String, agent: String = "a", title: String = "P", item: UUID? = nil, field: AgentField = .password, created: Date = Date()) -> AgentProposal {
        AgentProposal(
            id: id, created: created, mac: "this-mac", agent: agent, agentName: "Claude Code", signature: "s", project: "/p", reason: nil, via: nil,
            item: item, folder: ["Agents"], title: title, field: field, change: item == nil ? .newItem : .changed, value: Data(value.utf8)
        )
    }

    func testSaveNowMakesASharedItemAndKeepsTheRecordAsSavedInOneWrite() async throws {
        let session = populated()
        let (_, saves) = broker(session, answer: .later)
        let result = await saves.saveNow(proposal("0000AAAA", title: "Fresh", field: .custom("token")), in: nil)
        guard case .saved(let item, .newItem) = result else { return XCTFail("\(result)") }
        let file = try onDisk()
        let made = try XCTUnwrap(file.entries.first { $0.id == item })
        XCTAssertEqual(made.value(for: "token"), value)
        XCTAssertTrue(AgentSharing(customData: file.customData).covers(made))
        let kept = AgentProposals(customData: file.customData).all
        XCTAssertEqual(kept.map(\.id), ["0000AAAA"])
        XCTAssertEqual(kept.first?.state, .saved)
        XCTAssertEqual(kept.first?.savedInWindow, true)
        XCTAssertEqual(kept.first?.savedItem, item)
        XCTAssertFalse(file.customData.values.joined().contains(value), "no value kept beside the item")
    }

    func testSaveNowOfAChangeKeepsTheOldValueInTheHistory() async throws {
        let session = populated()
        let stripe = try XCTUnwrap(try onDisk().entries.first { $0.title == "Stripe" })
        let (_, saves) = broker(session, answer: .later)
        let result = await saves.saveNow(proposal("0000BBBB", title: "Stripe", item: stripe.id, field: .custom("API key")), in: nil)
        guard case .saved(_, .changed) = result else { return XCTFail("\(result)") }
        let file = try onDisk()
        XCTAssertEqual(file.entries.first { $0.id == stripe.id }?.value(for: "API key"), value)
        XCTAssertEqual(file.versions(of: stripe.id).last?.fields.first { $0.key == "API key" }?.value, "PLANTED-old-key")
    }

    func testSaveNowThatFailsWritesNothingAtAll() async throws {
        let session = populated()
        let stripe = try XCTUnwrap(try onDisk().entries.first { $0.title == "Stripe" })
        session.setFolderSharedWithAgents(["Agents"], false)
        let before = try Data(contentsOf: database)
        let (_, saves) = broker(session, answer: .later)
        let result = await saves.saveNow(proposal("0000CCCC", title: "Stripe", item: stripe.id, field: .custom("API key")), in: nil)
        guard case .failed(let why) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(why, "The item is no longer in this database, or no longer visible to agents.")
        XCTAssertEqual(try Data(contentsOf: database), before, "the file is as it was")
        XCTAssertNil(AgentProposals(customData: try onDisk().customData).all.first, "no record either")
        XCTAssertNil(session.agentCustomData?[AgentProposals.customDataKey], "nor in memory")
    }

    // MARK: Limits, in the write

    /// The store counts in the write itself, which sees every proposal kept before it: requests that all passed the
    /// broker's count while a write was under way still leave at most twenty waiting.
    func testTheStoreKeepsAtMostTwentyWaiting() async throws {
        let session = populated()
        let (_, saves) = broker(session, answer: .later)
        for index in 0..<AgentProposals.maxPending {
            let kept = await saves.propose(proposal(String(format: "%08x", index), agent: "agent\(index)", title: "P\(index)"), in: nil)
            XCTAssertEqual(kept, .kept)
        }
        let over = await saves.propose(proposal("ffffffff", agent: "new", title: "Over"), in: nil)
        XCTAssertEqual(over, .full)
        XCTAssertEqual(AgentProposals(customData: try onDisk().customData).pending(now: Date()).count, AgentProposals.maxPending)
    }

    func testTheStoreKeepsAtMostFivePerAgentAndFivePerHour() async throws {
        let session = populated()
        let (_, saves) = broker(session, answer: .later)
        var now = Date()
        saves.clock = { now }
        for index in 0..<AgentProposals.maxPendingPerAgent {
            let kept = await saves.propose(proposal(String(format: "a%07x", index), agent: "claude", title: "C\(index)", created: now), in: nil)
            XCTAssertEqual(kept, .kept)
        }
        let sixth = await saves.propose(proposal("a0000099", agent: "claude", title: "C9", created: now), in: nil)
        XCTAssertEqual(sixth, .agentFull)
        let other = await saves.propose(proposal("b0000001", agent: "codex", title: "X", created: now), in: nil)
        XCTAssertEqual(other, .kept, "another agent")
        let rejected = await saves.rejectAll()
        XCTAssertEqual(rejected?.count, 6)
        let tooFast = await saves.propose(proposal("a0000098", agent: "claude", title: "C8", created: now), in: nil)
        XCTAssertEqual(tooFast, .tooFast, "rejected since, they still count for the hour")
        now += AgentProposals.rateWindow + 1
        let later = await saves.propose(proposal("a0000097", agent: "claude", title: "C7", created: now), in: nil)
        XCTAssertEqual(later, .kept)
        XCTAssertNil(AgentProposals(customData: try onDisk().customData).all.first { $0.id == "a0000099" || $0.id == "a0000098" })
    }

    /// The output of a command the owner approved is kept whatever the limits say, decided in the write itself, and the
    /// mark goes into the file.
    func testTheStoreKeepsAnApprovedCommandsOutputBeyondTheLimits() async throws {
        let session = populated()
        let (_, saves) = broker(session, answer: .later)
        for index in 0..<AgentProposals.maxPendingPerAgent {
            _ = await saves.propose(proposal(String(format: "a%07x", index), agent: "claude", title: "C\(index)"), in: nil)
        }
        for index in 0..<(AgentProposals.maxPending - AgentProposals.maxPendingPerAgent) {
            _ = await saves.propose(proposal(String(format: "b%07x", index), agent: "agent\(index)", title: "O\(index)"), in: nil)
        }
        let plain = await saves.propose(proposal("c0000001", agent: "claude", title: "Plain"), in: nil)
        XCTAssertEqual(plain, .agentFull)
        var output = proposal("c0000002", agent: "claude", title: "Output")
        output.approvedCommand = true
        let kept = await saves.propose(output, in: nil)
        XCTAssertEqual(kept, .kept)
        let file = AgentProposals(customData: try onDisk().customData)
        XCTAssertEqual(file.pending(now: Date()).count, AgentProposals.maxPending + 1)
        XCTAssertEqual(file.all.first { $0.id == "c0000002" }?.approvedCommand, true)
        XCTAssertNil(file.all.first { $0.id == "c0000001" })
    }

    // MARK: Reject All

    func testRejectAllIsOneWriteAndDropsEveryValue() async throws {
        let session = populated()
        let (_, saves) = broker(session, answer: .later)
        for index in 0..<3 { _ = await saves.propose(proposal(String(format: "c%07x", index), agent: "agent\(index)", title: "R\(index)"), in: nil) }
        var elsewhere = proposal("d0000001", agent: "other", title: "Elsewhere")
        elsewhere.mac = "another-mac"
        _ = await saves.propose(elsewhere, in: nil)
        XCTAssertTrue(try onDisk().customData.values.joined().contains(Data(value.utf8).base64EncodedString()))
        var writes = 0
        saves.onChange = { writes += 1 }
        let rejected = await saves.rejectAll()
        XCTAssertEqual(rejected?.count, 4, "those made on another Mac too")
        XCTAssertEqual(rejected?.allSatisfy { $0.state == .pending }, true, "as they were, for Activity")
        XCTAssertEqual(writes, 1, "one write")
        let file = try onDisk()
        XCTAssertEqual(AgentProposals(customData: file.customData).all.map(\.state), [.rejected, .rejected, .rejected, .rejected])
        XCTAssertFalse(file.customData.values.joined().contains(Data(value.utf8).base64EncodedString()), "every value is gone from the file")
        let none = await saves.rejectAll()
        XCTAssertEqual(none, [])
        XCTAssertEqual(writes, 1, "nothing waits: nothing written")
    }

    func testRejectAllInThePaneAsksOnceAndWritesOneLineEach() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .later)
        _ = await save("pp://Agents/One/token", Data(value.utf8), with: broker)
        _ = await save("pp://Agents/Two/token", Data(value.utf8), with: broker)
        let suite = "agent-saves-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = AgentAccess(
            session: session, defaults: defaults, socketPath: socketFolder.appendingPathComponent("c.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"), approver: AgentApprovalController(show: { _ in {} }),
            confirmation: Confirmation(false), mac: "this-mac", linkFolder: directory.appendingPathComponent("bin")
        )
        access.setEnabled(true)
        defer { access.stop() }
        access.refreshSaves()
        XCTAssertEqual(access.waitingSaves.count, 2)
        XCTAssertEqual(AgentAccess.rejectAllQuestion(2), "Reject all 2 waiting saves?")
        XCTAssertEqual(AgentAccess.rejectAllWarning, "Their values are dropped and cannot be brought back.")
        await access.rejectAllProposals()
        XCTAssertTrue(access.waitingSaves.isEmpty, "no Touch ID, as for a single Reject")
        XCTAssertNil(access.rejectAllProblem)
        XCTAssertEqual(access.activity.prefix(2).map(\.outcome), [.rejected, .rejected])
        XCTAssertEqual(AgentProposals(customData: try onDisk().customData).all.map(\.state), [.rejected, .rejected])
    }

    /// "Could not write" under Reject All is about the Reject All just pressed: a single Save or Reject, or a change in the
    /// waiting saves, takes it away.
    func testTheRejectAllProblemGoesWithTheNextAnswerOrChange() async throws {
        let session = populated()
        let (broker, _) = broker(session, answer: .later)
        for name in ["One", "Two", "Three"] { _ = await save("pp://Agents/\(name)/token", Data(value.utf8), with: broker) }
        let suite = "agent-saves-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = AgentAccess(
            session: session, defaults: defaults, socketPath: socketFolder.appendingPathComponent("c.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"), approver: AgentApprovalController(show: { _ in {} }),
            confirmation: Confirmation(true), mac: "this-mac", linkFolder: directory.appendingPathComponent("bin")
        )
        access.setEnabled(true)
        defer { access.stop() }
        access.refreshSaves()
        XCTAssertEqual(access.waitingSaves.count, 3)
        let real = try XCTUnwrap(access.broker.saves)
        // Nothing can be written, so the waiting saves stay as they are: only the answer itself clears the problem.
        access.broker.saves = NoWrites(real)
        defer { access.broker.saves = real }
        func failRejectAll() async {
            await access.rejectAllProposals()
            XCTAssertEqual(access.rejectAllProblem, "PasswordPie could not write the database.")
        }
        await failRejectAll()
        await access.rejectProposal(access.waitingSaves[0])
        XCTAssertEqual(access.waitingSaves.count, 3)
        XCTAssertNotNil(access.saveProblems[access.waitingSaves[0].id])
        XCTAssertNil(access.rejectAllProblem, "a single Reject")
        await failRejectAll()
        await access.saveProposal(access.waitingSaves[1])
        XCTAssertEqual(access.waitingSaves.count, 3)
        XCTAssertNil(access.rejectAllProblem, "a single Save")
        await failRejectAll()
        _ = await save("pp://Agents/Four/token", Data(value.utf8), with: broker)
        access.refreshSaves()
        XCTAssertEqual(access.waitingSaves.count, 4)
        XCTAssertNil(access.rejectAllProblem, "the waiting saves changed")
    }

    // MARK: A Mac nobody sits at

    func testTheBrokerKnowsWhenTheMacKeepsTheDatabaseUnlocked() throws {
        let session = populated()
        let suite = "agent-saves-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = AgentAccess(
            session: session, defaults: defaults, socketPath: socketFolder.appendingPathComponent("d.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"), approver: AgentApprovalController(show: { _ in {} }),
            confirmation: Confirmation(true), mac: "this-mac", linkFolder: directory.appendingPathComponent("bin")
        )
        access.setEnabled(true)
        defer { access.stop() }
        XCTAssertFalse(access.broker.isUnattended())
        session.agentKeepUnlocked = true
        XCTAssertEqual(session.keepsAgentDatabaseUnlocked, true, "the agents database alone is open")
        XCTAssertTrue(access.broker.isUnattended())
        session.agentKeepUnlocked = false
        XCTAssertFalse(access.broker.isUnattended())
    }

    // MARK: The window

    private func savePrompt(command: String? = nil, program: String? = nil) -> AgentApprovalPrompt {
        AgentApprovalPrompt(
            id: UUID(), kind: .save, raw: false, agent: "Claude Code", signature: "signed by Anthropic PBC", agentPID: 100, startedIn: "Terminal",
            command: command, program: program, project: "/tmp/shop", reason: "Webhook key",
            rows: [AgentApprovalRow(title: "Stripe", folder: "Agents", field: "field API key", delivery: .save, name: nil, tooShortToMask: false,
                                    note: "a new item", item: nil)],
            lasting: .notOffered
        )
    }

    func testTheSaveWindowSaysSaveRejectAndDecideLaterAndOffersNoStandingPermission() async throws {
        var decided: [AgentApprovalDecision] = []
        let model = AgentApprovalModel(prompt: savePrompt(), confirmation: Confirmation(true)) { decided.append($0) }
        XCTAssertEqual(model.title, "Claude Code wants to save a secret")
        XCTAssertEqual(model.allowTitle, "Save")
        XCTAssertEqual(model.denyTitle, "Reject")
        XCTAssertTrue(model.offersLater)
        XCTAssertEqual(model.note, AgentApprovalModel.saveNote)
        XCTAssertFalse(model.offersLasting)
        XCTAssertEqual(model.rowLine(model.prompt.rows[0]), "field API key")
        model.later()
        XCTAssertEqual(decided, [.later], "Decide Later leaves it waiting")

        let saving = AgentApprovalModel(prompt: savePrompt(), confirmation: Confirmation(true)) { decided.append($0) }
        saving.allow()
        for _ in 0..<100 where !saving.answered { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(decided.last, .allow([0]))
        let refused = AgentApprovalModel(prompt: savePrompt(), confirmation: Confirmation(false)) { decided.append($0) }
        refused.allow()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(refused.answered, "nothing is saved without Touch ID")
        // Withdrawn (timed out, or the vault locked) is not the owner's Decide Later.
        let withdrawn = AgentApprovalModel(prompt: savePrompt(), confirmation: Confirmation(true)) { decided.append($0) }
        withdrawn.dismiss()
        XCTAssertEqual(decided.last, .dismissed)
    }

    func testTheWindowForACommandSaysRunAndSaveAndHasNoDecideLater() async throws {
        var decided: [AgentApprovalDecision] = []
        let reasons = Reasons()
        let model = AgentApprovalModel(
            prompt: savePrompt(command: "openssl rand -hex 32", program: "/usr/bin/openssl"), confirmation: reasons
        ) { decided.append($0) }
        XCTAssertTrue(model.isCommandSave)
        XCTAssertEqual(model.title, "Claude Code wants to run a command and save what it prints")
        XCTAssertEqual(model.allowTitle, "Run and Save")
        XCTAssertEqual(model.denyTitle, "Reject")
        XCTAssertFalse(model.offersLater, "no Decide Later: there is no value yet")
        // The file that runs is a row of its own: `gh` on the agent's PATH may be another file.
        XCTAssertEqual(model.programRow, "/usr/bin/openssl")
        XCTAssertNil(AgentApprovalModel(prompt: savePrompt(command: "openssl rand -hex 32"), confirmation: reasons) { _ in }.programRow)
        XCTAssertNil(AgentApprovalModel(prompt: savePrompt(), confirmation: reasons) { _ in }.programRow)
        var run = savePrompt(command: "make deploy", program: "/usr/bin/make")
        run.kind = .use
        XCTAssertNil(AgentApprovalModel(prompt: run, confirmation: reasons) { _ in }.programRow, "only a command save")
        XCTAssertFalse(model.offersLasting)
        XCTAssertEqual(model.note, "PasswordPie runs this command as you, in the folder named below, and saves what it prints. The command is not held to the limits your agent runs under. The value is not shown.")
        model.later()
        XCTAssertTrue(decided.isEmpty, "Decide Later does nothing here")
        model.allow()
        for _ in 0..<100 where !model.answered { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(reasons.asked, ["let Claude Code run a command and save what it prints"])
        XCTAssertEqual(decided, [.allow([0])])
    }

    /// A command save shows its command whole, wrapped; the longest one the broker lets through still leaves the buttons
    /// on a small screen. Other windows keep their one-line command, cut in the middle.
    func testTheCommandOfACommandSaveIsShownWholeAndTheWindowStaysOnScreen() {
        let limit = AgentConstants.maxSaveCommandCharacters
        let longest = "sh -c " + String(repeating: "x", count: limit - 6)
        let saving = AgentApprovalModel(prompt: savePrompt(command: longest, program: "/bin/sh"), confirmation: Confirmation(true)) { _ in }
        XCTAssertNil(saving.commandLineLimit, "no line limit, not cut")
        var run = savePrompt(command: longest, program: "/bin/sh")
        run.kind = .use
        XCTAssertEqual(AgentApprovalModel(prompt: run, confirmation: Confirmation(true)) { _ in }.commandLineLimit, 1)
        // The Program row at its longest: a path that takes all of its lines.
        let program = "/opt/" + String(repeating: "a-rather-long-folder-name/", count: 12) + "sh"
        func height(_ command: String, program: String = program) -> CGFloat {
            var prompt = savePrompt(command: command, program: program)
            prompt.folder = "/tmp/shop"
            prompt.via = "through MCP; the client says it is “test-client 9.9”"
            prompt.reason = String(repeating: "A long reason. ", count: 30)
            let model = AgentApprovalModel(prompt: prompt, confirmation: Confirmation(true)) { _ in }
            return NSHostingView(rootView: AgentApprovalView(model: model)).fittingSize.height
        }
        let short = height("openssl rand -hex 32")
        XCTAssertGreaterThan(short, height("openssl rand -hex 32", program: "/bin/sh") + 10, "the Program row is drawn, its path wrapped")
        let whole = height(longest)
        // At 12 points, monospaced, the 394 x of the longest wrap to several lines.
        XCTAssertGreaterThan(whole, short + 60, "the command wraps instead of being cut")
        // A 1280×800 screen leaves about 716 points under the menu bar and above the Dock.
        XCTAssertLessThan(whole, 700, "Reject and Run and Save stay on a 1280×800 screen")
        let wide = height("sh -c " + String(repeating: "鍵", count: limit - 6))
        XCTAssertLessThan(wide, 700, "wide characters too")
    }

    // MARK: A file KeePassXC made

    /// A save into a database KeePassXC wrote keeps everything else in it: other items, their attachments and history.
    func testASaveIntoAKeePassXCFileKeepsEverythingElse() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PasswordPieCoreTests/Fixtures")
        let keyFile = try Data(contentsOf: fixtures.appendingPathComponent("KeyFiles/any.key"))
        let data = try Data(contentsOf: fixtures.appendingPathComponent("Merge/mac-b.kdbx"))
        var vault = try KDBX.load(data: data, password: "pie-test", keyFile: keyFile)
        vault.noteFileContents(data)
        func lines(_ vault: Vault) -> [String: String] {
            var lines: [String: String] = [:]
            for entry in vault.entries where !entry.trashed {
                let attachments = vault.attachmentNames(of: entry.id).sorted().map { "\($0)=\(vault.attachment(named: $0, of: entry.id)?.count ?? -1)" }
                lines[entry.title] = "\(entry.groupPath) \(entry.fields.map { "\($0.key)=\($0.value)" }.sorted()) \(attachments) \(vault.versions(of: entry.id).count)"
            }
            return lines
        }
        let before = lines(vault)
        let history = vault.versions(of: try XCTUnwrap(vault.entries.first { $0.title == "Deploy" }).id).count
        let deploy = try XCTUnwrap(vault.entries.first { $0.title == "Deploy" })
        var sharing = AgentSharing()
        sharing.set(item: deploy.id, shared: true)
        sharing.write(into: &vault.customData)
        let proposal = AgentProposal(
            id: "AB12CD34", created: Date(), mac: "m", agent: "a", agentName: "Claude Code", signature: "s", project: "/p", reason: nil,
            via: nil, item: deploy.id, folder: deploy.groupPath, title: "Deploy", field: .custom("API key"), change: .newField,
            value: Data(value.utf8)
        )
        AgentProposals([proposal]).write(into: &vault.customData)
        guard case .saved = AgentSaveApply.apply("AB12CD34", to: &vault, now: Date()) else { return XCTFail("not saved") }
        let reopened = try KDBX.load(data: try KDBX.save(vault: &vault, password: "pie-test", keyFile: keyFile), password: "pie-test", keyFile: keyFile)
        var after = lines(reopened)
        let changed = try XCTUnwrap(reopened.entries.first { $0.id == deploy.id })
        XCTAssertEqual(changed.value(for: "API key"), value)
        XCTAssertEqual(reopened.versions(of: deploy.id).count, history + 1, "the version before is in the history")
        XCTAssertEqual(reopened.attachment(named: "deploy.pem", of: deploy.id), Data("second key, changed on B\n".utf8))
        after["Deploy"] = nil
        var others = before
        others["Deploy"] = nil
        XCTAssertEqual(after, others, "every other item as KeePassXC wrote it")
    }
}

/// A store that cannot write an answer: Save, Reject and Reject All fail. Everything else goes to `base`.
@MainActor
private final class NoWrites: AgentSaveStore {
    let base: AgentSaveStore
    init(_ base: AgentSaveStore) { self.base = base }
    var proposals: [AgentProposal]? { base.proposals }
    func proposals(in database: String?) -> [AgentProposal]? { base.proposals(in: database) }
    func propose(_ proposal: AgentProposal, in database: String?) async -> AgentProposeResult { await base.propose(proposal, in: database) }
    func save(_ id: String) async -> AgentSaveResult { .failed("PasswordPie could not write the agents database. Nothing was saved.") }
    func saveNow(_ proposal: AgentProposal, in database: String?) async -> AgentSaveResult { await base.saveNow(proposal, in: database) }
    func reject(_ id: String) async -> Bool { false }
    func rejectAll() async -> [AgentProposal]? { nil }
}

@MainActor
private final class Answers: AgentApprover {
    let decision: AgentApprovalDecision
    init(_ decision: AgentApprovalDecision) { self.decision = decision }
    func present(_ prompt: AgentApprovalPrompt) async -> AgentApprovalDecision { decision }
    func withdraw(_ id: UUID) {}
}

@MainActor
final class TestWalletKeychain: WalletBindingBacking {
    var values: [String: Data] = [:]
    var reads = 0
    var writes = 0
    func save(_ value: Data, account: String) throws {
        writes += 1
        values[account] = value
    }
    func load(_ account: String) throws -> Data {
        reads += 1
        return try XCTUnwrap(values[account])
    }
    func delete(_ account: String) throws { values[account] = nil }
}

@MainActor
private final class TestQuickSign: WalletQuickSignBinding {
    func available(address: String, keystore: String) -> Bool { keystore == "bound" }
    func privateKey(address: String, keystore: String) throws -> Data { Data(repeating: 0x46, count: 32) }
}

@MainActor
private final class WalletTestApprover: WalletApprover {
    var last: WalletApproval?
    var answer: WalletApprovalDecision = .deny
    var withdrawn = false
    var password: String?
    var onApproval: (() -> Void)?
    func present(_ prompt: WalletApproval) async -> WalletApprovalDecision {
        last = prompt
        onApproval?()
        if let password, !(await prompt.verifyPassword(password)) { return .dismissed }
        return answer
    }
    func withdraw(_ id: UUID) { withdrawn = true }
}

private final class Lines: AgentActivityLogging, @unchecked Sendable {
    func append(_ record: AgentActivityRecord) {}
}

@MainActor
private final class Confirmation: OwnerConfirmation {
    let answer: Bool
    init(_ answer: Bool) { self.answer = answer }
    func confirm(reason: String) async -> Bool { answer }
    func cancel() {}
}
@MainActor
private final class Reasons: OwnerConfirmation {
    var asked: [String] = []
    func confirm(reason: String) async -> Bool {
        asked.append(reason)
        return true
    }
    func cancel() {}
}
#endif
