#if PP_DIRECT
import AppKit
import Combine
import LocalAuthentication
@testable import PasswordPieAgent
@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// Two databases unlocked at once, every database whose switch is on serving agents, and "Keep unlocked while this Mac is
/// awake" (docs/UX.md, "Two databases at once, and a Mac nobody sits at"; docs/AGENTS.md, "Databases agents use, and a
/// Mac nobody sits at"; docs/ONE_COPY.md, stage 2). Real database files in a temporary folder, the real session,
/// `AgentAccess`, broker, grant store and save store; a window that answers by itself, or not at all.
@MainActor
final class AgentsDatabaseTests: XCTestCase {
    private var directory: URL!
    private var socketFolder: URL!
    private var personal: URL!
    private var agents: URL!
    private var copy: URL!
    private var cancellables: Set<AnyCancellable> = []
    private let agentsValue = "agents-db-value-4471"
    private let bankValue = "personal-bank-value-9902"
    private let personalTokenValue = "personal-token-value-3318"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agents-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketFolder = URL(fileURLWithPath: "/tmp").appendingPathComponent("ppd-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        personal = directory.appendingPathComponent("Personal.kdbx")
        agents = directory.appendingPathComponent("Agents.kdbx")
        copy = directory.appendingPathComponent("Agents copy.kdbx")
        // The list is not written to the preferences while PASSWORDPIE_DB is set.
        setenv("PASSWORDPIE_DB", agents.path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        // Nothing of these files goes into the login keychain on a Mac with Touch ID.
        for url in [personal!, agents!, copy!] { UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(url.path)") }
        clearPreferences()
        // The switches are turned by the tests, not by the migration (AgentSwitchTests).
        VaultSession.agentDefaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
    }

    override func tearDownWithError() throws {
        cancellables = []
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        for url in [personal!, agents!, copy!] {
            for key in ["touchIDDeclined", "touchIDEnabled", "touchIDUnlockedAt", "touchIDStale"] {
                UserDefaults.standard.removeObject(forKey: "\(key).\(url.path)")
            }
        }
        clearPreferences()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: socketFolder)
    }

    private func clearPreferences() {
        for key in [VaultSession.agentDatabaseKey, VaultSession.agentKeepUnlockedKey, VaultSession.agentSwitchMigratedKey, VaultSession.agentHintsKey] {
            VaultSession.agentDefaults.removeObject(forKey: key)
        }
    }

    // MARK: Setting up two databases

    private func entry(_ title: String, in folder: [String], password: String, url: String = "") -> VaultEntry {
        var entry = VaultEntry(groupPath: folder)
        entry.title = title
        entry.password = password
        if !url.isEmpty { entry.url = url }
        return entry
    }

    /// Agents.kdbx (Agents/Token, the folder Agents shared, its switch on) made first, then Personal.kdbx (Personal/Bank,
    /// its switch off), which is current and the only one open. Agents.kdbx is in the list, closed, and hinted: its switch
    /// was on when this Mac last had it open.
    private func twoDatabases() -> VaultSession {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "agents-pw"
        session.confirmDraft = "agents-pw"
        session.unlock()
        session.setAgentsMayUse(agents.path, true)
        session.saveEditing(entry("Token", in: ["Agents"], password: agentsValue, url: "https://example.com/login"))
        session.setFolderSharedWithAgents(["Agents"], true, in: agents.path)
        session.lock()
        session.databaseURL = personal
        session.lock()
        session.passwordDraft = "personal-pw"
        session.confirmDraft = "personal-pw"
        session.unlock()
        session.saveEditing(entry("Bank", in: ["Personal"], password: bankValue, url: "https://bank.example.org"))
        return session
    }

    /// Both open, Personal.kdbx with its switch on and Personal/Bank shared on its own from its details.
    private func bothOpen(shareBank: Bool = true) async throws -> VaultSession {
        let session = twoDatabases()
        await turn(session, personal.path, true)
        if shareBank { await share(session, "Bank", in: "Personal.kdbx") }
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        return session
    }

    /// Agents.kdbx and a byte-for-byte copy of it, both in the list, both open, both switches on: one item, two files.
    private func twoCopies() async throws -> VaultSession {
        let session = twoDatabases()
        session.lock()
        try FileManager.default.copyItem(at: agents, to: copy)
        session.databaseURL = copy
        session.lock()
        session.passwordDraft = "agents-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking }, "the copy unlocks")
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        XCTAssertEqual(Set(session.agentOpenDatabases), [agents.path, copy.path])
        return session
    }

    private struct Timeout: Error {}

    /// Waits for `condition`, failing (not hanging) when it never comes.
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

    private func listID(_ session: VaultSession, _ title: String, in database: String) throws -> UUID {
        try XCTUnwrap(session.entries.first { $0.title == title && session.databaseName(of: $0.id) == database }?.id)
    }

    /// Share with Agents, in the details of `title` of `database`.
    @discardableResult
    private func share(_ session: VaultSession, _ title: String, in database: String, _ on: Bool = true) async -> Bool {
        guard let id = session.entries.first(where: { $0.title == title && (session.databaseName(of: $0.id) ?? database) == database })?.id else {
            XCTFail("no \(title) in \(database)")
            return false
        }
        return await withCheckedContinuation { continuation in
            session.setSharedWithAgents(id, on) { continuation.resume(returning: $0) }
        }
    }

    private func onDisk(_ url: URL, _ password: String) throws -> Vault {
        try KDBX.load(data: try Data(contentsOf: url), password: password, keyFile: nil)
    }

    private func setHint(_ path: String, _ on: Bool) {
        var hints = VaultSession.storedAgentHints
        hints[path] = on
        VaultSession.agentDefaults.set(hints, forKey: VaultSession.agentHintsKey)
    }

    // MARK: Two databases unlocked at once

    func testASecondDatabaseUnlocksBesideTheFirstAndLockingLocksBoth() async throws {
        let session = twoDatabases()
        session.saveEditing(entry("Token", in: ["Agents"], password: personalTokenValue, url: "https://example.com/login"))
        XCTAssertEqual(session.databasePaths, [personal.path, agents.path])
        XCTAssertEqual(session.openDatabasePaths, [personal.path], "no saved unlock: it did not open with this one")
        let wrong = await unlockAlongside(session, agents.path, "nope")
        XCTAssertNotNil(wrong)
        XCTAssertEqual(session.openDatabasePaths, [personal.path])
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        XCTAssertFalse(session.locked, "nothing was locked to do it")
        XCTAssertEqual(session.openDatabasePaths, [personal.path, agents.path])
        let tokens = session.entries.filter { $0.title == "Token" }
        XCTAssertEqual(tokens.count, 2, "the list and search hold the items of both")
        XCTAssertEqual(Set(tokens.compactMap { session.databaseName(of: $0.id) }), ["Personal.kdbx", "Agents.kdbx"])
        let bank = try XCTUnwrap(session.entries.first { $0.title == "Bank" })
        XCTAssertEqual(session.databaseName(of: bank.id), "Personal.kdbx")
        let rows = MenuBuilder.searchResults(entries: session.entries, query: "token", scope: .major, sources: session.entrySources)
        let labels = rows.filter { if case .entry = $0.kind { return true } else { return false } }.map(\.username)
        XCTAssertEqual(labels.sorted(), ["Agents.kdbx", "Personal.kdbx"], "two rows of one title each say their database")
        session.lock()
        XCTAssertEqual(session.openDatabasePaths, [])
        XCTAssertEqual(session.entries, [])
    }

    /// A test process keeps the agent preferences in a suite of its own checkout: a hint written through the session is
    /// not in the shared preferences, where test runs of other checkouts would rewrite it.
    func testATestProcessKeepsTheAgentPreferencesInASuiteOfItsOwn() async throws {
        XCTAssertFalse(VaultSession.agentDefaults === UserDefaults.standard)
        let session = twoDatabases()
        await turn(session, personal.path, true)
        XCTAssertEqual(session.agentHint(personal.path), true)
        XCTAssertNil(UserDefaults.standard.dictionary(forKey: VaultSession.agentHintsKey)?[personal.path])
    }

    /// One database open: nothing names it, as before.
    func testOneDatabaseOpenNamesNone() throws {
        let session = twoDatabases()
        let bank = try XCTUnwrap(session.entries.first { $0.title == "Bank" })
        XCTAssertNil(session.databaseName(of: bank.id))
    }

    /// A change to the second database is saved into its own file, under its own password.
    func testAChangeToTheSecondDatabaseIsSavedInItsOwnFile() async throws {
        let session = twoDatabases()
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        let token = try listID(session, "Token", in: "Agents.kdbx")
        session.changeEntry(token) { $0.password = "changed-in-agents-1"; return true }
        await session.savesSettled()
        let agentsFile = try onDisk(agents, "agents-pw")
        XCTAssertEqual(agentsFile.entries.first { $0.title == "Token" }?.password, "changed-in-agents-1")
        let personalFile = try onDisk(personal, "personal-pw")
        XCTAssertNil(personalFile.entries.first { $0.title == "Token" })
    }

    // MARK: Through the broker

    private func project() throws -> URL {
        let project = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try "#!/bin/sh\necho deploy\n".write(to: project.appendingPathComponent("Scripts/deploy.sh"), atomically: true, encoding: .utf8)
        return project
    }

    private func use(_ ref: String, wait: Int = 0) throws -> AgentRequest {
        let project = try project()
        var request = AgentRequest(type: .use, id: 1)
        request.secrets = [AgentSecretRequest(name: "T", ref: ref, delivery: .env)]
        request.program = project.appendingPathComponent("Scripts/deploy.sh").path
        request.argv = ["Scripts/deploy.sh"]
        request.masking = true
        request.wait = wait
        request.environment = []
        return request
    }

    /// A save of a value, or with `command` the first step of `passwordpie_save`: the command to approve, no value yet.
    private func save(_ ref: String, wait: Int = 0, command: Bool = false) -> AgentRequest {
        var request = AgentRequest(type: .save, id: 3)
        request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        if command {
            request.argv = ["openssl", "rand", "-hex", "32"]
            request.program = "/usr/bin/openssl"
        } else {
            request.setSaved(Data("PLANTED-save-value-2207".utf8))
        }
        request.wait = wait
        return request
    }

    private var caller: AgentCaller {
        let project = directory.appendingPathComponent("project", isDirectory: true)
        let agent = AgentProcess(pid: 10, startTime: 1, path: "/usr/local/bin/claude", name: "Claude Code")
        return AgentCaller(cli: AgentProcess(pid: 11, startTime: 2, path: "/x/passwordpie", name: "passwordpie"), chain: [agent],
                           agent: agent, sessionKey: "agent:10:1", cwd: project.path, project: project.path)
    }

    /// What the windows did: how many were shown and closed, their prompts, and what answers the next one.
    private final class Windows {
        var shown = 0
        var closed = 0
        var prompts: [AgentApprovalPrompt] = []
        var models: [AgentApprovalModel] = []
        var choose: (AgentApprovalModel) -> Void
        init(_ choose: @escaping (AgentApprovalModel) -> Void) { self.choose = choose }
    }

    /// Agent access over the session, wired as the app wires it. `choose` answers a window, or leaves it open.
    private func access(_ session: VaultSession, choose: @escaping (AgentApprovalModel) -> Void) throws -> (AgentAccess, Windows) {
        let suite = "agents-db-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let windows = Windows(choose)
        let approver = AgentApprovalController(confirmation: AlwaysConfirms(), lasting: AgentLastingOptions(
            hasPremium: { true }, showPremium: {}, lastLength: { .days7 }, rememberLength: { _ in }
        ), show: { model in
            windows.shown += 1
            windows.prompts.append(model.prompt)
            windows.models.append(model)
            DispatchQueue.main.async { windows.choose(model) }
            return { windows.closed += 1 }
        })
        let access = AgentAccess(
            session: session, defaults: defaults, socketPath: socketFolder.appendingPathComponent("d.sock").path,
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

    // MARK: a. A database whose switch is off serves nothing

    /// Personal.kdbx shares Personal/Bank in its own file, and its switch is off: not found, not listed, not shareable,
    /// and its value is not read even for an `AgentItem` that names it exactly.
    func testAnItemOfADatabaseWhoseSwitchIsOffIsNeitherFoundNorReadNorShareable() async throws {
        let session = try await bothOpen()
        await turn(session, personal.path, false)
        XCTAssertTrue(AgentSharing(customData: try onDisk(personal, "personal-pw").customData).items.count == 1, "its file still shares it")
        XCTAssertEqual(session.agentOpenDatabases, [agents.path])
        let bank = try listID(session, "Bank", in: "Personal.kdbx")
        XCTAssertFalse(session.canShareWithAgents(bank), "its details have no Share with Agents")
        XCTAssertFalse(session.isSharedWithAgents(bank))
        XCTAssertEqual(session.agentFolders(in: personal.path), [])
        XCTAssertEqual(session.agentSharedEntries(in: personal.path), [])
        XCTAssertFalse(session.agentSharedItems().contains { $0.title == "Bank" })
        var written = true
        session.setFolderSharedWithAgents(["Personal"], true, in: personal.path) { written = $0 }
        XCTAssertFalse(written, "nothing is shared in it while it is off")
        let stored = try XCTUnwrap(try onDisk(personal, "personal-pw").entries.first { $0.title == "Bank" })
        let forged = AgentItem(id: stored.id, database: personal.path, folder: ["Personal"], title: "Bank", fields: [], attachments: [])
        XCTAssertNil(session.agentSecret(forged, field: .password), "an AgentItem naming it reads nothing")
        XCTAssertNil(session.agentEntry(forged))

        let (access, windows) = try access(session) { $0.allow() }
        for ref in ["pp://Personal/Bank", AgentReference.id(stored.id)] {
            let answer = await access.broker.handle(try use(ref), from: caller)
            XCTAssertEqual(answer.code, AgentErrorCode.notAvailable.rawValue, ref)
            XCTAssertNil(answer.secrets)
        }
        var list = AgentRequest(type: .list, id: 2)
        list.wait = 0
        let listed = await access.broker.handle(list, from: caller)
        XCTAssertEqual(listed.items?.map(\.title), ["Token"], "only what Agents.kdbx shares")
        XCTAssertEqual(windows.shown, 0, "nobody was asked")
    }

    // MARK: b. An item shared in a second database

    /// Personal.kdbx with its switch on: Bank, shared from its details, is found, used and listed beside Agents.kdbx's
    /// Token, and sharing it wrote Personal.kdbx and nothing else.
    func testAnItemSharedInASecondDatabaseIsFoundUsedAndListedAndSharingWroteOnlyItsFile() async throws {
        let session = try await bothOpen(shareBank: false)
        // New items go to Agents.kdbx: sharing Bank must still land in Personal.kdbx, which holds it.
        session.chooseAgentDatabase(agents.path)
        await session.savesSettled()
        let agentsBytes = try Data(contentsOf: agents)
        let agentsModified = try FileManager.default.attributesOfItem(atPath: agents.path)[.modificationDate] as? Date
        let bank = try listID(session, "Bank", in: "Personal.kdbx")
        XCTAssertTrue(session.canShareWithAgents(bank), "Share with Agents for an item of any database open to agents")
        let shared = await share(session, "Bank", in: "Personal.kdbx")
        XCTAssertTrue(shared)
        await session.savesSettled()
        XCTAssertTrue(session.isSharedWithAgents(bank))
        XCTAssertEqual(session.agentSharedEntries(in: personal.path).map(\.title), ["Bank"])
        XCTAssertEqual(session.agentFolders(in: personal.path), [["Personal"]])
        XCTAssertEqual(AgentSharing(customData: try onDisk(personal, "personal-pw").customData).items.count, 1, "written into its own file")
        XCTAssertEqual(try Data(contentsOf: agents), agentsBytes, "nothing written into the other file")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: agents.path)[.modificationDate] as? Date, agentsModified)

        let (access, windows) = try access(session) { $0.allow() }
        let bankAnswer = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertEqual(bankAnswer.secrets?.first?.value, bankValue)
        let tokenAnswer = await access.broker.handle(try use("pp://Agents/Token"), from: caller)
        XCTAssertEqual(tokenAnswer.secrets?.first?.value, agentsValue)
        XCTAssertEqual(windows.shown, 2)
        var list = AgentRequest(type: .list, id: 2)
        list.wait = 0
        let listed = await access.broker.handle(list, from: caller)
        XCTAssertEqual(Set(listed.items?.map(\.title) ?? []), ["Bank", "Token"])
    }

    // MARK: c. The same path in two databases

    func testTheSamePathInTwoDatabasesIsAmbiguousAndEachIdResolves() async throws {
        let session = try await bothOpen(shareBank: false)
        session.saveEditing(entry("Token", in: ["Agents"], password: personalTokenValue))
        await share(session, "Token", in: "Personal.kdbx")
        let (access, _) = try access(session) { $0.allow() }
        let answer = await access.broker.handle(try use("pp://Agents/Token"), from: caller)
        XCTAssertEqual(answer.code, AgentErrorCode.ambiguous.rawValue)
        XCTAssertNil(answer.secrets)
        let refs = try XCTUnwrap(answer.refs)
        XCTAssertEqual(refs.count, 2, "one pp://id/ reference per database")
        var values: Set<String> = []
        for ref in refs {
            XCTAssertTrue(ref.hasPrefix("pp://id/"))
            let resolved = await access.broker.handle(try use(ref), from: caller)
            values.insert(try XCTUnwrap(resolved.secrets?.first?.value))
        }
        XCTAssertEqual(values, [agentsValue, personalTokenValue])
    }

    // MARK: d. The same item in two databases

    /// Two copies of one file, both open to agents: `duplicate` for the id and for the path, exit code 80, nothing
    /// delivered and no window. With one switch off, the other copy serves.
    func testTheSameItemInTwoDatabasesIsDuplicateUntilOneSwitchIsOff() async throws {
        let session = try await twoCopies()
        let token = try XCTUnwrap(session.agentSharedItems().first { $0.title == "Token" })
        XCTAssertEqual(session.agentSharedItems().filter { $0.id == token.id }.count, 2)
        let (access, windows) = try access(session) { $0.allow() }
        for ref in ["pp://Agents/Token", AgentReference.id(token.id), AgentReference.id(token.id, field: .username)] {
            let answer = await access.broker.handle(try use(ref), from: caller)
            XCTAssertEqual(answer.code, AgentErrorCode.duplicate.rawValue, ref)
            XCTAssertNil(answer.secrets, ref)
        }
        XCTAssertEqual(AgentErrorCode.duplicate.exitCode, 80)
        XCTAssertFalse(AgentRefusal.line(.duplicate, ref: "pp://Agents/Token").contains(directory.path), "the line names no database")
        XCTAssertEqual(windows.shown, 0, "no window")
        try await until({ access.activity.contains { $0.outcome == .duplicate } }, "Activity says duplicate")
        // A save naming it is refused the same way.
        let saved = await access.broker.handle(save("pp://Agents/Token/API key"), from: caller)
        XCTAssertEqual(saved.code, AgentErrorCode.duplicate.rawValue)

        await turn(session, copy.path, false)
        try await until({ session.agentOpenDatabases == [self.agents.path] }, "one copy left")
        let served = await access.broker.handle(try use(AgentReference.id(token.id)), from: caller)
        XCTAssertEqual(served.secrets?.first?.value, agentsValue)
        let byPath = await access.broker.handle(try use("pp://Agents/Token"), from: caller)
        XCTAssertEqual(byPath.secrets?.first?.value, agentsValue)
    }

    /// A save kept in two copies of one file is listed once, in the Agents pane's waiting saves too.
    func testASaveKeptInTwoCopiesIsListedOnce() async throws {
        let session = try await twoCopies()
        let (access, _) = try access(session) { $0.later() }
        let kept = AgentProposal(
            id: "a0000001", created: Date(), mac: "this-mac", agent: "claude", agentName: "claude", signature: "s", project: "/p", reason: nil, via: nil,
            item: nil, folder: ["Agents"], title: "Twice", field: .password, change: .newItem, value: Data("v".utf8)
        )
        let first = await access.saves.propose(kept, in: agents.path)
        let second = await access.saves.propose(kept, in: copy.path)
        XCTAssertEqual(first, .kept)
        XCTAssertEqual(second, .kept)
        await session.savesSettled()
        access.refreshSaves()
        XCTAssertEqual(access.saves.proposals?.map(\.id), [kept.id])
        XCTAssertEqual(access.waitingSaves.map(\.id), [kept.id])
    }

    /// A byte-for-byte copy of Agents.kdbx, current and the only one open; Agents.kdbx in the list, closed.
    private func copyAlone() async throws -> VaultSession {
        let session = twoDatabases()
        session.lock()
        try FileManager.default.copyItem(at: agents, to: copy)
        session.databaseURL = copy
        session.lock()
        session.passwordDraft = "agents-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking && !session.openingOthers }, "the copy unlocks")
        XCTAssertEqual(session.agentOpenDatabases, [copy.path])
        return session
    }

    /// The other copy of the item's file opens while the window is up: allowing then answers `duplicate`, and nothing is
    /// delivered.
    func testACopyThatOpensWhileTheWindowIsUpMakesItDuplicate() async throws {
        let session = try await copyAlone()
        let (access, windows) = try access(session) { _ in }
        access.broker.approvalSeconds = 20
        let asking = Task { await access.broker.handle(try self.use("pp://Agents/Token"), from: self.caller) }
        try await until({ windows.shown == 1 }, "the window is up")
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        XCTAssertEqual(Set(session.agentOpenDatabases), [agents.path, copy.path])
        XCTAssertEqual(windows.closed, 0, "a database joining withdraws nothing")
        windows.models.last?.allow()
        let answer = try await asking.value
        XCTAssertNil(answer.secrets?.first?.value)
        XCTAssertEqual(answer.code, AgentErrorCode.duplicate.rawValue)
    }

    /// The same for a save into the item: allowed after the other copy opened, it is written into neither copy, and the
    /// list says why.
    func testASaveAllowedAfterACopyOpenedIsNotWritten() async throws {
        let session = try await copyAlone()
        let (access, windows) = try access(session) { _ in }
        access.broker.approvalSeconds = 20
        let saving = Task { await access.broker.handle(self.save("pp://Agents/Token/API key"), from: self.caller) }
        try await until({ windows.shown == 1 }, "the save's window is up")
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertEqual(Set(session.agentOpenDatabases), [agents.path, copy.path])
        windows.models.last?.allow()
        let saved = await saving.value
        XCTAssertEqual(saved.save?.outcome, .pending, "kept in the list, not saved")
        await session.savesSettled()
        for file in [agents!, copy!] {
            let token = try XCTUnwrap(try onDisk(file, "agents-pw").entries.first { $0.title == "Token" })
            XCTAssertNotEqual(token.value(for: "API key"), "PLANTED-save-value-2207", "nothing written into \(file.lastPathComponent)")
        }
        let id = try XCTUnwrap(saved.save?.proposal)
        guard case .failed(let why) = await access.broker.saveProposal(id) else { return XCTFail("saved from the list") }
        XCTAssertFalse(why.isEmpty)
    }

    // MARK: e, f, g. Waiting for an unlock

    func testAlreadyOpenWalletShareWakesWaitingRequestWithoutASecondUnlock() async throws {
        let session = twoDatabases()
        await turn(session, personal.path, true)
        var entry = VaultEntry()
        entry.title = "Wallet"
        let wallet = try CryptoWallet(address: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed", network: "Polygon")
        wallet.write(into: &entry, keystore: "not used for public reads")
        session.changeDatabase(at: session.databaseURL.path) { $0.entries.append(entry); return true }
        let hid: Bool = await withCheckedContinuation { done in
            session.setWalletHiddenFromAgents(entry.id, true) { done.resume(returning: $0) }
        }
        XCTAssertTrue(hid)
        await share(session, "Bank", in: "Personal.kdbx")
        let (access, windows) = try access(session) { _ in }
        let unrelated = Task { await access.broker.handle(try self.use("pp://Personal/Bank"), from: self.caller) }
        defer { unrelated.cancel() }
        try await until({ windows.shown == 1 }, "an unrelated approval stays open")
        let open = session.agentOpenDatabases
        XCTAssertEqual(session.agentLockedDatabases, 1)
        var request = AgentRequest(type: .walletRead, id: 15)
        request.walletAction = .address
        request.walletRef = AgentReference.id(entry.id)
        request.wait = 15
        let pending = Task { await access.broker.handle(request, from: self.caller) }
        defer { pending.cancel() }
        try await until({ !access.broker.waiting.isEmpty }, "wallet read waits for the named item")
        try await Task.sleep(nanoseconds: 50_000_000)
        let shared = await share(session, "Wallet", in: "Personal.kdbx")
        XCTAssertTrue(shared)
        try await until({ access.broker.waiting.isEmpty }, "sharing wakes the waiter", seconds: 2)
        let answer = await pending.value
        XCTAssertEqual(answer.wallet?.address, wallet.address)
        XCTAssertEqual(session.agentOpenDatabases, open)
        XCTAssertEqual(windows.shown, 1)
        XCTAssertEqual(windows.closed, 0)
        windows.models.last?.allow()
        let bank = try await unrelated.value
        XCTAssertEqual(bank.secrets?.first?.value, bankValue)
    }

    /// Everything found in what is open: no wait, whatever else is closed.
    func testAFoundReferenceDoesNotWaitForAClosedDatabase() async throws {
        let session = twoDatabases()
        await turn(session, personal.path, true)
        await share(session, "Bank", in: "Personal.kdbx")
        XCTAssertEqual(session.agentLockedDatabases, 1, "Agents.kdbx is closed and hinted")
        XCTAssertFalse(session.agentVaultLocked, "a database is open to agents")
        let (access, _) = try access(session) { $0.allow() }
        var asked = 0
        access.onNeedsUnlock = { asked += 1 }
        let started = Date()
        let answer = await access.broker.handle(try use("pp://Personal/Bank", wait: 30), from: caller)
        XCTAssertEqual(answer.secrets?.first?.value, bankValue)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "answered without waiting out --wait")
        XCTAssertEqual(asked, 0, "no unlock was asked for")
    }

    /// Locks, then unlocks Personal.kdbx alone (Agents.kdbx has no saved unlock, so it stays closed).
    private func reopenPersonal(_ session: VaultSession) async throws {
        session.lock()
        session.passwordDraft = "personal-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking && !session.openingOthers }, "Personal.kdbx unlocks")
        XCTAssertEqual(session.openDatabasePaths, [personal.path])
    }

    /// Not found while a hinted database is closed: it waits, asks for the unlock, and goes on when that database opens
    /// and holds it; `locked` when the wait ends. With the closed database not hinted: `not-available` at once.
    func testAMissingReferenceWaitsForAHintedDatabaseAndForNoOther() async throws {
        let session = twoDatabases()
        await turn(session, personal.path, true)
        let (access, _) = try access(session) { $0.allow() }
        var asked = 0
        access.onNeedsUnlock = { asked += 1 }

        let ended = await access.broker.handle(try use("pp://Agents/Token", wait: 1), from: caller)
        XCTAssertEqual(ended.code, AgentErrorCode.locked.rawValue, "the wait ended with it still closed")
        XCTAssertEqual(asked, 1)

        let pending = Task { await access.broker.handle(try self.use("pp://Agents/Token", wait: 30), from: self.caller) }
        defer { pending.cancel() }
        try await until({ asked == 2 }, "the request asks for an unlock")
        XCTAssertNotNil(session.agentWaitingLine)
        XCTAssertTrue(session.agentDatabaseNeedsUnlock)
        XCTAssertEqual(session.agentLockedDatabasePaths, [agents.path], "Preferences > Agents offers its password field")
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        let answer = try await pending.value
        XCTAssertEqual(answer.secrets?.first?.value, agentsValue)

        // Closed again, and not hinted: nothing waits for it.
        try await reopenPersonal(session)
        setHint(agents.path, false)
        XCTAssertEqual(session.agentLockedDatabases, 0)
        XCTAssertFalse(session.agentDatabaseNeedsUnlock)
        let started = Date()
        let notHinted = await access.broker.handle(try use("pp://Agents/Token", wait: 30), from: caller)
        XCTAssertEqual(notHinted.code, AgentErrorCode.notAvailable.rawValue)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "answered at once")
        XCTAssertEqual(asked, 2, "no unlock asked for")
    }

    /// Locked, with Agents.kdbx hinted: the request shows the lock screen; the unlock opens only Personal.kdbx, and
    /// Token is not in it, so the request asks for Agents.kdbx's password and goes on once it is open.
    func testAnUnlockThatLeavesAHintedDatabaseClosedAsksForItsPassword() async throws {
        let session = twoDatabases()
        await turn(session, personal.path, true)
        session.lock()
        let (access, _) = try access(session) { $0.allow() }
        var asked: [Bool] = []
        access.onNeedsUnlock = { asked.append(session.locked) }
        let pending = Task { await access.broker.handle(try self.use("pp://Agents/Token", wait: 30), from: self.caller) }
        defer { pending.cancel() }
        try await until({ !asked.isEmpty }, "the request asks for an unlock")
        XCTAssertEqual(asked, [true], "locked: the lock screen")
        session.passwordDraft = "personal-pw"
        session.unlock()
        try await until({ asked.count >= 2 }, "the unlock that left it closed asks again")
        XCTAssertEqual(asked, [true, false], "unlocked, and Agents.kdbx still closed: its password")
        XCTAssertTrue(session.agentDatabaseNeedsUnlock)
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        let answer = try await pending.value
        XCTAssertEqual(answer.secrets?.first?.value, agentsValue)
    }

    /// PasswordPie locked and nothing hinted: `locked` at once, whatever --wait says, and no unlock is asked for. With the
    /// database hinted, the same request asks.
    func testLockedWithNothingHintedAnswersAtOnceAndAsksForNoUnlock() async throws {
        let session = twoDatabases()
        setHint(agents.path, false)
        session.lock()
        XCTAssertTrue(session.agentVaultLocked)
        XCTAssertEqual(session.agentLockedDatabases, 0)
        let (access, windows) = try access(session) { $0.allow() }
        var asked = 0
        access.onNeedsUnlock = { asked += 1 }
        let started = Date()
        for request in [try use("pp://Agents/Token", wait: 30), save("pp://Agents/New/token", wait: 30)] {
            let answer = await access.broker.handle(request, from: caller)
            XCTAssertEqual(answer.code, AgentErrorCode.locked.rawValue)
        }
        var list = AgentRequest(type: .list, id: 2)
        list.wait = 30
        let listed = await access.broker.handle(list, from: caller)
        XCTAssertEqual(listed.code, AgentErrorCode.locked.rawValue)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "no request waited out --wait")
        XCTAssertEqual(asked, 0, "no lock screen was raised")
        XCTAssertNil(session.agentWaitingLine)
        XCTAssertEqual(windows.shown, 0)

        setHint(agents.path, true)
        let hinted = await access.broker.handle(try use("pp://Agents/Token", wait: 1), from: caller)
        XCTAssertEqual(hinted.code, AgentErrorCode.locked.rawValue)
        XCTAssertEqual(asked, 1, "a hinted database is worth asking for")
    }

    // MARK: h. Withdrawn windows and the re-check at delivery

    /// A database that joins the set open to agents withdraws nothing; one that leaves it withdraws the open window:
    /// switched off (`not-available`) or closed (`locked`), and the request gets no value.
    func testADatabaseThatClosesOrIsSwitchedOffWithdrawsTheWindow() async throws {
        let session = twoDatabases()
        await turn(session, personal.path, true)
        await share(session, "Bank", in: "Personal.kdbx")
        let (access, windows) = try access(session) { _ in }
        access.broker.approvalSeconds = 20

        let joining = Task { await access.broker.handle(try self.use("pp://Personal/Bank"), from: self.caller) }
        try await until({ windows.shown == 1 }, "a window for Bank")
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        try await until({ session.agentOpenDatabases.count == 2 }, "Agents.kdbx joins")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(windows.closed, 0, "Agents.kdbx opening withdrew nothing")
        windows.models.last?.allow()
        let joined = try await joining.value
        XCTAssertEqual(joined.secrets?.first?.value, bankValue)

        let switchedOff = Task { await access.broker.handle(try self.use("pp://Agents/Token"), from: self.caller) }
        try await until({ windows.shown == 2 }, "a window for Token")
        let closedBefore = windows.closed
        await turn(session, agents.path, false)
        try await until({ windows.closed > closedBefore }, "withdrawn when the switch turns off", seconds: 5)
        let offAnswer = try await switchedOff.value
        XCTAssertNil(offAnswer.secrets)
        XCTAssertEqual(offAnswer.code, AgentErrorCode.notAvailable.rawValue)
        await turn(session, agents.path, true)

        let closing = Task { await access.broker.handle(try self.use("pp://Agents/Token"), from: self.caller) }
        try await until({ windows.shown == 3 }, "a window for Token again")
        let closedBefore2 = windows.closed
        session.forgetDatabase(agents.path)
        try await until({ windows.closed > closedBefore2 }, "withdrawn when the database closes", seconds: 5)
        let closedAnswer = try await closing.value
        XCTAssertNil(closedAnswer.secrets)
        XCTAssertEqual(closedAnswer.code, AgentErrorCode.locked.rawValue)
    }

    /// Between the approval and the delivery the item is unshared, or its database switched off: nothing is delivered.
    func testWhatChangedBetweenApprovalAndDeliveryIsNotDelivered() async throws {
        let session = try await bothOpen()
        let bank = try listID(session, "Bank", in: "Personal.kdbx")
        let (access, windows) = try access(session) { model in
            session.setSharedWithAgents(bank, false)
            model.allow()
        }
        let unshared = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertNil(unshared.secrets?.first?.value)
        XCTAssertEqual(unshared.code, AgentErrorCode.notAvailable.rawValue)

        await share(session, "Bank", in: "Personal.kdbx")
        windows.choose = { model in
            session.setAgentsMayUse(self.personal.path, false)
            model.allow()
        }
        let switched = await access.broker.handle(try use("pp://Personal/Bank"), from: caller)
        XCTAssertNil(switched.secrets?.first?.value)
        XCTAssertEqual(switched.code, AgentErrorCode.notAvailable.rawValue)
    }

    // MARK: i. Saves

    /// A change is kept in the item's own file; a new item in the default database for agent saves.
    func testAChangeIsKeptInTheItemsFileAndANewItemInTheDefaultDatabase() async throws {
        let session = try await bothOpen()
        session.chooseAgentDatabase(agents.path)
        let (access, _) = try access(session) { $0.later() }
        let change = await access.broker.handle(save("pp://Personal/Bank/API key"), from: caller)
        XCTAssertEqual(change.save?.outcome, .pending)
        await session.savesSettled()
        let personalProposals = AgentProposals(customData: try onDisk(personal, "personal-pw").customData).pending(now: Date())
        XCTAssertEqual(personalProposals.map(\.title), ["Bank"], "kept in the item's database")
        XCTAssertTrue(AgentProposals(customData: try onDisk(agents, "agents-pw").customData).pending(now: Date()).isEmpty, "and nowhere else")

        let made = await access.broker.handle(save("pp://Agents/Deploy key/token"), from: caller)
        XCTAssertEqual(made.save?.outcome, .pending)
        await session.savesSettled()
        XCTAssertEqual(AgentProposals(customData: try onDisk(agents, "agents-pw").customData).pending(now: Date()).map(\.title), ["Deploy key"])
        XCTAssertEqual(AgentProposals(customData: try onDisk(personal, "personal-pw").customData).pending(now: Date()).count, 1)
        XCTAssertEqual(Set(access.saves.proposals?.map(\.title) ?? []), ["Bank", "Deploy key"], "the pane lists both files' saves")

        // Saved from the list: the file that keeps it is written.
        let bankProposal = try XCTUnwrap(personalProposals.first)
        XCTAssertEqual(access.database(of: bankProposal), personal.path)
        if case .failed(let why) = await access.broker.saveProposal(bankProposal.id) { XCTFail(why) }
        await session.savesSettled()
        let bank = try XCTUnwrap(try onDisk(personal, "personal-pw").entries.first { $0.title == "Bank" })
        XCTAssertEqual(bank.value(for: "API key"), "PLANTED-save-value-2207")
        XCTAssertNil(try onDisk(agents, "agents-pw").entries.first { $0.title == "Bank" })
    }

    /// The limits on waiting saves count every database open to agents together, not each file on its own: an agent's
    /// fifth waiting save in one file fills its limit when four wait in the other, and 20 in all fill the total.
    func testTheLimitsOnWaitingSavesCountEveryDatabaseTogether() async throws {
        let session = try await bothOpen()
        session.chooseAgentDatabase(agents.path)
        let (access, _) = try access(session) { $0.later() }
        func proposal(_ id: String, agent: String) -> AgentProposal {
            AgentProposal(
                id: id, created: Date(), mac: "this-mac", agent: agent, agentName: agent, signature: "s", project: "/p", reason: nil, via: nil,
                item: nil, folder: ["Agents"], title: "T\(id)", field: .password, change: .newItem, value: Data("v".utf8)
            )
        }
        for index in 0..<4 {
            let kept = await access.saves.propose(proposal(String(format: "a%07x", index), agent: "claude"), in: personal.path)
            XCTAssertEqual(kept, .kept)
        }
        let fifth = await access.saves.propose(proposal("a0000099", agent: "claude"), in: nil)
        XCTAssertEqual(fifth, .kept)
        let sixth = await access.saves.propose(proposal("a0000098", agent: "claude"), in: nil)
        XCTAssertEqual(sixth, .agentFull, "five of this agent wait, four of them in the other database")
        for index in 0..<15 {
            let kept = await access.saves.propose(
                proposal(String(format: "b%07x", index), agent: "agent\(index)"), in: index < 8 ? personal.path : nil
            )
            XCTAssertEqual(kept, .kept)
        }
        XCTAssertEqual(access.saves.proposals?.filter { $0.state == .pending }.count, AgentProposals.maxPending)
        let over = await access.saves.propose(proposal("c0000001", agent: "new"), in: nil)
        XCTAssertEqual(over, .full, "20 wait across both files, though neither holds 20")
        await session.savesSettled()
        XCTAssertEqual(AgentProposals(customData: try onDisk(agents, "agents-pw").customData).pending(now: Date()).count, 8)
        XCTAssertEqual(AgentProposals(customData: try onDisk(personal, "personal-pw").customData).pending(now: Date()).count, 12)
    }

    /// The default database for agent saves switched off: a new item is refused `not-available`, nothing written.
    func testANewItemIsRefusedWhileTheDefaultDatabaseIsSwitchedOff() async throws {
        let session = try await bothOpen()
        session.chooseAgentDatabase(agents.path)
        await turn(session, agents.path, false)
        await session.savesSettled()
        let before = (try onDisk(agents, "agents-pw"), try onDisk(personal, "personal-pw"))
        let (access, windows) = try access(session) { $0.later() }
        for command in [true, false] {
            let answer = await access.broker.handle(save("pp://Agents/Deploy key/token", command: command), from: caller)
            XCTAssertEqual(answer.code, AgentErrorCode.notAvailable.rawValue)
            XCTAssertNil(answer.save)
        }
        XCTAssertEqual(windows.shown, 0)
        await session.savesSettled()
        XCTAssertEqual(try onDisk(agents, "agents-pw").customData, before.0.customData)
        XCTAssertEqual(try onDisk(personal, "personal-pw").customData, before.1.customData, "nor in another database")
        XCTAssertEqual(try onDisk(personal, "personal-pw").entries.map(\.id), before.1.entries.map(\.id))
    }

    /// A save that would make a new item waits while a hinted database is closed: the item may be there. Once it opens,
    /// the save changes the item it holds, and is kept in that file.
    func testANewItemSaveWaitsForAHintedDatabase() async throws {
        let session = twoDatabases()
        await turn(session, personal.path, true)
        let (access, _) = try access(session) { $0.later() }
        var asked = 0
        access.onNeedsUnlock = { asked += 1 }
        let pending = Task { await access.broker.handle(self.save("pp://Agents/Token/API key", wait: 30), from: self.caller) }
        defer { pending.cancel() }
        try await until({ asked == 1 }, "the save asks for an unlock")
        await session.savesSettled()
        XCTAssertTrue(AgentProposals(customData: try onDisk(personal, "personal-pw").customData).pending(now: Date()).isEmpty, "nothing kept yet")
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        let answer = await pending.value
        XCTAssertEqual(answer.save?.outcome, .pending)
        await session.savesSettled()
        let kept = AgentProposals(customData: try onDisk(agents, "agents-pw").customData).pending(now: Date())
        XCTAssertEqual(kept.map(\.title), ["Token"])
        XCTAssertNotNil(kept.first?.item, "a change of the item Agents.kdbx holds, not a second item")
        XCTAssertTrue(AgentProposals(customData: try onDisk(personal, "personal-pw").customData).pending(now: Date()).isEmpty)
    }

    // Standing permissions by database: GrantsByDatabaseTests.

    /// A standing permission is kept in the database that holds its items, whatever the default database for agent saves
    /// is: choosing another one leaves it listed under that database and in force.
    func testChoosingAnotherDefaultDatabaseLeavesTheStandingPermissionsWhereTheyAre() async throws {
        let session = try await bothOpen()
        session.chooseAgentDatabase(agents.path)
        let (access, windows) = try access(session) { $0.allow(for: .days7) }
        _ = await access.broker.handle(try use("pp://Agents/Token"), from: caller)
        await session.savesSettled()
        XCTAssertEqual(access.standing.count, 1)
        XCTAssertTrue(access.anyGrants)

        session.chooseAgentDatabase(personal.path)
        access.agentStateChanged()
        XCTAssertEqual(access.standing.count, 1, "still kept in Agents.kdbx")
        XCTAssertEqual(access.standingByDatabase.map(\.database), [agents.path])
        XCTAssertTrue(access.anyGrants)
        let shown = windows.shown
        let again = await access.broker.handle(try use("pp://Agents/Token"), from: caller)
        XCTAssertEqual(again.secrets?.first?.value, agentsValue)
        XCTAssertEqual(windows.shown, shown, "let through by the permission kept in Agents.kdbx")
    }

    // MARK: The default database for agent saves

    /// Choosing the current database is no choice: new items follow a switch, as they always did.
    func testChoosingTheCurrentDatabaseFollowsTheCurrentOne() {
        let session = twoDatabases()
        session.chooseAgentDatabase(agents.path)
        XCTAssertEqual(VaultSession.agentDefaults.string(forKey: VaultSession.agentDatabaseKey), agents.path, "a preference of this Mac")
        session.chooseAgentDatabase(personal.path)
        XCTAssertNil(session.agentDatabaseChoice)
        XCTAssertNil(VaultSession.agentDefaults.string(forKey: VaultSession.agentDatabaseKey))
        session.chooseAgentDatabase(agents.path)
        session.forgetDatabase(agents.path)
        XCTAssertEqual(session.agentDatabasePath, personal.path, "removed from the list: back to the current database")
    }

    /// Agent access turned off while locked ends this Mac's session permissions; the database that keeps them opens later
    /// than the unlock, from Preferences > Agents, and they are removed from its file then.
    func testSessionPermissionsEndInTheirDatabaseWhenItOpensAfterTheUnlock() async throws {
        let session = try await bothOpen()
        session.chooseAgentDatabase(agents.path)
        let (access, _) = try access(session) { $0.allow(for: .session) }
        let first = await access.broker.handle(try use("pp://Agents/Token"), from: caller)
        XCTAssertEqual(first.secrets?.first?.value, agentsValue)
        await session.savesSettled()
        func sessionGrants() throws -> Int {
            AgentGrants(customData: try onDisk(agents, "agents-pw").customData).all.filter { $0.mac == "test-mac" && $0.session != nil }.count
        }
        XCTAssertEqual(try sessionGrants(), 1, "a session permission kept in Agents.kdbx")
        session.lock()
        access.setEnabled(false)
        try await reopenPersonal(session)
        await session.savesSettled()
        XCTAssertEqual(try sessionGrants(), 1, "Agents.kdbx is not open yet")
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        try await until({ (try? sessionGrants()) == 0 }, "removed once Agents.kdbx opens", seconds: 5)
    }

    // MARK: k. Keep unlocked

    /// In force with exactly one open database whose switch is on, whichever it is; not with two; not with the switch off.
    func testKeepUnlockedIsInForceWithExactlyOneOpenDatabaseAgentsMayUse() async throws {
        let session = twoDatabases()
        session.agentAccessOn = true
        session.chooseAgentDatabase(agents.path)
        session.setKeepAgentDatabaseUnlocked(true)
        XCTAssertTrue(VaultSession.agentDefaults.bool(forKey: VaultSession.agentKeepUnlockedKey), "a preference of this Mac")
        XCTAssertFalse(session.keepsAgentDatabaseUnlocked, "Personal.kdbx alone, its switch off")
        await turn(session, personal.path, true)
        XCTAssertTrue(session.keepsAgentDatabaseUnlocked, "Personal.kdbx alone, its switch on, though saves go to Agents.kdbx")
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertFalse(session.keepsAgentDatabaseUnlocked, "two open")
        session.forgetDatabase(agents.path)
        XCTAssertTrue(session.keepsAgentDatabaseUnlocked)
        session.agentAccessOn = false
        XCTAssertFalse(session.keepsAgentDatabaseUnlocked, "agent access off: no reason to keep it open")
        session.agentAccessOn = true
        await turn(session, personal.path, false)
        XCTAssertFalse(session.keepsAgentDatabaseUnlocked, "its switch off")
        await turn(session, personal.path, true)
        session.lock()
        XCTAssertFalse(session.keepsAgentDatabaseUnlocked, "nothing is kept once locked")
    }

    // MARK: l. Login and check in the second database

    func testLoginAndCheckFindItemsOfTheSecondDatabase() async throws {
        let session = try await bothOpen()
        let (access, windows) = try access(session) { $0.allow() }
        let logins = SessionLogins(session: session)
        access.broker.logins = logins
        var login = AgentRequest(type: .login, id: 4)
        login.secrets = [AgentSecretRequest(name: nil, ref: "pp://Personal/Bank", delivery: .fill)]
        login.wait = 0
        let filled = await access.broker.handle(login, from: caller)
        XCTAssertEqual(filled.login?.outcome, .filled)
        XCTAssertEqual(logins.filled.map(\.database), [personal.path])

        let reader = Subjects([AgentCheckSubject(file: "bank.env", name: "BANK", folder: ["Personal"], title: "Bank", field: .password,
                                                 expected: Data(bankValue.utf8))])
        access.broker.folders = reader
        var check = AgentRequest(type: .check, id: 5)
        check.folder = directory.path
        check.wait = 0
        let checked = await access.broker.handle(check, from: caller)
        XCTAssertEqual(checked.checks?.map(\.status), [.same])
        XCTAssertEqual(windows.shown, 2)
    }

    /// `login --url` whose candidates include an item two databases hold answers `duplicate` before anyone is asked.
    func testLoginByAddressWithADuplicateAnswersDuplicate() async throws {
        let session = try await twoCopies()
        let (access, windows) = try access(session) { $0.allow() }
        access.broker.logins = SessionLogins(session: session)
        var login = AgentRequest(type: .login, id: 4)
        login.url = "https://example.com/login"
        login.wait = 0
        let answer = await access.broker.handle(login, from: caller)
        XCTAssertEqual(answer.code, AgentErrorCode.duplicate.rawValue)
        XCTAssertEqual(windows.shown, 0)
    }

    /// The auto-lock monitor with the setting in force: idle and the screen saver leave it, the screen lock, sleep, a user
    /// switch and powering off lock it. With it off the monitor does what it always did.
    func testTheMonitorLocksOnEachListedEventAndNotOnIdle() {
        let distributed = NotificationCenter()
        let workspace = NSWorkspace.shared.notificationCenter
        var keep = true
        var locks = 0
        let monitor = AutoLockMonitor(settings: AutoLockSettings(timeoutMinutes: 1), distributed: distributed, keepUnlocked: { keep }) {
            locks += 1
        }
        monitor.start()
        distributed.post(name: AutoLockMonitor.screenSaverStarted, object: nil)
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertEqual(locks, 0, "the screen saver and the display sleeping are idleness")
        distributed.post(name: AutoLockMonitor.screenLocked, object: nil)
        XCTAssertEqual(locks, 1, "the screen lock")
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(locks, 2, "sleep")
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        XCTAssertEqual(locks, 3, "a user switch")
        workspace.post(name: NSWorkspace.willPowerOffNotification, object: nil)
        XCTAssertEqual(locks, 4, "logging out, restarting")
        keep = false
        distributed.post(name: AutoLockMonitor.screenSaverStarted, object: nil)
        XCTAssertEqual(locks, 5, "off: the screen saver locks as before")
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        XCTAssertEqual(locks, 6, "off: the display sleeping locks as before")
    }
}

/// The browser side of `login` over the real session, without a browser: the item's website from its own database.
@MainActor
private final class SessionLogins: AgentBrowserLogins {
    let session: VaultSession
    var filled: [AgentItem] = []

    init(session: VaultSession) {
        self.session = session
    }

    func loginTarget(_ browser: AgentBrowserName?) async -> AgentLoginTarget? {
        AgentLoginTarget(browser: .chrome, profile: nil, link: 1, page: .unknown)
    }

    func loginOverview(_ item: AgentItem) -> AgentLoginOverview? {
        session.agentEntry(item).map { AgentLoginOverview(title: $0.title, username: $0.username, websites: [$0.url]) }
    }

    func loginWebsite(of item: AgentItem, for page: String?) -> String? {
        guard let entry = session.agentEntry(item), let host = URL(string: entry.url)?.host else { return nil }
        if let page, URL(string: page)?.host != host { return nil }
        return entry.url
    }

    func loginSite(_ address: String) -> String? { URL(string: address)?.host }
    func loginAllows(website: String, on page: String) -> Bool { URL(string: website)?.host == URL(string: page)?.host }
    func loginCodePlan(_ item: AgentItem) -> AgentLoginCodePlan { .none }

    func login(_ plan: AgentLoginPlan) async -> AgentLoginEnd {
        guard session.agentListID(plan.item) != nil else { return .locked }
        filled.append(plan.item)
        return .finished(.filled, code: nil, detail: nil)
    }
}

/// A folder for `check` that holds what it is given.
private struct Subjects: AgentFolderReader {
    let subjects: [AgentCheckSubject]
    init(_ subjects: [AgentCheckSubject]) { self.subjects = subjects }
    func subjects(folder: String, inside: [String]) throws -> [AgentCheckSubject] { subjects }
}

/// Approving on a Mac without a usable Touch ID (W1: at that Mac over Screen Sharing): the window's confirmation is
/// Touch ID or the login password, never biometrics alone.
@MainActor
final class ApprovalWithoutTouchIDTests: XCTestCase {
    func testTheApprovalFallsBackToTheLoginPassword() {
        XCTAssertEqual(SystemOwnerConfirmation.policy, .deviceOwnerAuthentication)
        XCTAssertNotEqual(SystemOwnerConfirmation.policy, .deviceOwnerAuthenticationWithBiometrics)
    }
}

@MainActor
private final class AlwaysConfirms: OwnerConfirmation {
    func confirm(reason: String) async -> Bool { true }
    func cancel() {}
}
#endif
