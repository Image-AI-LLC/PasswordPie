#if PP_DIRECT
import AppKit
import Combine
@testable import PasswordPieAgent
@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// "Agents may use this database" (docs/ONE_COPY.md, "The switch"; docs/AGENTS.md, "The agents database and a Mac nobody
/// sits at"): the agents database serves agents only while its own switch is on. Real database files, the real session,
/// broker, grant store and save store; a window that answers by itself, or not at all.
@MainActor
final class AgentSwitchTests: XCTestCase {
    private var directory: URL!
    private var socketFolder: URL!
    private var personal: URL!
    private var agents: URL!
    private var cancellables: Set<AnyCancellable> = []
    private let agentsValue = "switch-agents-value-5521"
    private let personalValue = "switch-personal-value-6630"
    /// The agent preferences. The Touch ID ones are read from `UserDefaults.standard`, so the tests write them there.
    private let defaults = VaultSession.agentDefaults

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-switch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketFolder = URL(fileURLWithPath: "/tmp").appendingPathComponent("ppw-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: socketFolder, withIntermediateDirectories: true)
        personal = directory.appendingPathComponent("Personal.kdbx")
        agents = directory.appendingPathComponent("Agents.kdbx")
        setenv("PASSWORDPIE_DB", agents.path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        for url in [personal!, agents!] { UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(url.path)") }
        clearPreferences()
        // The migration is its own tests' business: elsewhere it has run.
        defaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
    }

    override func tearDownWithError() throws {
        cancellables = []
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        for url in [personal!, agents!] {
            for key in ["touchIDDeclined", "touchIDEnabled", "touchIDUnlockedAt", "touchIDStale"] {
                UserDefaults.standard.removeObject(forKey: "\(key).\(url.path)")
            }
        }
        clearPreferences()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: socketFolder)
    }

    private func clearPreferences() {
        defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        defaults.removeObject(forKey: VaultSession.agentDatabaseKey)
        defaults.removeObject(forKey: VaultSession.agentKeepUnlockedKey)
        defaults.removeObject(forKey: VaultSession.agentHintsKey)
    }

    /// Writes the hint preference by hand, as any program of the user could.
    private func setHint(_ path: String, _ on: Bool) {
        var hints = VaultSession.storedAgentHints
        hints[path] = on
        defaults.set(hints, forKey: VaultSession.agentHintsKey)
    }

    // MARK: Databases

    private func entry(_ title: String, in folder: [String], password: String) -> VaultEntry {
        var entry = VaultEntry(groupPath: folder)
        entry.title = title
        entry.password = password
        return entry
    }

    /// Agents.kdbx alone, current and unlocked, with Agents/Token. Nothing turned, nothing shared.
    private func oneDatabase() -> VaultSession {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "agents-pw"
        session.confirmDraft = "agents-pw"
        session.unlock()
        session.saveEditing(entry("Token", in: ["Agents"], password: agentsValue))
        return session
    }

    /// Agents.kdbx (Agents/Token) made first, then Personal.kdbx (Agents/Token, Personal/Bank), which is current and the
    /// only one open. Nothing turned, nothing shared.
    private func twoDatabases() -> VaultSession {
        let session = oneDatabase()
        session.lock()
        session.databaseURL = personal
        session.lock()
        session.passwordDraft = "personal-pw"
        session.confirmDraft = "personal-pw"
        session.unlock()
        session.saveEditing(entry("Token", in: ["Agents"], password: personalValue))
        session.saveEditing(entry("Bank", in: ["Personal"], password: "bank-pw-1"))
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

    /// Locks and unlocks the current database again, as the next launch would.
    private func reopen(_ session: VaultSession, _ password: String) async throws {
        session.lock()
        session.passwordDraft = password
        session.unlock()
        try await until({ !session.locked && !session.unlocking }, "unlocked again")
    }

    /// Writes the file's custom data directly, as another Mac's copy or an older version would have left it.
    @discardableResult
    private func plant(_ session: VaultSession, _ path: String, _ edit: @escaping (inout [String: String]) -> Void) async -> Bool {
        await withCheckedContinuation { continuation in
            session.changeDatabase(at: path, { vault in
                edit(&vault.customData)
                return true
            }) { continuation.resume(returning: $0) }
        }
    }

    private func shareFolder(_ folder: [String]) -> (inout [String: String]) -> Void {
        { data in
            var sharing = AgentSharing(customData: data)
            sharing.set(folder: folder, shared: true)
            sharing.write(into: &data)
        }
    }

    @discardableResult
    private func turn(_ session: VaultSession, _ path: String, _ on: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            session.setAgentsMayUse(path, on) { continuation.resume(returning: $0) }
        }
    }

    private func onDisk(_ url: URL, _ password: String) throws -> Vault {
        try KDBX.load(data: try Data(contentsOf: url), password: password, keyFile: nil)
    }

    private func listID(_ session: VaultSession, _ title: String, in database: String? = nil) throws -> UUID {
        try XCTUnwrap(session.entries.first { $0.title == title && (database == nil || session.databaseName(of: $0.id) == database) }?.id)
    }

    private func grant(mac: String) -> AgentGrant {
        AgentGrant(
            mac: mac, created: Date(), length: .days7, session: nil, kind: .use, agent: "com.anthropic.claude-code", agentName: "Claude Code",
            project: "/tmp/project", program: nil, secrets: [AgentGrantSecret(item: UUID(), field: ["password"], delivery: .env, name: "T")],
            labels: ["Agents/Token › password"]
        )
    }

    // MARK: Through the broker

    private func project() throws -> URL {
        let project = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try "#!/bin/sh\necho deploy\n".write(to: project.appendingPathComponent("Scripts/deploy.sh"), atomically: true, encoding: .utf8)
        return project
    }

    private func use(_ project: URL) -> AgentRequest {
        var request = AgentRequest(type: .use, id: 1)
        request.secrets = [AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .env)]
        request.program = project.appendingPathComponent("Scripts/deploy.sh").path
        request.argv = ["Scripts/deploy.sh"]
        request.masking = true
        request.wait = 0
        request.environment = []
        return request
    }

    private func caller(in project: URL) -> AgentCaller {
        let agent = AgentProcess(pid: 10, startTime: 1, path: "/usr/local/bin/claude", name: "Claude Code")
        return AgentCaller(cli: AgentProcess(pid: 11, startTime: 2, path: "/x/passwordpie", name: "passwordpie"), chain: [agent],
                           agent: agent, sessionKey: "agent:10:1", cwd: project.path, project: project.path)
    }

    private final class Windows {
        var shown = 0
        var closed = 0
    }

    /// Agent access over the session, wired as the app wires it. `choose` answers a window, or leaves it open.
    private func access(_ session: VaultSession, choose: @escaping (AgentApprovalModel) -> Void) throws -> (AgentAccess, Windows) {
        let suite = "agent-switch-test-\(UUID().uuidString)"
        let suiteDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { suiteDefaults.removePersistentDomain(forName: suite) }
        let windows = Windows()
        let approver = AgentApprovalController(confirmation: SwitchTestConfirms(), lasting: AgentLastingOptions(
            hasPremium: { true }, showPremium: {}, lastLength: { .days7 }, rememberLength: { _ in }
        ), show: { model in
            windows.shown += 1
            DispatchQueue.main.async { choose(model) }
            return { windows.closed += 1 }
        })
        let access = AgentAccess(
            session: session, defaults: suiteDefaults, socketPath: socketFolder.appendingPathComponent("w.sock").path,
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

    // MARK: Off without a record

    /// No record: off. What the file shares is not served, a request answers `not-available`, nothing can be shared, and
    /// the database is not "locked": nothing waits for it.
    func testWithoutARecordNothingIsServedAndNothingCanBeShared() async throws {
        let session = oneDatabase()
        let path = agents.path
        await plant(session, path, shareFolder(["Agents"]))
        XCTAssertFalse(AgentDatabaseAccess(customData: try onDisk(agents, "agents-pw").customData).hasRecord)
        XCTAssertFalse(session.agentsMayUse(path))
        XCTAssertFalse(session.agentVaultLocked, "open: not locked, so no request waits and no lock screen shows")
        XCTAssertFalse(session.agentDatabaseNeedsUnlock)
        XCTAssertEqual(session.agentSharedItems(), [])
        let token = try listID(session, "Token")
        XCTAssertFalse(session.canShareWithAgents(token), "the details show no Share with Agents")
        XCTAssertFalse(session.isSharedWithAgents(token))
        XCTAssertNil(session.agentSharedFolder(of: token))
        XCTAssertEqual(session.agentFolders(in: path), [])
        XCTAssertEqual(session.agentSharedEntries(in: path), [])
        XCTAssertNil(session.agentGrants(in: path))
        XCTAssertNil(session.agentCustomData)
        let before = try onDisk(agents, "agents-pw").customData
        var written = true
        session.setSharedWithAgents(token, true) { written = $0 }
        XCTAssertFalse(written)
        session.setFolderSharedWithAgents(["Personal"], true) { written = $0 }
        XCTAssertFalse(written)
        await session.savesSettled()
        XCTAssertEqual(try onDisk(agents, "agents-pw").customData, before, "nothing was shared")

        let project = try project()
        let (access, windows) = try access(session) { $0.allow() }
        let answer = await access.broker.handle(use(project), from: caller(in: project))
        XCTAssertEqual(answer.code, AgentErrorCode.notAvailable.rawValue)
        XCTAssertNil(answer.secrets)
        var list = AgentRequest(type: .list, id: 2)
        list.wait = 0
        let listed = await access.broker.handle(list, from: caller(in: project))
        XCTAssertEqual(listed.items ?? [], [])
        XCTAssertEqual(windows.shown, 0, "nobody was asked")

        // Turned on: the same file serves what it shares.
        let turned = await turn(session, path, true)
        XCTAssertTrue(turned)
        XCTAssertTrue(session.agentsMayUse(path))
        XCTAssertTrue(AgentDatabaseAccess(customData: try onDisk(agents, "agents-pw").customData).enabled, "kept in the file")
        XCTAssertTrue(session.canShareWithAgents(token))
        try await until({ access.broker.vault.agentSharedItems().count == 1 }, "served")
        let served = await access.broker.handle(use(project), from: caller(in: project))
        XCTAssertEqual(served.secrets?.first?.value, agentsValue)
    }

    /// A record this version cannot read is off, and stays in the file as it is.
    func testAnUnreadableRecordIsOffAndLeftInTheFile() async throws {
        let session = oneDatabase()
        let path = agents.path
        let future = #"{"at":1765400000,"enabled":true,"version":2}"#
        await plant(session, path) { data in
            data[AgentDatabaseAccess.customDataKey] = future
            self.shareFolder(["Agents"])(&data)
        }
        XCTAssertFalse(session.agentsMayUse(path))
        XCTAssertEqual(session.agentSharedItems(), [])
        XCTAssertEqual(session.agentHint(path), false)
        let turned = await turn(session, path, true)
        XCTAssertFalse(turned, "not turned over a record this version cannot read")
        let turnedOff = await turn(session, path, false)
        XCTAssertFalse(turnedOff)
        // Another write of the file keeps it as it is.
        await plant(session, path) { $0["Other"] = "x" }
        XCTAssertEqual(try onDisk(agents, "agents-pw").customData[AgentDatabaseAccess.customDataKey], future)
        XCTAssertFalse(session.agentsMayUse(path))
        XCTAssertEqual(session.agentSharedItems(), [])
    }

    // MARK: Preferences turn nothing on

    /// The hint, the migration flag and the agents database preference are this Mac's preferences, which any program of
    /// the user can write. None of them turns a switch on.
    func testWritingThePreferencesTurnsNothingOn() async throws {
        let path = agents.path
        // A hint that says on, for a database whose file has no record.
        setHint(path, true)
        let session = oneDatabase()
        await plant(session, path, shareFolder(["Agents"]))
        XCTAssertFalse(session.agentsMayUse(path), "a hint is never authority")
        XCTAssertEqual(session.agentSharedItems(), [])
        XCTAssertEqual(session.agentHint(path), false, "rewritten from the file")
        // Rewritten again while the database is open: still off.
        setHint(path, true)
        XCTAssertFalse(session.agentsMayUse(path), "a hint is never authority")
        XCTAssertEqual(session.agentSharedItems(), [])

        // The agents database preference names a database that already has an off record; the migration flag is removed,
        // and agent access is on, with sharing in the file.
        await turn(session, path, true)
        await turn(session, path, false)
        session.lock()
        session.databaseURL = personal
        session.lock()
        session.passwordDraft = "personal-pw"
        session.confirmDraft = "personal-pw"
        session.unlock()
        _ = await unlockAlongside(session, path, "agents-pw")
        defaults.set(path, forKey: VaultSession.agentDatabaseKey)
        session.agentDatabaseChoice = path
        session.agentAccessOn = true
        setHint(path, true)
        defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        await plant(session, path) { $0["Nudge"] = "1" }
        try await until({ self.defaults.bool(forKey: VaultSession.agentSwitchMigratedKey) }, "the migration decided")
        XCTAssertEqual(session.agentDatabasePath, path)
        XCTAssertFalse(session.agentsMayUse(path), "an off record stays off")
        XCTAssertFalse(try XCTUnwrap(AgentAccessRecord(text: try onDisk(agents, "agents-pw").customData[AgentDatabaseAccess.customDataKey])).enabled)
        XCTAssertEqual(session.agentSharedItems(), [])
    }

    /// A Mac where agent access was never used: the migration turns nothing on, and once it has run no preference does.
    func testAFreshInstallTurnsNothingOnAndTheMigrationRunsOnce() async throws {
        let path = agents.path
        let session = oneDatabase()
        defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        try await reopen(session, "agents-pw")
        try await until({ self.defaults.bool(forKey: VaultSession.agentSwitchMigratedKey) }, "the migration decided")
        XCTAssertFalse(session.agentsMayUse(path))
        XCTAssertFalse(AgentDatabaseAccess(customData: try onDisk(agents, "agents-pw").customData).hasRecord, "nothing written")

        // Later agent access is turned on and the file shares something: the migration does not run again.
        session.agentAccessOn = true
        await plant(session, path, shareFolder(["Agents"]))
        try await reopen(session, "agents-pw")
        await Task.yield()
        try await Task.sleep(nanoseconds: 100_000_000)
        await session.savesSettled()
        XCTAssertFalse(session.agentsMayUse(path))
        // Sharing with no record after the migration: written off explicitly, never on.
        let record = AgentDatabaseAccess(customData: try onDisk(agents, "agents-pw").customData)
        XCTAssertTrue(record.hasRecord, "an explicit off record")
        XCTAssertFalse(record.enabled)
        XCTAssertEqual(session.agentSharedItems(), [])
    }

    // MARK: The migration

    /// Today's agents database keeps serving agents where they were in use: agent access on, or anything of theirs in the
    /// file (something shared, a standing permission, a waiting save).
    func testTheMigrationTurnsOnTodaysAgentsDatabaseWhereAgentsWereInUse() async throws {
        let proposal = AgentProposal(
            id: "AAAA0001", created: Date(), mac: "m", agent: "a", agentName: "Claude Code", signature: "s", project: "/tmp/p", reason: nil,
            via: nil, item: nil, folder: ["Agents"], title: "New", field: .password, change: .newItem, value: Data("PLANTED-1".utf8)
        )
        let cases: [(String, Bool, (inout [String: String]) -> Void)] = [
            ("agent access on, nothing in the file", true, { _ in }),
            ("something shared", false, shareFolder(["Agents"])),
            ("a standing permission", false, { data in
                var grants = AgentGrants()
                grants.add(self.grant(mac: "other-mac"))
                grants.write(into: &data)
            }),
            ("a waiting save", false, { data in AgentProposals([proposal]).write(into: &data) }),
        ]
        for (index, (what, accessOn, edit)) in cases.enumerated() {
            let url = directory.appendingPathComponent("case\(index).kdbx")
            setenv("PASSWORDPIE_DB", url.path, 1)
            UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(url.path)")
            defaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
            let session = VaultSession(writes: .inline)
            session.restore()
            session.passwordDraft = "pw"
            session.confirmDraft = "pw"
            session.unlock()
            await plant(session, url.path, edit)
            session.agentAccessOn = accessOn
            defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
            try await reopen(session, "pw")
            try await until({ self.defaults.bool(forKey: VaultSession.agentSwitchMigratedKey) }, "the migration decided: \(what)")
            XCTAssertTrue(session.agentsMayUse(url.path), what)
            XCTAssertTrue(AgentDatabaseAccess(customData: try onDisk(url, "pw").customData).enabled, "written into the file: \(what)")
            XCTAssertEqual(session.agentHint(url.path), true, what)
            session.lock()
            UserDefaults.standard.removeObject(forKey: "touchIDDeclined.\(url.path)")
            defaults.removeObject(forKey: VaultSession.agentHintsKey)
        }
    }

    /// A personal database that shared before a separate agents database was chosen gets an explicit off record, so its
    /// old ticks do not come back when a preference names it later.
    func testTheMigrationWritesOffIntoAnotherDatabaseWithOldSharingAndItStaysOff() async throws {
        let session = twoDatabases()
        await plant(session, personal.path, shareFolder(["Agents"]))
        session.chooseAgentDatabase(agents.path)
        session.agentAccessOn = true
        defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        try await reopen(session, "personal-pw")
        // Not decided while today's agents database is closed.
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(defaults.bool(forKey: VaultSession.agentSwitchMigratedKey))
        XCTAssertFalse(AgentDatabaseAccess(customData: try onDisk(personal, "personal-pw").customData).hasRecord)
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        try await until({ self.defaults.bool(forKey: VaultSession.agentSwitchMigratedKey) }, "the migration decided")
        XCTAssertTrue(session.agentsMayUse(agents.path), "agent access was on: today's agents database stays in use")
        XCTAssertFalse(session.agentsMayUse(personal.path))
        let personalRecord = AgentDatabaseAccess(customData: try onDisk(personal, "personal-pw").customData)
        XCTAssertTrue(personalRecord.hasRecord, "an explicit off record")
        XCTAssertFalse(personalRecord.enabled)

        // The preference later names the personal database, and the flag is removed: it stays off.
        session.chooseAgentDatabase(personal.path)
        defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        await plant(session, personal.path) { $0["Nudge"] = "1" }
        try await until({ self.defaults.bool(forKey: VaultSession.agentSwitchMigratedKey) }, "the migration decided again")
        XCTAssertEqual(session.agentDatabasePath, personal.path)
        XCTAssertFalse(session.agentsMayUse(personal.path))
        XCTAssertEqual(session.agentSharedItems(), [], "the old ticks do not come back")
        XCTAssertFalse(session.canShareWithAgents(try listID(session, "Bank")))
    }

    // MARK: After the migration

    /// Writes the file's custom data while it is closed, as another Mac's older copy would have left it.
    private func plantClosed(_ url: URL, _ password: String, _ edit: (inout [String: String]) -> Void) throws {
        var vault = try onDisk(url, password)
        edit(&vault.customData)
        try KDBX.save(vault: &vault, password: password).write(to: url)
    }

    /// A database that opens after this Mac's migration, with old sharing and no record, gets an explicit off record, so a
    /// rewritten preference cannot have the migration turn it on later.
    func testADatabaseWithOldSharingThatOpensAfterTheMigrationIsWrittenOff() async throws {
        let session = twoDatabases()
        session.lock()
        try plantClosed(personal, "personal-pw", shareFolder(["Agents"]))
        XCTAssertFalse(AgentDatabaseAccess(customData: try onDisk(personal, "personal-pw").customData).hasRecord)
        // The migration, with only today's agents database open and agent access on.
        defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        session.agentAccessOn = true
        session.selectDatabase(agents.path)
        session.passwordDraft = "agents-pw"
        session.unlock()
        try await until({ !session.locked && !session.unlocking }, "the agents database unlocks")
        try await until({ self.defaults.bool(forKey: VaultSession.agentSwitchMigratedKey) }, "the migration decided")
        XCTAssertEqual(session.openDatabasePaths, [agents.path])
        XCTAssertTrue(session.agentsMayUse(agents.path))

        // The personal database opens later.
        _ = await unlockAlongside(session, personal.path, "personal-pw")
        try await until({ AgentDatabaseAccess(customData: (try? self.onDisk(self.personal, "personal-pw").customData) ?? [:]).hasRecord },
                        "an off record is written into the file")
        XCTAssertFalse(AgentDatabaseAccess(customData: try onDisk(personal, "personal-pw").customData).enabled)

        // The flag removed, the preference naming it, agent access on: it stays off and serves nothing.
        session.chooseAgentDatabase(personal.path)
        defaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        await plant(session, personal.path) { $0["Nudge"] = "1" }
        try await until({ self.defaults.bool(forKey: VaultSession.agentSwitchMigratedKey) }, "the migration decided again")
        XCTAssertEqual(session.agentDatabasePath, personal.path)
        XCTAssertFalse(session.agentsMayUse(personal.path))
        XCTAssertEqual(session.agentSharedItems(), [])
    }

    /// A database with nothing of agents in it that opens after the migration is not written to.
    func testADatabaseWithNoAgentDataThatOpensAfterTheMigrationIsNotWritten() async throws {
        let session = twoDatabases()
        let before = try Data(contentsOf: agents)
        let modified = try FileManager.default.attributesOfItem(atPath: agents.path)[.modificationDate] as? Date
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertEqual(session.openDatabasePaths, [personal.path, agents.path])
        try await Task.sleep(nanoseconds: 300_000_000)
        await session.savesSettled()
        XCTAssertEqual(try Data(contentsOf: agents), before, "not written")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: agents.path)[.modificationDate] as? Date, modified)
        XCTAssertFalse(AgentDatabaseAccess(customData: try onDisk(agents, "agents-pw").customData).hasRecord)
    }

    // MARK: Turning it off

    /// Off removes every standing permission the file holds, of every Mac, in the same write, recorded as revoked; and
    /// withdraws a window that is open, so the request waiting on it gets no value.
    func testTurningItOffRemovesTheFilesGrantsAndWithdrawsAnOpenWindow() async throws {
        let session = oneDatabase()
        let path = agents.path
        await turn(session, path, true)
        session.setFolderSharedWithAgents(["Agents"], true)
        let (mine, theirs) = (grant(mac: "test-mac"), grant(mac: "other-mac"))
        await plant(session, path) { data in
            var grants = AgentGrants(customData: data)
            grants.add(mine)
            grants.add(theirs)
            grants.write(into: &data)
        }
        let item = try XCTUnwrap(session.agentSharedItems().first)
        let project = try project()
        let (access, windows) = try access(session) { _ in }
        // Left alone, the window would be withdrawn by its own timeout: well after the wait below.
        access.broker.approvalSeconds = 20
        let pending = Task { await access.broker.handle(self.use(project), from: self.caller(in: project)) }
        defer { pending.cancel() }
        try await until({ windows.shown == 1 }, "the window is up")

        let turned = await turn(session, path, false)
        XCTAssertTrue(turned)
        try await until({ windows.closed == 1 }, "the window is withdrawn when the switch turns off", seconds: 5)
        let answer = await pending.value
        XCTAssertNil(answer.secrets, "no value for a request whose window was open")
        XCTAssertNotNil(answer.code)
        XCTAssertEqual(windows.closed, 1, "the window was withdrawn")
        XCTAssertNil(session.agentSecret(item, field: .password), "a request resolved before gets nothing")

        let file = try onDisk(agents, "agents-pw")
        XCTAssertFalse(AgentDatabaseAccess(customData: file.customData).enabled)
        let grants = AgentGrants(customData: file.customData)
        XCTAssertEqual(grants.all, [], "every Mac's grants are gone")
        XCTAssertEqual(Set(grants.revoked.map(\.id)), [mine.id, theirs.id], "recorded as revoked, so another copy cannot bring them back")
        XCTAssertTrue(AgentSharing(customData: file.customData).isShared(folder: ["Agents"]), "what is shared stays ticked")

        // On again: what is shared serves again, and asks; no grant came back.
        await turn(session, path, true)
        XCTAssertEqual(session.agentGrants(in: path)?.all, [])
        try await until({ !session.agentSharedItems().isEmpty }, "served again")
    }

    /// A standing permission that reached the file while its switch was off (a copy merged in) does not come alive when
    /// the switch is turned on: turning on from off removes what the file holds, recorded as revoked.
    func testTurningItOnFromOffRemovesGrantsThatArrivedWhileItWasOff() async throws {
        let session = oneDatabase()
        let path = agents.path
        await turn(session, path, true)
        await turn(session, path, false)
        let (mine, theirs) = (grant(mac: "test-mac"), grant(mac: "other-mac"))
        let planted = await plant(session, path) { data in
            var grants = AgentGrants(customData: data)
            grants.add(mine)
            grants.add(theirs)
            grants.write(into: &data)
        }
        XCTAssertTrue(planted)
        XCTAssertEqual(Set(AgentGrants(customData: try onDisk(agents, "agents-pw").customData).all.map(\.id)), [mine.id, theirs.id])

        let turned = await turn(session, path, true)
        XCTAssertTrue(turned)
        XCTAssertTrue(session.agentsMayUse(path))
        XCTAssertEqual(session.agentGrants(in: path)?.all, [], "nothing lets a request through without asking")
        let file = try onDisk(agents, "agents-pw")
        XCTAssertTrue(AgentDatabaseAccess(customData: file.customData).enabled)
        let grants = AgentGrants(customData: file.customData)
        XCTAssertEqual(grants.all, [], "every Mac's grants are gone from the file")
        XCTAssertTrue(Set(grants.revoked.map(\.id)).isSuperset(of: [mine.id, theirs.id]), "recorded as revoked")
    }

    // MARK: The hint

    /// One preference: an entry written each time a database opens and each time its switch turns, dropped when the
    /// database leaves the list; an entry of a path not in the list is dropped at the next publish, so it never grows
    /// past the list.
    func testTheHintFollowsTheFileAndLeavesWithTheDatabase() async throws {
        let session = twoDatabases()
        XCTAssertEqual(session.agentHint(personal.path), false, "written on open")
        XCTAssertEqual(session.agentHint(agents.path), false, "a listed database that is not open keeps its entry")
        var hints = VaultSession.storedAgentHints
        hints.removeValue(forKey: agents.path)
        hints["/nowhere/unlisted.kdbx"] = true
        defaults.set(hints, forKey: VaultSession.agentHintsKey)
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        XCTAssertEqual(session.agentHint(agents.path), false)
        XCTAssertNil(session.agentHint("/nowhere/unlisted.kdbx"), "a path not in the list is dropped")
        await turn(session, agents.path, true)
        XCTAssertEqual(session.agentHint(agents.path), true, "written on a change")
        await turn(session, agents.path, false)
        XCTAssertEqual(session.agentHint(agents.path), false)
        session.lock()
        XCTAssertEqual(session.agentHint(agents.path), false, "kept while locked: it is still in the list")
        // Forgotten while not open: nothing is published, the entry goes with the database at once.
        session.forgetDatabase(agents.path)
        XCTAssertNil(session.agentHint(agents.path), "removed with the database")
        XCTAssertEqual(session.agentHint(personal.path), false)
        XCTAssertEqual(Set(VaultSession.storedAgentHints.keys), [personal.path], "one entry per listed database, no more")
    }

    // MARK: Keep unlocked

    func testKeepUnlockedIsNotInForceWithTheSwitchOff() async throws {
        let session = oneDatabase()
        let path = agents.path
        session.agentAccessOn = true
        session.setKeepAgentDatabaseUnlocked(true)
        XCTAssertFalse(session.keepsAgentDatabaseUnlocked, "off without a record")
        await turn(session, path, true)
        XCTAssertTrue(session.keepsAgentDatabaseUnlocked)
        await turn(session, path, false)
        XCTAssertFalse(session.keepsAgentDatabaseUnlocked)
    }

    // MARK: Saves

    /// A save while the switch is off is refused before anything is proposed or any window opens, also the approval an
    /// MCP save asks for before its command runs.
    func testASaveIsRefusedWithTheSwitchOffAndNothingIsWritten() async throws {
        let session = oneDatabase()
        let path = agents.path
        await turn(session, path, true)
        session.setFolderSharedWithAgents(["Agents"], true)
        await turn(session, path, false)
        let before = try onDisk(agents, "agents-pw")
        let project = try project()
        let (access, windows) = try access(session) { $0.allow() }
        func save(command: Bool, _ ref: String) async -> AgentResponse {
            var request = AgentRequest(type: .save, id: 3)
            request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
            if command {
                request.argv = ["openssl", "rand", "-hex", "32"]
                request.program = "/usr/bin/openssl"
                request.commandSeconds = 120
                request.client = "mcp"
            } else {
                request.setSaved(Data("PLANTED-save-1".utf8))
            }
            request.wait = 0
            return await access.broker.handle(request, from: caller(in: project))
        }
        for ref in ["pp://Agents/Token/API key", "pp://Agents/New item/token"] {
            for command in [true, false] {
                let answer = await save(command: command, ref)
                XCTAssertEqual(answer.code, AgentErrorCode.notAvailable.rawValue, "\(ref) command \(command)")
                XCTAssertNil(answer.save)
                XCTAssertNil(answer.ticket, "no approval for a command")
            }
        }
        XCTAssertEqual(windows.shown, 0, "no window")
        await session.savesSettled()
        let after = try onDisk(agents, "agents-pw")
        XCTAssertEqual(after.customData, before.customData, "nothing proposed")
        XCTAssertEqual(after.entries.map(\.id), before.entries.map(\.id), "nothing made")
        XCTAssertEqual(access.saves.proposals, nil)

        // On, the same command is shown and approved: the switch is what refused it.
        await turn(session, path, true)
        let accepted = await save(command: true, "pp://Agents/Token/API key")
        XCTAssertNil(accepted.code)
        XCTAssertNotNil(accepted.ticket)
        XCTAssertEqual(windows.shown, 1)

        // Turned off and on again between the approval and the output: a lock to agents, so the approval is void and the
        // output waits for the owner's Save instead of being written.
        // The app hears of each turn on the main queue: let it hear the off before the on.
        func heard() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        await turn(session, path, false)
        await heard()
        await turn(session, path, true)
        await heard()
        var output = AgentRequest(type: .save, id: 4)
        output.secrets = [AgentSecretRequest(name: nil, ref: "pp://Agents/Token/API key", delivery: .save)]
        output.ticket = accepted.ticket
        output.client = "mcp"
        output.setSaved(Data("PLANTED-save-2".utf8))
        output.wait = 0
        let written = await access.broker.handle(output, from: caller(in: project))
        XCTAssertNil(written.code, written.detail ?? "")
        XCTAssertEqual(written.save?.outcome, .pending, "the approval did not outlive the switch")

        // Agent access turned off and on again: the same.
        let again = await save(command: true, "pp://Agents/Token/API key")
        output.ticket = try XCTUnwrap(again.ticket, again.detail ?? "approved again")
        access.setEnabled(false)
        access.setEnabled(true)
        let afterOff = await access.broker.handle(output, from: caller(in: project))
        XCTAssertNil(afterOff.code, afterOff.detail ?? "")
        XCTAssertEqual(afterOff.save?.outcome, .pending, "the approval did not outlive agent access turned off")
    }

    /// Another agents database chosen while both stay open is a lock to agents for the one before: a command approved for
    /// a new item there is not written into the other database at the same place, but waits for the owner's Save.
    func testAnotherAgentsDatabaseVoidsTheApprovalOfTheOneBefore() async throws {
        let session = twoDatabases()
        _ = await unlockAlongside(session, agents.path, "agents-pw")
        func share() async { await withCheckedContinuation { done in session.setFolderSharedWithAgents(["Agents"], true) { _ in done.resume() } } }
        func heard() async { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
        session.chooseAgentDatabase(personal.path)
        await turn(session, personal.path, true)
        await share()
        session.chooseAgentDatabase(agents.path)
        await turn(session, agents.path, true)
        await share()
        let project = try project()
        let (access, _) = try access(session) { $0.allow() }
        await heard()
        let ref = "pp://Agents/New item/token"
        var command = AgentRequest(type: .save, id: 5)
        command.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        command.argv = ["openssl", "rand", "-hex", "32"]
        command.program = "/usr/bin/openssl"
        command.commandSeconds = 120
        command.client = "mcp"
        command.wait = 0
        let approved = await access.broker.handle(command, from: caller(in: project))
        let ticket = try XCTUnwrap(approved.ticket, approved.detail ?? "approved")

        session.chooseAgentDatabase(personal.path)
        await heard()
        XCTAssertEqual(session.agentDatabasePath, personal.path)
        var output = AgentRequest(type: .save, id: 6)
        output.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        output.ticket = ticket
        output.client = "mcp"
        output.setSaved(Data("PLANTED-save-3".utf8))
        output.wait = 0
        let answer = await access.broker.handle(output, from: caller(in: project))
        XCTAssertNil(answer.code, answer.detail ?? "")
        XCTAssertEqual(answer.save?.outcome, .pending, "approved for the other database: waits for the owner's Save")
        await session.savesSettled()
        XCTAssertFalse(try onDisk(personal, "personal-pw").entries.contains { $0.title == "New item" }, "nothing written")
    }
}

@MainActor
private final class SwitchTestConfirms: OwnerConfirmation {
    func confirm(reason: String) async -> Bool { true }
    func cancel() {}
}
#endif
