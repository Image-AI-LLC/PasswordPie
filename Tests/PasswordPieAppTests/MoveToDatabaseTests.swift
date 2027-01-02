#if PP_DIRECT
import AppKit
import Combine
@testable import PasswordPieAgent
@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// Move to Another Database… (docs/ONE_COPY.md, sections 7 and 8; docs/UX.md, "Move an item to another database"), with
/// real database files and the real session, `AgentAccess` and broker. `Personal.kdbx` and `Agents.kdbx` are in folders
/// of their own, so that one of them can be made unwritable. For a change made on another Mac, a second session opens a
/// copy of `Personal.kdbx` in a third folder, and the test carries the file between them as a sync tool would.
@MainActor
final class MoveToDatabaseTests: XCTestCase {
    private var directory: URL!
    private var socketFolder: URL!
    private var personal: URL!
    private var agents: URL!
    private var copy: URL!
    /// `Personal.kdbx` on the other Mac.
    private var otherMac: URL!
    private var cancellables: Set<AnyCancellable> = []
    private let bankValue = "personal-bank-value-5108"
    private let tokenValue = "agents-token-value-7702"
    private let keyBytes = Data("bank key file bytes 0193".utf8)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("move-db-\(UUID().uuidString)", isDirectory: true)
        for folder in ["personal", "agents", "other"] {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        socketFolder = URL(fileURLWithPath: "/tmp").appendingPathComponent("ppm-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        personal = directory.appendingPathComponent("personal/Personal.kdbx")
        agents = directory.appendingPathComponent("agents/Agents.kdbx")
        copy = directory.appendingPathComponent("agents/Personal copy.kdbx")
        otherMac = directory.appendingPathComponent("other/Personal.kdbx")
        setenv("PASSWORDPIE_DB", agents.path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        for url in [personal!, agents!, copy!, otherMac!] { UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(url.path)") }
        clearPreferences()
        VaultSession.agentDefaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
        VaultSession.moveSourceWriteStarts = nil
    }

    override func tearDownWithError() throws {
        VaultSession.moveSourceWriteStarts = nil
        cancellables = []
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        for url in [personal!, agents!, copy!, otherMac!] {
            for key in ["touchIDDeclined", "touchIDEnabled", "touchIDUnlockedAt", "touchIDStale"] {
                UserDefaults.standard.removeObject(forKey: "\(key).\(url.path)")
            }
        }
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("mergeSeenChanges.") || key.hasPrefix("mergeHandledCopies.") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        clearPreferences()
        for folder in ["personal", "agents", "other"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.appendingPathComponent(folder).path)
        }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: socketFolder)
    }

    private func clearPreferences() {
        for key in [VaultSession.agentDatabaseKey, VaultSession.agentKeepUnlockedKey, VaultSession.agentSwitchMigratedKey, VaultSession.agentHintsKey] {
            VaultSession.agentDefaults.removeObject(forKey: key)
        }
    }

    // MARK: Two databases

    private func entry(_ title: String, in folder: [String], password: String, url: String = "") -> VaultEntry {
        var entry = VaultEntry(groupPath: folder)
        entry.title = title
        entry.password = password
        if !url.isEmpty { entry.url = url }
        return entry
    }

    /// `Agents.kdbx` (Agents/Token, the folder Agents shared, its switch on), then `Personal.kdbx`, current: Personal/Bank
    /// with a custom field and an attachment, its password changed once (so it has an earlier version and a previous
    /// password), shared on its own, and Personal/Mail, shared on its own; its switch on. Both open.
    private func bothOpen(shareBank: Bool = true, agentsOn: Bool = true, writes: WriteRunner = .inline) async throws -> VaultSession {
        let session = VaultSession(writes: writes)
        session.mergePrompts = ScriptedMergePrompts()
        session.restore()
        session.passwordDraft = "agents-pw"
        session.confirmDraft = "agents-pw"
        session.unlock()
        session.setAgentsMayUse(agents.path, true)
        session.saveEditing(entry("Token", in: ["Agents"], password: tokenValue))
        await session.savesSettled()
        session.setFolderSharedWithAgents(["Agents"], true, in: agents.path)
        await session.savesSettled()
        session.lock()
        session.databaseURL = personal
        session.lock()
        session.passwordDraft = "personal-pw"
        session.confirmDraft = "personal-pw"
        session.unlock()
        var bank = entry("Bank", in: ["Personal"], password: "bank-first-password", url: "https://bank.example.org")
        bank.setValue("acct-4471", for: "Account number", protected: true)
        bank.attachments = [VaultAttachment(name: "bank.key", data: keyBytes)]
        session.saveEditing(bank)
        await session.savesSettled()
        session.saveEditing(entry("Mail", in: ["Personal"], password: "mail-value-2231"))
        await session.savesSettled()
        var changed = try XCTUnwrap(session.storedEntry(try listID(session, "Bank")))
        try await Task.sleep(nanoseconds: 1_100_000_000)
        changed.password = bankValue
        session.saveEditing(changed)
        await session.savesSettled()
        await turn(session, personal.path, true)
        if shareBank { await share(session, "Bank") }
        await share(session, "Mail")
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        if !agentsOn { await turn(session, agents.path, false) }
        await session.savesSettled()
        return session
    }

    private struct Timeout: Error {}

    private func until(_ condition: () -> Bool, _ what: String, seconds: Double = 15) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out: \(what)")
                throw Timeout()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func unlockAlongside(_ session: VaultSession, _ path: String, _ password: String) async -> String? {
        await withCheckedContinuation { continuation in
            session.unlockAlongside(path, password: password) { continuation.resume(returning: $0) }
        }
    }

    @discardableResult
    private func turn(_ session: VaultSession, _ path: String, _ on: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            session.setAgentsMayUse(path, on) { continuation.resume(returning: $0) }
        }
    }

    /// The row of `title` stored in `path` (Personal.kdbx when nil), outside the Recycle Bin.
    private func listID(_ session: VaultSession, _ title: String, in path: URL? = nil) throws -> UUID {
        let path = (path ?? personal).path
        return try XCTUnwrap(session.entries.first { $0.title == title && !$0.trashed && session.listPaths[$0.id] == path }?.id, "\(title) in \(path)")
    }

    @discardableResult
    private func share(_ session: VaultSession, _ title: String, in path: URL? = nil, _ on: Bool = true) async -> Bool {
        guard let id = try? listID(session, title, in: path) else { return false }
        return await withCheckedContinuation { continuation in
            session.setSharedWithAgents(id, on) { continuation.resume(returning: $0) }
        }
    }

    private func move(_ session: VaultSession, _ listID: UUID, to destination: URL, keepingHistory: Bool = true) async -> MoveOutcome {
        await withCheckedContinuation { continuation in
            session.moveEntry(listID, to: destination.path, keepingHistory: keepingHistory) { continuation.resume(returning: $0) }
        }
    }

    private func onDisk(_ url: URL, _ password: String) throws -> Vault {
        try KDBX.load(data: try Data(contentsOf: url), password: password, keyFile: nil)
    }

    private func personalFile() throws -> Vault { try onDisk(personal, "personal-pw") }
    private func agentsFile() throws -> Vault { try onDisk(agents, "agents-pw") }

    /// Every item of the file with this UUID, in the Recycle Bin too.
    private func all(_ id: UUID, in vault: Vault) -> [VaultEntry] {
        vault.entries.filter { $0.id == id }
    }

    /// The UUIDs the file lists in `DeletedObjects`.
    private func deletions(in vault: Vault) -> Set<UUID> {
        guard let file = vault.preserve?.document.rootElement() else { return [] }
        var found = Set<UUID>()
        walkElements(file) { element in
            guard element.name == "DeletedObject", let id = direct(element, "UUID").first.flatMap({ uuidFromBase64($0.stringValue ?? "") }) else { return }
            found.insert(id)
        }
        return found
    }

    private func setWritable(_ url: URL, _ writable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: writable ? 0o700 : 0o500], ofItemAtPath: url.deletingLastPathComponent().path)
    }

    // MARK: Agents

    private func project() throws -> URL {
        let project = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try "#!/bin/sh\necho deploy\n".write(to: project.appendingPathComponent("Scripts/deploy.sh"), atomically: true, encoding: .utf8)
        return project
    }

    private func use(_ ref: String) throws -> AgentRequest {
        let project = try project()
        var request = AgentRequest(type: .use, id: 1)
        request.secrets = [AgentSecretRequest(name: "T", ref: ref, delivery: .env)]
        request.program = project.appendingPathComponent("Scripts/deploy.sh").path
        request.argv = ["Scripts/deploy.sh"]
        request.masking = true
        request.wait = 0
        request.environment = []
        return request
    }

    private var caller: AgentCaller {
        let project = directory.appendingPathComponent("project", isDirectory: true)
        let agent = AgentProcess(pid: 10, startTime: 1, path: "/usr/local/bin/claude", name: "Claude Code")
        return AgentCaller(cli: AgentProcess(pid: 11, startTime: 2, path: "/x/passwordpie", name: "passwordpie"), chain: [agent],
                           agent: agent, sessionKey: "agent:10:1", cwd: project.path, project: project.path)
    }

    private final class Windows {
        var shown = 0
        var choose: (AgentApprovalModel) -> Void
        init(_ choose: @escaping (AgentApprovalModel) -> Void) { self.choose = choose }
    }

    private func access(_ session: VaultSession, choose: @escaping (AgentApprovalModel) -> Void) throws -> (AgentAccess, Windows) {
        let suite = "move-db-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let windows = Windows(choose)
        let approver = AgentApprovalController(confirmation: Confirms(), lasting: AgentLastingOptions(
            hasPremium: { true }, showPremium: {}, lastLength: { .session }, rememberLength: { _ in }
        ), show: { model in
            windows.shown += 1
            DispatchQueue.main.async { windows.choose(model) }
            return {}
        })
        let access = AgentAccess(
            session: session, defaults: defaults, socketPath: socketFolder.appendingPathComponent("m.sock").path,
            logURL: directory.appendingPathComponent("activity.jsonl"), approver: approver, hasPremium: { true },
            mac: "test-mac", linkFolder: directory.appendingPathComponent("bin")
        )
        access.setEnabled(true)
        access.grants.sessionAlive = { _ in true }
        session.agentStateChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak access] in access?.agentStateChanged() }
            .store(in: &cancellables)
        addTeardownBlock { @MainActor in access.stop() }
        return (access, windows)
    }

    // MARK: a, d. Where the item is after a move

    /// The destination's file holds the item (same UUID, fields, attachment bytes, its earlier version and previous
    /// passwords); the source's file does not, not in its Recycle Bin either, and lists it as deleted and moved away. The
    /// list shows it under the destination, and nothing of it is left in the source's model.
    func testMovingWalletRevokesLocalBindingAndNeverSharesByFolder() async throws {
        let session = try await bothOpen()
        let backing = TestWalletKeychain()
        let service = WalletService(session: session, ledger: WalletSigningLedger(url: directory.appendingPathComponent("ledger.sqlite")))
        service.quickSign = WalletQuickSignStore(folder: directory.appendingPathComponent("bindings"), backing: backing)
        var key = try Secp256k1.generatePrivateKey()
        defer { Secp256k1.wipe(&key) }
        let address = try Secp256k1.address(privateKey: key)
        let wallet = try CryptoWallet(address: address, network: "Polygon", quickSign: true)
        var entry = VaultEntry(groupPath: ["Agents"])
        entry.title = "Wallet"
        wallet.write(into: &entry, keystore: try Web3Keystore.encrypt(privateKey: key, password: "secret", address: address))
        let failure: String? = await withCheckedContinuation { done in
            session.saveWallet(entry, replacing: nil, in: personal.path, bindingPassword: "secret") { done.resume(returning: $0) }
        }
        XCTAssertNil(failure)
        XCTAssertEqual(backing.values.count, 1)
        let row = try listID(session, "Wallet")
        // Hide the wallet in Personal.kdbx first: landing in Agents/ (a visible folder in Agents.kdbx) must keep it hidden.
        var hid = false
        session.setWalletHiddenFromAgents(row, true) { hid = $0 }
        XCTAssertTrue(hid)
        XCTAssertTrue(service.beginChange(address))
        let busy = await move(session, row, to: agents)
        XCTAssertEqual(busy, .refused(.editing))
        service.endChange(address)
        try setWritable(agents, false)
        let failed = await move(session, row, to: agents)
        try setWritable(agents, true)
        XCTAssertEqual(failed, .destinationNotWritten)
        XCTAssertEqual(backing.values.count, 1, "The source wallet still owns its binding")
        XCTAssertTrue(service.store?.available(address: address, keystore: entry.value(for: CryptoWallet.keystoreKey)) == true)
        let outcome = await move(session, row, to: agents)
        XCTAssertTrue(service.beginChange(address))
        service.endChange(address)
        guard case .moved(let id) = outcome else { return XCTFail("Wallet not moved") }
        XCTAssertTrue(backing.values.isEmpty)
        XCTAssertFalse(session.isSharedWithAgents(id))
        XCTAssertTrue(session.isWalletHiddenFromAgents(id))
    }

    func testAMoveLeavesTheItemInTheDestinationFileOnly() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        let id = try XCTUnwrap(session.listOrigins[row] ?? row)
        let before = try XCTUnwrap(try personalFile().entries.first { $0.id == id })
        let versions = try personalFile().versions(of: id).count
        XCTAssertGreaterThan(versions, 0, "set up with an earlier version")
        XCTAssertNotNil(before.fields.first { $0.key == PreviousPasswords.key }, "and a previous password")

        let outcome = await move(session, row, to: agents)
        guard case .moved(let moved) = outcome else { return XCTFail("\(outcome)") }

        let arrived = try agentsFile()
        let there = try XCTUnwrap(arrived.entries.first { $0.id == id && !$0.trashed })
        XCTAssertEqual(there.title, "Bank")
        XCTAssertEqual(there.groupPath, ["Personal"], "it keeps its folder path, made there")
        XCTAssertEqual(there.password, bankValue)
        XCTAssertEqual(there.value(for: "Account number"), "acct-4471")
        XCTAssertEqual(there.url, "https://bank.example.org")
        XCTAssertEqual(arrived.attachment(named: "bank.key", of: id), keyBytes)
        XCTAssertEqual(arrived.versions(of: id).count, versions, "with its earlier versions")
        XCTAssertNotNil(there.fields.first { $0.key == PreviousPasswords.key }, "and its previous passwords")

        let left = try personalFile()
        XCTAssertEqual(all(id, in: left), [], "not in the source, not in its Recycle Bin")
        XCTAssertTrue(deletions(in: left).contains(id), "listed in DeletedObjects")
        XCTAssertTrue(MovedAway(customData: left.customData).isAway(id), "recorded as moved away")
        XCTAssertFalse(left.preserve?.binaryPayloads.contains(keyBytes) ?? true, "its attachment's bytes left the source file")
        XCTAssertNotNil(left.entries.first { $0.title == "Mail" }, "the source's other items stay")

        XCTAssertEqual(session.listPaths[moved], agents.path, "the row is under the destination")
        XCTAssertEqual(session.entries.filter { $0.title == "Bank" }.count, 1, "one row, none in the source's Recycle Bin")
        let personalModel = try XCTUnwrap(session.openedFiles.first { $0.url.path == personal.path })
        XCTAssertEqual(all(id, in: personalModel.vault), [])
        XCTAssertEqual(session.message, "")
    }

    /// The current version only: the earlier version and the previous passwords stay behind, and go with the source item.
    func testTheCurrentVersionOnlyLeavesTheHistoryAndThePreviousPasswordsBehind() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        let outcome = await move(session, row, to: agents, keepingHistory: false)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        let arrived = try agentsFile()
        let there = try XCTUnwrap(arrived.entries.first { $0.id == id })
        XCTAssertEqual(there.password, bankValue)
        XCTAssertEqual(arrived.versions(of: id).count, 0)
        XCTAssertNil(there.fields.first { $0.key == PreviousPasswords.key })
        XCTAssertEqual(arrived.attachment(named: "bank.key", of: id), keyBytes)
        XCTAssertEqual(all(id, in: try personalFile()), [])
    }

    // MARK: b. The destination first

    /// When the source's write starts, the destination's file already holds the item.
    func testTheDestinationFileHoldsTheItemWhenTheSourceWriteStarts() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        var seen: [(path: String, there: Bool, stillHere: Bool)] = []
        VaultSession.moveSourceWriteStarts = { [agents, personal] path in
            let there = (try? KDBX.load(data: Data(contentsOf: agents!), password: "agents-pw"))?.entries.contains { $0.id == id } ?? false
            let here = (try? KDBX.load(data: Data(contentsOf: personal!), password: "personal-pw"))?.entries.contains { $0.id == id } ?? false
            seen.append((path, there, here))
        }
        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(seen.map(\.path), [personal.path])
        XCTAssertEqual(seen.first?.there, true, "the destination's file holds it before the source is written")
        XCTAssertEqual(seen.first?.stillHere, true)
    }

    /// A change to the item queued right after Move runs on the moved item: the source's write is queued behind the
    /// destination's, so nothing lands between the two and is deleted with the source's copy.
    func testAnEditQueuedRightAfterMoveLandsOnTheMovedItem() async throws {
        let session = try await bothOpen(writes: .background)
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        let edited = "edited-after-move-6620"
        var outcome: MoveOutcome?
        session.moveEntry(row, to: agents.path, keepingHistory: true) { outcome = $0 }
        session.changeEntry(id) { $0.password = edited; return true }
        await session.savesSettled()
        guard case .moved = outcome else { return XCTFail("\(String(describing: outcome))") }
        XCTAssertEqual(try agentsFile().entries.first { $0.id == id && !$0.trashed }?.password, edited)
        XCTAssertEqual(all(id, in: try personalFile()), [])
    }

    // MARK: c. A write that fails

    /// The destination cannot be written: nothing changes in either file, and the item stays where it was.
    func testAFailedFirstWriteChangesNeitherFile() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        let (personalBytes, agentsBytes) = (try Data(contentsOf: personal), try Data(contentsOf: agents))
        try setWritable(agents, false)
        let outcome = await move(session, row, to: agents)
        try setWritable(agents, true)
        XCTAssertEqual(outcome, .destinationNotWritten)
        XCTAssertEqual(try Data(contentsOf: personal), personalBytes)
        XCTAssertEqual(try Data(contentsOf: agents), agentsBytes)
        XCTAssertEqual(session.listPaths[try listID(session, "Bank")], personal.path)
        XCTAssertNil(session.entries.first { $0.title == "Bank" && session.listPaths[$0.id] == agents.path })
        XCTAssertEqual(MoveWording.destinationNotWritten("Agents.kdbx"), "Nothing was moved: Agents.kdbx could not be saved.")
    }

    /// The source cannot be written: both files hold the item, an agent naming it hears `duplicate`, and choosing Move
    /// again removes it from the source and leaves the destination as it is.
    func testAFailedSecondWriteLeavesBothAndASecondMoveFinishesIt() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        try setWritable(personal, false)
        let outcome = await move(session, row, to: agents)
        try setWritable(personal, true)
        XCTAssertEqual(outcome, .sourceNotWritten)
        XCTAssertNotNil(try personalFile().entries.first { $0.id == id && !$0.trashed })
        XCTAssertNotNil(try agentsFile().entries.first { $0.id == id && !$0.trashed })
        let agentsBytes = try Data(contentsOf: agents)

        let (access, windows) = try access(session) { $0.allow() }
        for ref in ["pp://Personal/Bank", AgentReference.id(id)] {
            let answer = await access.broker.handle(try use(ref), from: caller)
            XCTAssertEqual(answer.code, AgentErrorCode.duplicate.rawValue, ref)
            XCTAssertNil(answer.secrets, ref)
        }
        XCTAssertEqual(windows.shown, 0)

        let again = try listID(session, "Bank", in: personal)
        XCTAssertNil(session.moveRefusal(again, to: agents.path, keepingHistory: true), "the same item there does not stop it")
        let finished = await move(session, again, to: agents)
        guard case .moved(let moved) = finished else { return XCTFail("\(finished)") }
        XCTAssertEqual(all(id, in: try personalFile()), [])
        XCTAssertEqual(try Data(contentsOf: agents), agentsBytes, "the destination is not written again")
        XCTAssertEqual(session.listPaths[moved], agents.path)
        let served = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertEqual(served.secrets?.first?.value, bankValue)
    }

    // MARK: e. Sharing

    /// Shared in the source: shared on its own in the destination, and served from there.
    func testASharedItemIsSharedOnItsOwnInTheDestination() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        XCTAssertEqual(session.moveFacts(row, to: agents.path)?.agents, .sharedThere)
        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(AgentSharing(customData: try agentsFile().customData).items.contains(id))
        let left = AgentSharing(customData: try personalFile().customData)
        XCTAssertFalse(left.items.contains(id), "its own record in the source says unshared")
        let (access, _) = try access(session) { $0.allow() }
        let answer = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertEqual(answer.secrets?.first?.value, bankValue)
        XCTAssertEqual(session.agentSharedItems().first { $0.id == id }?.database, agents.path)
    }

    /// Landing in a folder that is shared there: no record of its own, served through the folder. An item that was not
    /// shared and lands there is served too, and the window said so.
    func testAnItemThatLandsInASharedFolderIsSharedByTheFolder() async throws {
        let session = try await bothOpen()
        session.saveEditing(entry("Deploy", in: ["Agents"], password: "deploy-value-3390"))
        session.saveEditing(entry("Release", in: ["Agents"], password: "release-value-8812"))
        await share(session, "Deploy")
        for title in ["Deploy", "Release"] {
            let row = try listID(session, title)
            let id = session.listOrigins[row] ?? row
            let facts = try XCTUnwrap(session.moveFacts(row, to: agents.path))
            XCTAssertEqual(facts.agents, .sharedByFolder(["Agents"]), title)
            XCTAssertEqual(MoveWording.agents(facts), "Agents can ask for it in Agents.kdbx: the folder Agents is visible to agents there.")
            let outcome = await move(session, row, to: agents)
            guard case .moved = outcome else { return XCTFail("\(title): \(outcome)") }
            let sharing = AgentSharing(customData: try agentsFile().customData)
            XCTAssertFalse(sharing.items.contains(id), "\(title): no record of its own")
        }
        let (access, _) = try access(session) { $0.allow() }
        for (title, value) in [("Deploy", "deploy-value-3390"), ("Release", "release-value-8812")] {
            let answer = await access.broker.handle(try use("pp://Agents/\(title)"), from: caller)
            XCTAssertEqual(answer.secrets?.first?.value, value, title)
        }
    }

    /// Into a database agents may not use: it arrives unshared (an old shared record for its UUID there is marked
    /// unshared), is not served, and is still not served once the switch is turned on.
    func testIntoADatabaseWhoseSwitchIsOffItArrivesUnsharedAndStaysSo() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        // A record from before, in Agents.kdbx, that says the UUID is shared there.
        var planted = false
        session.changeDatabase(at: agents.path, { vault in
            var sharing = AgentSharing(customData: vault.customData)
            sharing.set(item: id, shared: true)
            sharing.write(into: &vault.customData)
            return true
        }, then: { planted = $0 })
        XCTAssertTrue(planted)
        await turn(session, agents.path, false)
        let facts = try XCTUnwrap(session.moveFacts(row, to: agents.path))
        XCTAssertEqual(facts.agents, .notAllowed(folder: nil))
        XCTAssertEqual(MoveWording.agents(facts), "Agents may not use Agents.kdbx, so it will not be visible there.")
        XCTAssertFalse(MoveWording.showsAdvice(facts))

        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(AgentSharing(customData: try agentsFile().customData).items.contains(id))
        let (access, _) = try access(session) { $0.allow() }
        let answer = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertEqual(answer.code, AgentErrorCode.notAvailable.rawValue)
        await turn(session, agents.path, true)
        try await until({ session.agentOpenDatabases.contains(self.agents.path) }, "Agents.kdbx serves again")
        let later = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertEqual(later.code, AgentErrorCode.notAvailable.rawValue, "not shared once the switch is on")
        XCTAssertNil(later.secrets)
    }

    /// Ticks in a source agents may not use do not become a share in the destination.
    func testASourceWhoseSwitchIsOffHasNothingSharedToCarry() async throws {
        let session = try await bothOpen()
        await turn(session, personal.path, false)
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        XCTAssertEqual(session.moveFacts(row, to: agents.path)?.agents, .notShared)
        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(AgentSharing(customData: try agentsFile().customData).items.contains(id))
    }

    // MARK: f, g. Standing permissions

    /// The source's grants that name the item are gone from its file, recorded as revoked; a grant for another item stays;
    /// none is written into the destination. The next use is served from the destination and asks.
    func testTheSourcesGrantsForTheItemEndAndTheNextUseAsks() async throws {
        let session = try await bothOpen()
        // A lasting choice where one is offered, Allow Once otherwise. Each request makes a grant of its own in Personal.kdbx.
        let (access, windows) = try access(session) { model in
            if model.canAllowLasting { model.allow(for: .session) } else { model.allow() }
        }
        for ref in ["pp://Personal/Bank", "pp://Personal/Mail", "pp://Personal/Bank"] {
            let answer = await access.broker.handle(try use(ref), from: caller)
            XCTAssertNotNil(answer.secrets?.first?.value, ref)
        }
        XCTAssertEqual(windows.shown, 2, "the second use of Bank went through under its standing permission")
        await session.savesSettled()
        let row = try listID(session, "Bank")
        let bank = session.listOrigins[row] ?? row
        // A login grant of Mail's that also covers sending the form: a grant the move leaves keeps every field.
        let mail = try XCTUnwrap(try personalFile().entries.first { $0.title == "Mail" }?.id)
        var planted = false
        session.changeDatabase(at: personal.path, { vault in
            var grants = AgentGrants(customData: vault.customData)
            grants.add(AgentGrant(
                mac: "test-mac", created: Date(), length: .days7, session: nil, kind: .login, agent: "agent", agentName: "Agent",
                project: "", program: nil, secrets: [AgentGrantSecret(item: mail, field: ["password"], delivery: .env, name: nil)],
                labels: ["Mail › password"], site: "mail.example.com", submit: true
            ))
            grants.write(into: &vault.customData)
            return true
        }, then: { planted = $0 })
        XCTAssertTrue(planted)
        let before = AgentGrants(customData: try personalFile().customData)
        let bankGrants = before.all.filter { $0.secrets.contains { $0.item == bank } }
        XCTAssertEqual(bankGrants.count, 1)
        XCTAssertEqual(before.all.count, 3)
        XCTAssertEqual(before.all.last?.submit, true)

        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        let after = AgentGrants(customData: try personalFile().customData)
        XCTAssertFalse(after.all.contains { $0.secrets.contains { $0.item == bank } })
        XCTAssertTrue(after.revoked.contains { $0.id == bankGrants[0].id }, "recorded as revoked")
        XCTAssertEqual(after.all, before.all.filter { !bankGrants.contains($0) }, "Mail's grant stays, every field as it was")
        XCTAssertTrue(AgentGrants(customData: try agentsFile().customData).isEmpty, "none in the destination")

        let answer = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertEqual(answer.secrets?.first?.value, bankValue, "served from the destination")
        XCTAssertEqual(windows.shown, 3, "and asked")
        XCTAssertEqual(session.agentSharedItems().first { $0.id == bank }?.database, agents.path)
    }

    /// One grant names every secret of a request in its database: one naming the moved item and another item ends whole,
    /// as unsharing ends it, and the other item asks again.
    func testAGrantThatAlsoNamesAnotherItemEndsWholeAndThatItemAsksAgain() async throws {
        let session = try await bothOpen()
        let (access, windows) = try access(session) { model in
            if model.canAllowLasting { model.allow(for: .session) } else { model.allow() }
        }
        let mailSecret = AgentSecretRequest(name: "M", ref: "pp://Personal/Mail", delivery: .env)
        func mailAlone() throws -> AgentRequest {
            var request = try use("pp://Personal/Mail")
            request.secrets = [mailSecret]
            return request
        }
        var both = try use("pp://Personal/Bank")
        both.secrets?.append(mailSecret)
        let first = await access.broker.handle(both, from: caller)
        XCTAssertEqual(first.secrets?.count, 2)
        XCTAssertEqual(windows.shown, 1)
        await session.savesSettled()
        let row = try listID(session, "Bank")
        let bank = session.listOrigins[row] ?? row
        let before = AgentGrants(customData: try personalFile().customData)
        XCTAssertEqual(before.all.count, 1, "one grant for the one request")
        XCTAssertEqual(Set(before.all[0].secrets.map(\.item)).count, 2, "naming both items")
        _ = await access.broker.handle(try mailAlone(), from: caller)
        XCTAssertEqual(windows.shown, 1, "Mail alone goes through under it")

        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        let after = AgentGrants(customData: try personalFile().customData)
        XCTAssertTrue(after.all.isEmpty, "the grant ended whole")
        XCTAssertTrue(after.revoked.contains { $0.id == before.all[0].id })
        XCTAssertFalse(after.all.contains { $0.secrets.contains { $0.item == bank } })
        XCTAssertTrue(AgentGrants(customData: try agentsFile().customData).isEmpty, "nothing written into the destination's grants")

        let mail = await access.broker.handle(try mailAlone(), from: caller)
        XCTAssertNotNil(mail.secrets?.first?.value)
        XCTAssertEqual(windows.shown, 2, "Mail asks again")
    }

    // MARK: h. Refusals

    private func bytes() throws -> [Data] {
        try [Data(contentsOf: personal), Data(contentsOf: agents)]
    }

    /// Each refusal is said before anything is written, and moveEntry writes nothing for it.
    private func assertRefused(_ session: VaultSession, _ row: UUID, to destination: URL, _ expected: MoveRefusal,
                               keepingHistory: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = try bytes()
        XCTAssertEqual(session.moveRefusal(row, to: destination.path, keepingHistory: keepingHistory), expected, file: file, line: line)
        let outcome = await move(session, row, to: destination, keepingHistory: keepingHistory)
        XCTAssertEqual(outcome, .refused(expected), file: file, line: line)
        XCTAssertEqual(try bytes(), before, "nothing written", file: file, line: line)
    }

    func testAnItemInTheRecycleBinAChromeLoginAndAnItemBeingEditedAreRefused() async throws {
        let session = try await bothOpen()
        let mail = try listID(session, "Mail")
        session.edit(mail)
        try await assertRefused(session, mail, to: agents, .editing)
        session.cancelEditing()

        let row = try listID(session, "Bank")
        var trashed = false
        session.changeEntry(row, { $0.trashed = true; return true }, then: { trashed = $0 })
        XCTAssertTrue(trashed)
        let binned = try XCTUnwrap(session.entries.first { $0.title == "Bank" && $0.trashed }?.id)
        XCTAssertFalse(session.canMoveToAnotherDatabase(binned))
        try await assertRefused(session, binned, to: agents, .inRecycleBin)

        var login = VaultEntry()
        login.title = "Chrome login"
        login.password = "chrome-value"
        session.liveEntries = [login]
        XCTAssertTrue(session.isLive(login.id))
        XCTAssertFalse(session.canMoveToAnotherDatabase(login.id))
        try await assertRefused(session, login.id, to: agents, .notStored)

        XCTAssertTrue(session.canMoveToAnotherDatabase(mail))
        try await assertRefused(session, mail, to: personal, .noOtherDatabase)
    }

    /// The same file twice in the list: a copy of the source is not another database.
    func testACopyOfTheSourceIsRefused() async throws {
        let session = try await bothOpen()
        try FileManager.default.copyItem(at: personal, to: copy)
        UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(copy.path)")
        session.lock()
        session.databaseURL = copy
        session.lock()
        session.passwordDraft = "personal-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking }, "the copy unlocks")
        let opened = await unlockAlongside(session, personal.path, "personal-pw")
        XCTAssertNil(opened)
        let row = try listID(session, "Bank", in: copy)
        let before = try Data(contentsOf: copy)
        try await assertRefused(session, row, to: personal, .problem(.sameDatabase))
        XCTAssertEqual(try Data(contentsOf: copy), before)
        XCTAssertEqual(MoveWording.refusal(.problem(.sameDatabase), source: "Personal copy.kdbx", destination: "Personal.kdbx"),
                       "Personal.kdbx is a copy of this database, not another one.")
    }

    /// Two files of the same name: the window names each as Preferences and the approval window do, with its folder.
    func testTwoFilesOfOneNameAreNamedAsPreferencesNamesThem() async throws {
        let session = try await bothOpen()
        try FileManager.default.copyItem(at: personal, to: otherMac)
        UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(otherMac.path)")
        session.lock()
        session.databaseURL = otherMac
        session.lock()
        session.passwordDraft = "personal-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking }, "the other file unlocks")
        _ = await unlockAlongside(session, personal.path, "personal-pw")
        let row = try listID(session, "Bank", in: otherMac)
        let facts = try XCTUnwrap(session.moveFacts(row, to: personal.path))
        let titles = Dictionary(uniqueKeysWithValues: zip(session.databasePaths, session.databaseMenuTitles))
        XCTAssertEqual(facts.sourceName, titles[otherMac.path])
        XCTAssertEqual(facts.destinationName, titles[personal.path])
        XCTAssertNotEqual(facts.sourceName, facts.destinationName)
        XCTAssertEqual(session.moveDatabaseName(personal.path), titles[personal.path])
    }

    /// The destination holds another version of the item (a move whose second write failed, then a change there).
    func testADifferentVersionThereIsRefused() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        try setWritable(personal, false)
        let outcome = await move(session, row, to: agents)
        try setWritable(personal, true)
        XCTAssertEqual(outcome, .sourceNotWritten)
        let there = try listID(session, "Bank", in: agents)
        var changed = false
        session.changeEntry(there, { $0.password = "changed-there"; return true }, then: { changed = $0 })
        XCTAssertTrue(changed)
        try await assertRefused(session, try listID(session, "Bank"), to: agents, .problem(.differentVersionThere))
    }

    /// An attachment the file holds in an older KeePass way (`Meta/Binaries`) cannot be carried: refused.
    func testAnAttachmentThatCannotBeCarriedIsRefused() async throws {
        let session = try await bothOpen()
        session.lock()
        var vault = try personalFile()
        let meta = try XCTUnwrap(vault.preserve?.document.rootElement().flatMap { direct($0, "Meta").first })
        let binaries = try XMLTreeElement.parse(xmlString: "<Binaries><Binary ID=\"0\" Compressed=\"False\">ZGF0YQ==</Binary></Binaries>")
        meta.addChild(binaries)
        let data = try KDBX.save(vault: &vault, password: "personal-pw")
        try data.write(to: personal, options: .atomic)
        session.passwordDraft = "personal-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking }, "Personal.kdbx unlocks")
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        try await assertRefused(session, try listID(session, "Bank"), to: agents, .problem(.attachmentsNotSupported))
        XCTAssertEqual(MoveWording.refusal(.problem(.attachmentsNotSupported), source: "Personal.kdbx", destination: "Agents.kdbx"),
                       "An attachment of this item cannot be carried into another database.")
        // An item without one still moves from that file.
        let mail = await move(session, try listID(session, "Mail"), to: agents)
        guard case .moved = mail else { return XCTFail("\(mail)") }
    }

    // MARK: i, j. Another Mac

    /// The other Mac: a second session on a copy of `Personal.kdbx` taken before the move.
    private func otherMacSession() async throws -> VaultSession {
        try FileManager.default.copyItem(at: personal, to: otherMac)
        setenv("PASSWORDPIE_DB", otherMac.path, 1)
        let other = VaultSession(writes: .inline)
        other.mergePrompts = ScriptedMergePrompts()
        other.restore()
        other.passwordDraft = "personal-pw"
        other.unlock()
        try await until({ !other.locked && !other.unlocking }, "the other Mac unlocks")
        return other
    }

    /// The sync tool carries one Mac's file over the other's, and that Mac reads it.
    private func carry(from source: URL, to destination: URL, then session: VaultSession) async throws {
        try Data(contentsOf: source).write(to: destination, options: .atomic)
        session.filesChangedOnDisk()
        await session.savesSettled()
    }

    /// The other Mac changes the item after the move. Merged either way, it is in the source's Recycle Bin on both Macs,
    /// counted under the search field and listed as moved; the item in the destination is untouched.
    func testAChangeMadeElsewhereAfterTheMoveEndsInTheRecycleBinOnBothAndIsListedAsMoved() async throws {
        let session = try await bothOpen()
        let other = try await otherMacSession()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        let agentsBytes = try Data(contentsOf: agents)

        try await Task.sleep(nanoseconds: 1_100_000_000)
        let theirs = try listID(other, "Bank", in: otherMac)
        var changed = false
        other.changeEntry(theirs, { $0.password = "changed-on-the-other-mac"; return true }, then: { changed = $0 })
        XCTAssertTrue(changed)

        try await carry(from: otherMac, to: personal, then: session)
        let here = try personalFile()
        XCTAssertEqual(all(id, in: here).map(\.trashed), [true], "in the source's Recycle Bin, not live")
        XCTAssertEqual(session.entries.filter { $0.title == "Bank" && !$0.trashed }.map { session.listPaths[$0.id] }, [agents.path])
        XCTAssertEqual(session.mergeNotice, .changedOnBoth(1))
        let listed = try XCTUnwrap(session.itemsChangedOnBoth().first)
        XCTAssertTrue(listed.movedAway)
        XCTAssertTrue(listed.trashed)
        XCTAssertTrue(ChangedOnBothView.summary(of: listed).hasPrefix("Moved to another database on "), ChangedOnBothView.summary(of: listed))
        XCTAssertTrue(ChangedOnBothView.summary(of: listed).hasSuffix("is in the Recycle Bin."))
        XCTAssertEqual(try Data(contentsOf: agents), agentsBytes, "the moved item is untouched")

        try await carry(from: personal, to: otherMac, then: other)
        XCTAssertEqual(all(id, in: try onDisk(otherMac, "personal-pw")).map(\.trashed), [true])
        XCTAssertNil(other.entries.first { $0.title == "Bank" && !$0.trashed }, "in the Recycle Bin on the other Mac too")
        XCTAssertEqual(other.mergeNotice, .changedOnBoth(1))
        XCTAssertEqual(other.itemsChangedOnBoth().first?.movedAway, true)
    }

    /// An unchanged copy on the other Mac just loses the item, and nothing is listed.
    func testAnUnchangedCopyElsewhereLosesTheItem() async throws {
        let session = try await bothOpen()
        let other = try await otherMacSession()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        let outcome = await move(session, row, to: agents)
        guard case .moved = outcome else { return XCTFail("\(outcome)") }
        try await carry(from: personal, to: otherMac, then: other)
        XCTAssertEqual(all(id, in: try onDisk(otherMac, "personal-pw")), [])
        XCTAssertNil(other.entries.first { $0.title == "Bank" })
        XCTAssertNil(other.mergeNotice)
    }

    /// Moving the item back clears the mark: a later merge with a copy that still says it was moved away keeps it.
    func testMovingBackClearsTheMark() async throws {
        let session = try await bothOpen()
        let other = try await otherMacSession()
        let row = try listID(session, "Bank")
        let id = session.listOrigins[row] ?? row
        let away = await move(session, row, to: agents)
        guard case .moved(let there) = away else { return XCTFail("\(away)") }
        // The other Mac gets the file that says moved away.
        try await carry(from: personal, to: otherMac, then: other)
        XCTAssertTrue(MovedAway(customData: try onDisk(otherMac, "personal-pw").customData).isAway(id))

        try await Task.sleep(nanoseconds: 1_100_000_000)
        let back = await move(session, there, to: personal)
        guard case .moved(let home) = back else { return XCTFail("\(back)") }
        XCTAssertEqual(session.listPaths[home], personal.path)
        XCTAssertFalse(MovedAway(customData: try personalFile().customData).isAway(id))
        XCTAssertEqual(all(id, in: try agentsFile()), [])

        try await carry(from: otherMac, to: personal, then: session)
        XCTAssertEqual(all(id, in: try personalFile()).map(\.trashed), [false], "still live after the merge")
        XCTAssertNil(session.mergeNotice)
    }

    // MARK: k. The window

    /// The current version only at first for the default database for agent saves while agents may use it; with its
    /// earlier versions otherwise.
    func testTheCurrentVersionOnlyIsChosenAtFirstForTheDefaultDatabaseForAgentSaves() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        XCTAssertTrue(session.moveKeepsHistoryAtFirst(to: agents.path), "Agents.kdbx is not where new items go")
        session.chooseAgentDatabase(agents.path)
        XCTAssertFalse(session.moveKeepsHistoryAtFirst(to: agents.path))
        let model = MoveSheetModel(session: session, listID: row)
        XCTAssertEqual(model.destinations, [agents.path])
        XCTAssertFalse(model.keepingHistory)
        XCTAssertTrue(model.canMove)
        await turn(session, agents.path, false)
        XCTAssertTrue(session.moveKeepsHistoryAtFirst(to: agents.path), "agents may not use it")
    }

    /// The window's sentences for each case, and the advice only where agents may use the other database.
    func testTheWindowsSentences() {
        func facts(_ agents: MoveAgents?, folder: [String] = ["Work", "Servers"]) -> MoveFacts {
            MoveFacts(title: "Token", sourceName: "Personal.kdbx", destinationName: "Agents.kdbx", folder: folder, agents: agents)
        }
        XCTAssertEqual(MoveWording.heading(facts(nil)), "Move “Token” from Personal.kdbx")
        XCTAssertEqual(MoveWording.folder(["Work", "Servers"]), "It keeps its folder, Work / Servers, made there if it is missing.")
        XCTAssertEqual(MoveWording.folder([]), "It stays at the top level.")
        XCTAssertEqual(MoveWording.history(source: "Personal.kdbx"),
                       "The current version only leaves its earlier versions and previous passwords behind: they are deleted with the item from Personal.kdbx.")
        XCTAssertEqual(MoveWording.agents(facts(.sharedThere)), "Agents can still ask for it: it will be visible to agents in Agents.kdbx.")
        XCTAssertEqual(MoveWording.agents(facts(.sharedByFolder(["Agents"]))), "Agents can ask for it in Agents.kdbx: the folder Agents is visible to agents there.")
        XCTAssertEqual(MoveWording.agents(facts(.notAllowed(folder: nil))), "Agents may not use Agents.kdbx, so it will not be visible there.")
        XCTAssertEqual(MoveWording.agents(facts(.notAllowed(folder: ["Agents"]))),
                       "Agents may not use Agents.kdbx, so it will not be visible there. Once they may, the folder Agents makes it visible.")
        XCTAssertEqual(MoveWording.agents(facts(.notShared)), "It is not visible to agents, here or there.")
        XCTAssertNil(MoveWording.agents(facts(nil)), "the App Store app says nothing about agents")
        XCTAssertTrue(MoveWording.showsAdvice(facts(.sharedThere)))
        XCTAssertTrue(MoveWording.showsAdvice(facts(.notShared)))
        XCTAssertFalse(MoveWording.showsAdvice(facts(.notAllowed(folder: nil))))
        XCTAssertFalse(MoveWording.showsAdvice(facts(nil)))
        XCTAssertEqual(MoveWording.sourceNotWritten(title: "Token", source: "Personal.kdbx", destination: "Agents.kdbx", agents: true),
                       "“Token” is in Agents.kdbx now, but Personal.kdbx could not be saved, so it is still there too. Choose Move to Another Database… again to finish. Until then agents are given neither copy.")
        XCTAssertEqual(MoveWording.moved(to: "Agents.kdbx"), "Moved to Agents.kdbx.")
    }

    /// The details offer the action only for an item of a KeePass database while another one is open.
    func testTheActionIsOfferedOnlyWithAnotherDatabaseOpen() async throws {
        let session = try await bothOpen()
        let row = try listID(session, "Bank")
        XCTAssertTrue(session.canMoveToAnotherDatabase(row))
        XCTAssertEqual(session.moveDestinations(for: row), [agents.path])
        session.forgetDatabase(agents.path)
        XCTAssertFalse(session.canMoveToAnotherDatabase(try listID(session, "Bank")))
    }
}

@MainActor
private final class Confirms: OwnerConfirmation {
    func confirm(reason: String) async -> Bool { true }
    func cancel() {}
}
#endif
