#if PP_DIRECT
import AppKit
import Combine
@testable import PasswordPieAgent
@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// Standing permissions kept by database (docs/ONE_COPY.md, section 5; docs/AGENTS.md, "Standing permissions"). Two real
/// database files in a temporary folder, both open with their switches on, the real session, `AgentAccess`, broker and
/// grant store, and a window that answers by itself.
@MainActor
final class GrantsByDatabaseTests: XCTestCase {
    private var directory: URL!
    private var socketFolder: URL!
    private var personal: URL!
    private var agents: URL!
    private var copy: URL!
    private var cancellables: Set<AnyCancellable> = []
    // Names found in one file only: neither may show up in the other file's decrypted document.
    private let agentsTitle = "ZebracornToken"
    private let agentsFolder = "HangarNine"
    private let personalTitle = "QuokkaBank"
    private let personalFolder = "LarderSeven"
    private let agentsValue = "agents-grant-value-6604"
    private let personalValue = "personal-grant-value-2219"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("grants-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketFolder = URL(fileURLWithPath: "/tmp").appendingPathComponent("ppg-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        personal = directory.appendingPathComponent("Personal.kdbx")
        agents = directory.appendingPathComponent("Agents.kdbx")
        copy = directory.appendingPathComponent("Agents copy.kdbx")
        setenv("PASSWORDPIE_DB", agents.path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        for url in [personal!, agents!, copy!] { UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(url.path)") }
        clearPreferences()
        VaultSession.agentDefaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
    }

    override func tearDownWithError() throws {
        cancellables = []
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        for url in [personal!, agents!, copy!] {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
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

    // MARK: Two databases

    private func entry(_ title: String, in folder: [String], password: String) -> VaultEntry {
        var entry = VaultEntry(groupPath: folder)
        entry.title = title
        entry.password = password
        return entry
    }

    /// Agents.kdbx (its folder shared, switch on) and Personal.kdbx (current, its item shared on its own, switch on),
    /// both open.
    private func bothOpen() async throws -> VaultSession {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "agents-pw"
        session.confirmDraft = "agents-pw"
        session.unlock()
        session.setAgentsMayUse(agents.path, true)
        session.saveEditing(entry(agentsTitle, in: [agentsFolder], password: agentsValue))
        session.setFolderSharedWithAgents([agentsFolder], true, in: agents.path)
        session.lock()
        session.databaseURL = personal
        session.lock()
        session.passwordDraft = "personal-pw"
        session.confirmDraft = "personal-pw"
        session.unlock()
        session.saveEditing(entry(personalTitle, in: [personalFolder], password: personalValue))
        await turn(session, personal.path, true)
        let id = try XCTUnwrap(session.entries.first { $0.title == personalTitle }?.id)
        let shared = await withCheckedContinuation { continuation in session.setSharedWithAgents(id, true) { continuation.resume(returning: $0) } }
        XCTAssertTrue(shared)
        let opened = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertNil(opened)
        XCTAssertEqual(Set(session.agentOpenDatabases), [agents.path, personal.path])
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

    /// Locks, then unlocks Personal.kdbx alone: Agents.kdbx has no saved unlock, so it stays closed (and hinted).
    private func closeAgents(_ session: VaultSession) async throws {
        session.lock()
        session.passwordDraft = "personal-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking && !session.openingOthers }, "Personal.kdbx unlocks")
        XCTAssertEqual(session.openDatabasePaths, [personal.path])
        // Written when Agents.kdbx was open; set again here, as other test runs on this Mac share the preference.
        var hints = VaultSession.storedAgentHints
        hints[agents.path] = true
        VaultSession.agentDefaults.set(hints, forKey: VaultSession.agentHintsKey)
        XCTAssertEqual(session.agentLockedDatabases, 1)
    }

    private func onDisk(_ url: URL, _ password: String) throws -> Vault {
        try KDBX.load(data: try Data(contentsOf: url), password: password, keyFile: nil)
    }

    private func grantsOnDisk(_ url: URL) throws -> AgentGrants {
        AgentGrants(customData: try onDisk(url, url == personal ? "personal-pw" : "agents-pw").customData)
    }

    // MARK: Requests

    private var projectURL: URL { directory.appendingPathComponent("project", isDirectory: true) }

    private func makeProject() throws {
        try FileManager.default.createDirectory(at: projectURL.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectURL.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        for name in ["deploy", "other"] {
            try "#!/bin/sh\necho \(name)\n".write(to: projectURL.appendingPathComponent("Scripts/\(name).sh"), atomically: true, encoding: .utf8)
        }
    }

    private var agentsRef: String { "pp://\(agentsFolder)/\(agentsTitle)" }
    private var personalRef: String { "pp://\(personalFolder)/\(personalTitle)" }

    /// The variable each reference is handed over in: the item of Agents.kdbx in A, that of Personal.kdbx in B.
    private func variable(_ ref: String) -> String { ref == agentsRef ? "A" : ref == personalRef ? "B" : "C" }

    /// A run of Scripts/`script`.sh with each reference in its own variable (`variable`).
    private func use(_ refs: [String], script: String = "deploy") throws -> AgentRequest {
        try makeProject()
        var request = AgentRequest(type: .use, id: 1)
        request.secrets = refs.enumerated().map { index, ref in
            AgentSecretRequest(name: variable(ref), ref: ref, delivery: .env)
        }
        request.program = projectURL.appendingPathComponent("Scripts/\(script).sh").path
        request.argv = ["Scripts/\(script).sh"]
        request.masking = true
        request.wait = 0
        request.environment = []
        return request
    }

    private var both: AgentRequest { get throws { try use([agentsRef, personalRef]) } }

    private func caller(agent: String = "/usr/local/bin/claude", name: String = "Claude Code", project: URL? = nil) -> AgentCaller {
        let project = project ?? projectURL
        let process = AgentProcess(pid: 10, startTime: 1, path: agent, name: name)
        return AgentCaller(cli: AgentProcess(pid: 11, startTime: 2, path: "/x/passwordpie", name: "passwordpie"), chain: [process],
                           agent: process, sessionKey: "agent:10:1", cwd: project.path, project: project.path)
    }

    private final class Windows {
        var shown = 0
        var prompts: [AgentApprovalPrompt] = []
        var choose: (AgentApprovalModel) -> Void
        init(_ choose: @escaping (AgentApprovalModel) -> Void) { self.choose = choose }
    }

    private func access(_ session: VaultSession, choose: @escaping (AgentApprovalModel) -> Void) throws -> (AgentAccess, Windows) {
        let suite = "grants-db-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let windows = Windows(choose)
        let approver = AgentApprovalController(confirmation: AlwaysConfirmsGrants(), lasting: AgentLastingOptions(
            hasPremium: { true }, showPremium: {}, lastLength: { .days7 }, rememberLength: { _ in }
        ), show: { model in
            windows.shown += 1
            windows.prompts.append(model.prompt)
            DispatchQueue.main.async { windows.choose(model) }
            return {}
        })
        let access = AgentAccess(
            session: session, defaults: defaults, socketPath: socketFolder.appendingPathComponent("g.sock").path,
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

    /// Both databases open, and one approval for 7 days (or `length`) over an item of each.
    private func approvedOverBoth(length: AgentGrantLength = .days7) async throws -> (VaultSession, AgentAccess, Windows) {
        let session = try await bothOpen()
        let (access, windows) = try access(session) { $0.allow(for: length) }
        let first = await access.broker.handle(try both, from: caller())
        XCTAssertEqual(first.secrets?.map(\.value), [agentsValue, personalValue])
        XCTAssertEqual(windows.shown, 1)
        await session.savesSettled()
        return (session, access, windows)
    }

    // MARK: A grant that arrives with the file

    /// docs/WAITING_REQUESTS.md, "Back on the worker": the grant store keeps no copy of the file's grants and reads them
    /// at every request, so a grant that exists only in a copy of the file the sync tool put in place covers the next
    /// request, with no window and nobody at this Mac.
    func testAGrantThatArrivesInAReplacedFileCoversTheNextRequest() async throws {
        let session = try await bothOpen()
        let (access, windows) = try access(session) { $0.deny() }
        let request = try use([agentsRef])
        let who = caller()
        let before = await access.broker.handle(request, from: who)
        XCTAssertEqual(before.errorCode, .denied, "no grant yet: the window opens and is denied")
        XCTAssertEqual(windows.shown, 1)
        await session.savesSettled()

        // On the other Mac a grant for this Mac is written into its copy of Agents.kdbx, which then replaces this one's.
        var theirs = try onDisk(agents, "agents-pw")
        let token = try XCTUnwrap(theirs.entries.first { $0.title == agentsTitle })
        guard case .bound(let binding) = AgentProgramRule.bind(
            program: request.program, argv: request.argv ?? [], cwd: who.cwd, project: who.project, environment: who.environment, added: request.added
        ) else { return XCTFail("the command can hold a standing permission") }
        let grant = AgentGrant(
            mac: "test-mac", created: Date(), length: .days7, session: nil, kind: .use, agent: who.grantIdentity, agentName: who.agentName,
            project: who.project, program: binding, secrets: [AgentGrantSecret(item: token.id, field: ["password"], delivery: .env, name: "A")],
            labels: ["\(agentsFolder)/\(agentsTitle) › password"]
        )
        var grants = AgentGrants(customData: theirs.customData)
        grants.add(grant)
        grants.write(into: &theirs.customData)
        try KDBX.save(vault: &theirs, password: "agents-pw").write(to: agents, options: .atomic)
        session.filesChangedOnDisk([agents.path])
        await session.savesSettled()
        try await until({ AgentGrants(customData: session.openedFiles.first { $0.url == self.agents }?.vault.customData ?? [:]).all.contains { $0.id == grant.id } },
                        "the replaced file is read")

        let after = await access.broker.handle(request, from: who)
        XCTAssertEqual(after.secrets?.first?.value, agentsValue)
        XCTAssertEqual(after.by, "7 days, this project")
        XCTAssertEqual(windows.shown, 1, "no window: nobody needed to be there")
    }

    // MARK: A request nobody answers, recorded for the owner's other Macs

    /// docs/WAITING_REQUESTS.md, "More than one database": a record lives in the database that holds its items, and
    /// nothing about an item of one database is written into another. A request over two databases is not recorded.
    func testARequestNobodyAnswersIsRecordedInTheDatabaseOfItsItemsOnly() async throws {
        let session = try await bothOpen()
        let (access, _) = try access(session) { _ in }
        access.broker.approvalSeconds = 0.05
        access.waitingRequests.isOn = { true }
        var personalOnly = try use([personalRef])
        personalOnly.version = AgentConstants.protocolVersion
        let answer = await access.broker.handle(personalOnly, from: caller())
        XCTAssertEqual(answer.errorCode, .askedOwner)
        await session.savesSettled()
        let personalFile = try onDisk(personal, "personal-pw")
        let agentsFile = try onDisk(agents, "agents-pw")
        let records = AgentWaitingRequests(customData: personalFile.customData).all
        XCTAssertEqual(records.map(\.shortID), [answer.request])
        XCTAssertEqual(AgentWaitingRequests(customData: agentsFile.customData).all, [])
        let bank = try XCTUnwrap(personalFile.entries.first { $0.title == personalTitle })
        XCTAssertEqual(records.first?.ask.secrets.map(\.item), [bank.id])
        XCTAssertFalse(agentsFile.customData.values.joined().contains(bank.id.uuidString), "nothing of Personal.kdbx in Agents.kdbx")
        XCTAssertFalse(personalFile.customData.values.joined().contains(personalValue), "no value in the record")

        var over = try both
        over.version = AgentConstants.protocolVersion
        let twoDatabases = await access.broker.handle(over, from: caller())
        XCTAssertEqual(twoDatabases.errorCode, .timeout)
        XCTAssertEqual(twoDatabases.detail, VaultBroker.twoDatabasesNote)
        await session.savesSettled()
        XCTAssertEqual(AgentWaitingRequests(customData: try onDisk(agents, "agents-pw").customData).all, [])
        XCTAssertEqual(AgentWaitingRequests(customData: try onDisk(personal, "personal-pw").customData).all.count, 1)
        XCTAssertEqual(access.activity.first?.outcome, .timedOut)
        XCTAssertTrue(access.activity.contains { $0.outcome == .recordedForOwner && $0.request == answer.request })
    }

    // MARK: a, b. One approval, one grant in each file, nothing of one in the other

    func testOneApprovalOverTwoDatabasesWritesOneGrantIntoEachNamingOnlyItsOwnItems() async throws {
        let (_, _, windows) = try await approvedOverBoth()
        XCTAssertEqual(windows.prompts.first?.lasting, .offered)
        let agentsFile = try onDisk(agents, "agents-pw")
        let personalFile = try onDisk(personal, "personal-pw")
        let token = try XCTUnwrap(agentsFile.entries.first { $0.title == agentsTitle })
        let bank = try XCTUnwrap(personalFile.entries.first { $0.title == personalTitle })
        let inAgents = AgentGrants(customData: agentsFile.customData).all
        let inPersonal = AgentGrants(customData: personalFile.customData).all
        XCTAssertEqual(inAgents.count, 1)
        XCTAssertEqual(inPersonal.count, 1)
        XCTAssertEqual(inAgents.first?.secrets.map(\.item), [token.id], "Agents.kdbx's grant names only its own item")
        XCTAssertEqual(inPersonal.first?.secrets.map(\.item), [bank.id], "Personal.kdbx's grant names only its own item")
        let (a, p) = (try XCTUnwrap(inAgents.first), try XCTUnwrap(inPersonal.first))
        XCTAssertNotEqual(a.id, p.id)
        XCTAssertEqual([a.agent, a.project, a.mac], [p.agent, p.project, p.mac])
        XCTAssertEqual(a.program?.key, p.program?.key)
        XCTAssertEqual(a.created, p.created)
        XCTAssertEqual(a.length, p.length)

        // Decrypted, neither document holds a title, folder or UUID of the other's item.
        func document(_ vault: Vault) throws -> String { try XCTUnwrap(vault.preserve?.document.rootElement()?.xmlString) }
        func marks(_ entry: VaultEntry, title: String, folder: String) -> [String] {
            let bytes = withUnsafeBytes(of: entry.id.uuid) { Data($0) }
            return [title, folder, entry.id.uuidString, entry.id.uuidString.lowercased(), bytes.base64EncodedString()]
        }
        let agentsDocument = try document(agentsFile)
        let personalDocument = try document(personalFile)
        XCTAssertTrue(agentsDocument.contains(agentsTitle), "the search finds what is there")
        for mark in marks(bank, title: personalTitle, folder: personalFolder) {
            XCTAssertFalse(agentsDocument.contains(mark), "Agents.kdbx holds \(mark)")
            XCTAssertFalse(agentsFile.customData.values.joined().contains(mark))
        }
        for mark in marks(token, title: agentsTitle, folder: agentsFolder) {
            XCTAssertFalse(personalDocument.contains(mark), "Personal.kdbx holds \(mark)")
            XCTAssertFalse(personalFile.customData.values.joined().contains(mark))
        }
    }

    /// With rows from two databases each row names its database, as the pane does; with one, none does.
    func testTheWindowNamesEachRowsDatabaseOnlyWithTwo() async throws {
        let session = try await bothOpen()
        let (access, windows) = try access(session) { $0.allow() }
        _ = await access.broker.handle(try both, from: caller())
        _ = await access.broker.handle(try use([personalRef]), from: caller())
        XCTAssertEqual(windows.prompts.first?.rows.map(\.database), ["Agents.kdbx", "Personal.kdbx"])
        XCTAssertEqual(windows.prompts.last?.rows.map(\.database), [nil])
    }

    // MARK: c. Covered again, also one database's part alone

    func testTheSameRequestAndEachDatabasesPartAreCoveredWithNoWindow() async throws {
        let (_, access, windows) = try await approvedOverBoth()
        let again = await access.broker.handle(try both, from: caller())
        XCTAssertEqual(again.secrets?.map(\.value), [agentsValue, personalValue])
        XCTAssertEqual(again.by, "7 days, this project")
        let personalAlone = await access.broker.handle(try use([personalRef]), from: caller())
        XCTAssertEqual(personalAlone.secrets?.first?.value, personalValue)
        XCTAssertEqual(personalAlone.by, "7 days, this project")
        let agentsAlone = await access.broker.handle(try use([agentsRef]), from: caller())
        XCTAssertEqual(agentsAlone.by, "7 days, this project")
        XCTAssertEqual(windows.shown, 1, "no window after the approval")
    }

    // MARK: d. Not covered when one part is not

    /// Each case asks: the window shows, and nothing was delivered before it was answered.
    func testARequestIsNotCoveredWhenOneDatabasesGrantIsNot() async throws {
        let (session, access, windows) = try await approvedOverBoth(length: .hours8)
        var answeredBeforeTheWindow = false
        func asks(_ request: AgentRequest, from who: AgentCaller? = nil, _ why: String, line: UInt = #line) async {
            let shown = windows.shown
            var returned = false
            windows.choose = { model in
                if returned { answeredBeforeTheWindow = true }
                model.allow()
            }
            let answer = await access.broker.handle(request, from: who ?? caller())
            returned = true
            XCTAssertEqual(windows.shown, shown + 1, why, line: line)
            XCTAssertEqual(answer.by, "once", why, line: line)
        }
        // Another agent, project or program.
        await asks(try both, from: caller(agent: "/usr/local/bin/codex", name: "Codex"), "another agent")
        let elsewhere = directory.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere.appendingPathComponent(".git"), withIntermediateDirectories: true)
        await asks(try both, from: caller(project: elsewhere), "another project")
        await asks(try use([agentsRef, personalRef], script: "other"), "another program")
        XCTAssertFalse(answeredBeforeTheWindow)

        // Missing: an item of Personal.kdbx that its grant in force there does not name.
        session.saveEditing(entry("QuokkaSecond", in: [personalFolder], password: "second-value-5510"))
        let id = try XCTUnwrap(session.entries.first { $0.title == "QuokkaSecond" }?.id)
        await withCheckedContinuation { continuation in session.setSharedWithAgents(id, true) { _ in continuation.resume() } }
        await asks(try use([agentsRef, "pp://\(personalFolder)/QuokkaSecond"]), "an item no grant names")
        // One database's grant revoked: the other's alone does not cover the request.
        let groups = access.standingByDatabase
        let personalGrant = try XCTUnwrap(groups.first { $0.database == personal.path }?.grants.first)
        access.revoke(personalGrant, in: personal.path)
        await asks(try both, "Personal.kdbx's grant revoked")
        await session.savesSettled()
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 0)
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 1)
        // Ended: past its 8 hours.
        let alone = await access.broker.handle(try use([agentsRef]), from: caller())
        XCTAssertEqual(alone.by, "8 hours, this project")
        access.grants.clock = { Date().addingTimeInterval(8 * 3600 + 60) }
        await asks(try use([agentsRef]), "its time is up")
        access.grants.clock = Date.init
        XCTAssertFalse(answeredBeforeTheWindow, "nothing was delivered before the window was answered")
    }

    /// A database that is closed, or whose switch is off, has no grants in force: its part is not covered.
    func testAClosedOrSwitchedOffDatabaseHasNoGrantsInForce() async throws {
        let (session, access, windows) = try await approvedOverBoth()
        let items = session.agentSharedItems()
        let token = try XCTUnwrap(items.first { $0.title == agentsTitle })
        let bank = try XCTUnwrap(items.first { $0.title == personalTitle })
        func query(_ items: [AgentItem]) throws -> AgentGrantQuery {
            let request = try use([agentsRef])
            return AgentGrantQuery(
                caller: caller(), kind: .use, raw: false, program: request.program, argv: request.argv ?? [],
                secrets: items.enumerated().map { index, item in
                    AgentResolvedSecret(item: item, field: .password, delivery: .env, name: item == token ? "A" : "B", ref: "")
                }
            )
        }
        XCTAssertEqual(access.grants.grant(covering: try query([token, bank])), "7 days, this project")
        try await closeAgents(session)
        XCTAssertNil(access.grants.grant(covering: try query([token, bank])), "Agents.kdbx is closed")
        XCTAssertNil(access.grants.grant(covering: try query([token])))
        XCTAssertEqual(access.grants.grant(covering: try query([bank])), "7 days, this project", "Personal.kdbx's own part still is")
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 1, "its grant is still in its file")
        // Its switch off: the item is not reachable, and nothing is delivered.
        await turn(session, personal.path, false)
        XCTAssertNil(access.grants.grant(covering: try query([bank])))
        let off = await access.broker.handle(try use([personalRef]), from: caller())
        XCTAssertNil(off.secrets?.first?.value)
        XCTAssertEqual(windows.shown, 1)
    }

    // MARK: e. One copy's grant never covers the other copy's item

    func testAGrantInOneCopyNeverCoversTheSameItemOfTheOtherCopy() async throws {
        let session = try await bothOpen()
        session.lock()
        try FileManager.default.copyItem(at: agents, to: copy)
        session.databaseURL = copy
        session.lock()
        session.passwordDraft = "agents-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking }, "the copy unlocks")
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertEqual(Set(session.agentOpenDatabases), [agents.path, copy.path])
        // The copy shares nothing, so only Agents.kdbx serves the item; the copy holds a grant naming the same UUID and
        // field, for this agent, project and program.
        await withCheckedContinuation { continuation in
            session.setFolderSharedWithAgents([agentsFolder], false, in: copy.path) { _ in continuation.resume() }
        }
        let (access, windows) = try access(session) { $0.allow() }
        let token = try XCTUnwrap(session.agentSharedItems().first { $0.title == agentsTitle })
        XCTAssertEqual(token.database, agents.path)
        let request = try use([agentsRef])
        guard case .bound(let program) = AgentProgramRule.bind(
            program: request.program, argv: request.argv ?? [], cwd: projectURL.path, project: projectURL.path, environment: .ordinary, added: [:]
        ) else { return XCTFail("the script binds") }
        let planted = AgentGrant(
            mac: "test-mac", created: Date(), length: .days30, session: nil, kind: .use, agent: caller().grantIdentity, agentName: "Claude Code",
            project: projectURL.path, program: program, secrets: [AgentGrantSecret(item: token.id, field: ["password"], delivery: .env, name: "A")],
            labels: ["\(agentsFolder)/\(agentsTitle) › password"]
        )
        await withCheckedContinuation { continuation in session.changeAgentGrants(in: copy.path, { $0.add(planted) }) { _ in continuation.resume() } }
        XCTAssertEqual(session.agentGrants(in: copy.path)?.all.count, 1)
        let asked = await access.broker.handle(request, from: caller())
        XCTAssertEqual(asked.by, "once")
        XCTAssertEqual(windows.shown, 1, "the copy's grant does not cover Agents.kdbx's item")
        // The same grant in Agents.kdbx itself does: only the database differs.
        await withCheckedContinuation { continuation in session.changeAgentGrants(in: agents.path, { $0.add(planted) }) { _ in continuation.resume() } }
        let covered = await access.broker.handle(request, from: caller())
        XCTAssertEqual(covered.by, "30 days, this project")
        XCTAssertEqual(windows.shown, 1)
    }

    // MARK: f. Revoking one leaves the other; the pane lists both under their databases

    func testRevokingOneLeavesTheOtherAndThePaneListsBothByDatabase() async throws {
        let (session, access, windows) = try await approvedOverBoth()
        access.refreshStanding()
        XCTAssertEqual(Set(access.standingByDatabase.map(\.database)), [agents.path, personal.path])
        XCTAssertEqual(access.standingByDatabase.map(\.grants.count), [1, 1])
        XCTAssertEqual(access.standing.count, 2)
        let agentsGrant = try XCTUnwrap(access.standingByDatabase.first { $0.database == agents.path }?.grants.first)
        access.revoke(agentsGrant, in: agents.path)
        await session.savesSettled()
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 0, "removed from its own file")
        XCTAssertEqual(try grantsOnDisk(agents).revoked.map(\.id), [agentsGrant.id])
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 1, "the other one stays")
        XCTAssertEqual(access.standingByDatabase.map(\.database), [personal.path])
        let personalAlone = await access.broker.handle(try use([personalRef]), from: caller())
        XCTAssertEqual(personalAlone.by, "7 days, this project")
        XCTAssertEqual(windows.shown, 1)
    }

    // MARK: g. Revoke All

    func testRevokeAllRemovesEveryOpenDatabasesGrantsAndSaysWhichWereLocked() async throws {
        let (session, access, windows) = try await approvedOverBoth()
        // Revoke All with both open: both files, nothing locked.
        access.revokeAll()
        await session.savesSettled()
        try await until({ access.revokeAllResult != nil }, "Revoke All says what it did")
        XCTAssertEqual(access.revokeAllResult, "Removed from 2 databases.")
        for url in [agents!, personal!] {
            XCTAssertEqual(try grantsOnDisk(url).all.count, 0, url.lastPathComponent)
            XCTAssertEqual(try grantsOnDisk(url).revoked.count, 1, "recorded as revoked in \(url.lastPathComponent)")
        }
        // Approved again, then Agents.kdbx closed: Revoke All reaches Personal.kdbx and says Agents.kdbx is locked.
        _ = await access.broker.handle(try both, from: caller())
        XCTAssertEqual(windows.shown, 2)
        await session.savesSettled()
        try await closeAgents(session)
        XCTAssertEqual(access.revokeAllQuestion, "Every standing permission in the open databases ends, those given on other Macs too. 1 database is locked and will not be changed.")
        access.revokeAll()
        await session.savesSettled()
        try await until({ access.revokeAllResult != nil }, "Revoke All says what it did")
        XCTAssertEqual(access.revokeAllResult, "Removed from 1 database. 1 database is locked and was not changed; unlock it and choose Revoke All again.")
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 0)
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 1, "the closed database's file is not touched")
        // It opens: its grant is in force.
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        try await until({ session.agentOpenDatabases.count == 2 }, "Agents.kdbx opens")
        let agentsAlone = await access.broker.handle(try use([agentsRef]), from: caller())
        XCTAssertEqual(agentsAlone.by, "7 days, this project")
        XCTAssertEqual(windows.shown, 2)
    }

    func testRevokeAllWordsWhatItDid() {
        XCTAssertEqual(AgentAccess.revokeAllText(removed: 2, failed: [], closed: 0), "Removed from 2 databases.")
        XCTAssertEqual(AgentAccess.revokeAllText(removed: 1, failed: [], closed: 2),
                       "Removed from 1 database. 2 databases are locked and were not changed; unlock them and choose Revoke All again.")
        XCTAssertEqual(AgentAccess.revokeAllText(removed: 1, failed: ["Personal.kdbx"], closed: 0),
                       "Removed from 1 database. “Personal.kdbx” could not be written: choose Revoke All again.")
    }

    // MARK: h. One of the two writes fails

    func testAFailedWriteOfOneFileStillLetsTheUseThroughAndAsksNextTime() async throws {
        let session = try await bothOpen()
        await session.savesSettled()
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: personal.path)
        let (access, windows) = try access(session) { $0.allow(for: .days7) }
        let first = await access.broker.handle(try both, from: caller())
        XCTAssertEqual(first.secrets?.map(\.value), [agentsValue, personalValue], "the owner's answer for this request")
        await session.savesSettled()
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: personal.path)
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 1, "the other grant exists")
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 0, "the failed one does not")
        XCTAssertNil(session.agentGrants(in: personal.path)?.all.first)
        let bank = try XCTUnwrap(try onDisk(personal, "personal-pw").entries.first { $0.title == personalTitle })
        XCTAssertFalse(try grantsOnDisk(agents).all.contains { $0.secrets.contains { $0.item == bank.id } }, "not written into Agents.kdbx instead")
        windows.choose = { $0.allow() }
        let next = await access.broker.handle(try both, from: caller())
        XCTAssertEqual(windows.shown, 2, "the next request asks")
        XCTAssertEqual(next.by, "once")
        let agentsAlone = await access.broker.handle(try use([agentsRef]), from: caller())
        XCTAssertEqual(agentsAlone.by, "7 days, this project")
    }

    // MARK: i. Ending

    func testAgentAccessOffEndsTheSessionGrantsOfBothFilesAndOfAClosedOneWhenItOpens() async throws {
        let (session, access, _) = try await approvedOverBoth(length: .session)
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 1)
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 1)
        access.setEnabled(false)
        await session.savesSettled()
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 0)
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 0)

        // Again, with Agents.kdbx closed when access is turned off: its file has them removed when it opens.
        access.setEnabled(true)
        _ = await access.broker.handle(try both, from: caller())
        await session.savesSettled()
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 1)
        try await closeAgents(session)
        access.setEnabled(false)
        await session.savesSettled()
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 0)
        XCTAssertEqual(try grantsOnDisk(agents).all.count, 1, "closed: not written yet")
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        try await until({ (try? self.grantsOnDisk(self.agents).all.count) == 0 }, "removed when Agents.kdbx opens")
    }

    // MARK: j. A grant write into a database switched off at write time

    func testAGrantWriteIntoADatabaseSwitchedOffIsRefused() async throws {
        let session = try await bothOpen()
        let bank = try XCTUnwrap(session.agentSharedItems().first { $0.title == personalTitle })
        let grant = AgentGrant(
            mac: "test-mac", created: Date(), length: .days7, session: nil, kind: .use, agent: caller().grantIdentity, agentName: "Claude Code",
            project: projectURL.path, program: nil, secrets: [AgentGrantSecret(item: bank.id, field: ["password"], delivery: .env, name: "A")],
            labels: []
        )
        await turn(session, personal.path, false)
        let written = await withCheckedContinuation { continuation in
            session.changeAgentGrants(in: personal.path, { $0.add(grant) }) { continuation.resume(returning: $0) }
        }
        XCTAssertFalse(written)
        await session.savesSettled()
        XCTAssertTrue(try grantsOnDisk(personal).isEmpty)
        // A removal is not refused.
        let removed = await withCheckedContinuation { continuation in
            session.changeAgentGrants(in: personal.path, { $0.removeAll { _ in true } }) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(removed)
        // With the switch on, the same write lands.
        await turn(session, personal.path, true)
        let landed = await withCheckedContinuation { continuation in
            session.changeAgentGrants(in: personal.path, { $0.add(grant) }) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(landed)
        XCTAssertEqual(try grantsOnDisk(personal).all.map(\.id), [grant.id])
    }

    // MARK: k. Outside the default database

    func testARequestOutsideTheDefaultDatabaseIsOfferedTheLastingChoice() async throws {
        let session = try await bothOpen()
        session.chooseAgentDatabase(agents.path)
        let (access, windows) = try access(session) { $0.allow(for: .days7) }
        _ = await access.broker.handle(try use([personalRef]), from: caller())
        XCTAssertEqual(windows.prompts.map(\.lasting), [.offered])
        await session.savesSettled()
        XCTAssertEqual(try grantsOnDisk(personal).all.count, 1, "kept in the item's own database")
        XCTAssertTrue(try grantsOnDisk(agents).isEmpty, "not in the default database")
        let again = await access.broker.handle(try use([personalRef]), from: caller())
        XCTAssertEqual(again.by, "7 days, this project")
        XCTAssertEqual(windows.shown, 1)
    }
}

@MainActor
private final class AlwaysConfirmsGrants: OwnerConfirmation {
    func confirm(reason: String) async -> Bool { true }
    func cancel() {}
}
#endif
