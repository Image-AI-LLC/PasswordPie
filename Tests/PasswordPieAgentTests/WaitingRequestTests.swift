import Darwin
import Foundation
import XCTest
@testable import PasswordPieAgent

/// A request nobody answered in 2 minutes, recorded for the owner's other Macs (docs/WAITING_REQUESTS.md, stage 2,
/// "Recording" and "What the caller hears"). A scripted window that never answers, a database kept in memory, a real
/// project folder with a real script, and a clock the test moves.
@MainActor
final class WaitingRequestTests: XCTestCase {
    private var vault: FakeVault!
    private var approver: FakeApprover!
    private var activity: MemoryActivity!
    private var databases: MemoryDatabases!
    private var project: URL!
    private var folder: URL!
    private var settingOn = true
    private var premium = false
    private var now = Date(timeIntervalSince1970: 1_780_272_000)
    private let planted = "planted-secret-4e1a90"
    private let plantedLine = "planted-env-line-77c2"
    private let scriptMarker = "SCRIPT-MARKER-5b3d"

    override func setUp() async throws {
        folder = try shortTemporaryFolder("wr")
        // The real path: the program rule binds a script's content when it is inside the project as written.
        let resolved = realpath(folder.path, nil)
        defer { free(resolved) }
        project = URL(fileURLWithPath: resolved.map { String(cString: $0) } ?? folder.path).appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try script("#!/bin/sh\n# \(scriptMarker)\necho deploy\n")
        vault = FakeVault()
        approver = FakeApprover()
        activity = MemoryActivity()
        databases = MemoryDatabases()
        settingOn = true
        premium = false
        vault.add("Token", password: planted)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func script(_ text: String, name: String = "deploy.sh") throws {
        try text.write(to: project.appendingPathComponent("Scripts/\(name)"), atomically: false, encoding: .utf8)
    }

    private var localURL: URL { folder.appendingPathComponent("agent-requests.json") }

    private func keeper(mac: String = "m2") -> WaitingRequests {
        let waiting = WaitingRequests(
            mac: mac, macName: { "M2" }, hasPremium: { [unowned self] in self.premium }, isOn: { [unowned self] in self.settingOn },
            local: AgentRequestsLocalFile(url: localURL, now: now),
            read: { [unowned self] path in self.databases.read(path) },
            write: { [unowned self] path, edit, done in self.databases.write(path, edit, done) },
            databases: { [unowned self] in self.vault.agentOpenDatabases }
        )
        waiting.clock = { [unowned self] in self.now }
        return waiting
    }

    private func broker(_ waiting: WaitingRequests? = nil) -> VaultBroker {
        let broker = VaultBroker(vault: vault, approver: approver, grants: NoAgentGrants(), activity: activity) { true }
        broker.approvalSeconds = 0.02
        broker.clock = { [unowned self] in self.now }
        broker.waitingRequests = waiting ?? keeper()
        return broker
    }

    private var caller: AgentCaller { Callers.make(project: project.path) }

    private func job(_ argv: [String] = ["Scripts/deploy.sh"], program: String? = nil, masking: Bool = true, version: Int? = AgentConstants.protocolVersion) -> AgentRequest {
        var request = AgentRequest.use([AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .env)], argv: argv, masking: masking)
        request.program = program ?? project.appendingPathComponent(argv[0]).path
        request.version = version
        request.setAdded([("API_URL", plantedLine)])
        return request
    }

    private func records(_ path: String = FakeVault.path) -> [AgentWaitingRequest] {
        databases.read(path).map { AgentWaitingRequests(customData: $0).all } ?? []
    }

    // MARK: When it is recorded

    func testNothingIsRecordedWhileTheSettingIsOff() async {
        settingOn = false
        let answer = await broker().handle(job(), from: caller)
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertNil(answer.detail, "plain timeout: nothing is said about other Macs")
        XCTAssertEqual(records(), [])
        XCTAssertEqual(databases.writes, 0)
    }

    func testANobodyAnsweredRunIsRecordedAndHearsAskedOwner() async throws {
        let answer = await broker().handle(job(), from: caller)
        XCTAssertEqual(answer.errorCode, .askedOwner)
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(answer.request, record.shortID)
        XCTAssertEqual(record.state, .waiting)
        XCTAssertEqual(record.ask.mac, "m2")
        XCTAssertEqual(record.ask.macName, "M2")
        XCTAssertEqual(record.ask.agentName, "Claude Code")
        XCTAssertEqual(record.ask.project, project.path)
        XCTAssertEqual(record.ask.command, "Scripts/deploy.sh")
        XCTAssertEqual(record.ask.secrets.map(\.name), ["T"])
        XCTAssertEqual(record.ask.premium, false)
        XCTAssertTrue(record.ask.longGrants)
        XCTAssertEqual(record.texts?[project.appendingPathComponent("Scripts/deploy.sh").path]?.contains(scriptMarker), true)
        XCTAssertEqual(record.asked, now.timeIntervalSince1970)
        XCTAssertEqual(activity.records.last?.outcome, .recordedForOwner)
        XCTAssertEqual(activity.records.last?.request, record.shortID)
    }

    func testAHungUpWithdrawnOrSwitchedOffRequestIsNotRecorded() async {
        let broker = broker()
        broker.approvalSeconds = 5
        // Withdrawn by a lock while the window is up.
        approver.onPresent = { [unowned self] prompt in
            DispatchQueue.main.async {
                self.vault.locked = true
                self.approver.withdraw(prompt.id)
            }
        }
        let locked = await broker.handle(job(), from: caller)
        XCTAssertEqual(locked.errorCode, .locked)
        vault.locked = false
        // The window closed because agent access was turned off: it answers dismissed before its time.
        approver.onPresent = nil
        approver.script = [.dismissed]
        let off = await broker.handle(job(), from: caller)
        XCTAssertEqual(off.errorCode, .timeout)
        // The tool hung up.
        let task = Task { await broker.handle(self.job(), from: self.caller) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let hungUp = await task.value
        XCTAssertEqual(hungUp.errorCode, .timeout)
        XCTAssertEqual(records(), [])
    }

    func testWhatCannotBeRecorded() async throws {
        let note = VaultBroker.cannotPassNote
        func check(_ request: AgentRequest, _ who: AgentCaller? = nil, _ what: String, line: UInt = #line) async {
            let answer = await broker().handle(request, from: who ?? caller)
            XCTAssertEqual(answer.errorCode, .timeout, what, line: line)
            XCTAssertEqual(answer.detail, note, what, line: line)
            XCTAssertEqual(AgentRefusal.line(.timeout, detail: answer.detail).contains("cannot be approved from another Mac"), true, line: line)
        }
        await check(job(["sh", "-c", "echo hi"], program: "/bin/sh"), nil, "inline code")
        await check(job(["xargs", "Scripts/deploy.sh"], program: "/usr/bin/xargs"), nil, "a launcher the rule never grants")
        var loading = caller
        loading.environment = AgentEnvironment(["HOME": AgentProgramRule.home, "PATH": "/usr/bin:/bin", "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"])
        await check(job(), loading, "a variable that makes programs load other code")
        await check(job(masking: false), nil, "--no-masking")
        await check(AgentRequest.read("pp://Agents/Token"), nil, "read")
        XCTAssertEqual(records(), [])
    }

    /// A website login and a folder check are never recorded either: they answer `timeout` with the sentence. (A save
    /// nobody answered already waits for the owner on every Mac: it answers `pending`, as before.)
    func testALoginOrACheckIsNotRecorded() async throws {
        let item = try XCTUnwrap(vault.items.first)
        let logins = FakeLogins()
        logins.websites[item.id] = ["https://example.com"]
        logins.target = AgentLoginTarget(browser: .chrome, profile: "p", link: 3, page: .url("https://example.com/"))
        let broker = broker()
        broker.logins = logins
        let login = await broker.handle(.login("pp://Agents/Token", url: "https://example.com"), from: caller)
        XCTAssertEqual(login.errorCode, .timeout)
        XCTAssertEqual(login.detail, VaultBroker.cannotPassNote)

        let folders = ScriptedFolders()
        vault.add("work", folder: ["stripe"], password: "", fields: ["STRIPE_SECRET_KEY": "checked-value-1"])
        folders.subjects = [AgentCheckSubject(
            file: "stripe/work.env", name: "STRIPE_SECRET_KEY", folder: ["stripe"], title: "work", field: .custom("STRIPE_SECRET_KEY"),
            expected: Data("checked-value-1".utf8)
        )]
        broker.folders = folders
        var check = AgentRequest(type: .check, id: 9)
        check.folder = "/Users/me/keys"
        check.wait = 0
        let checked = await broker.handle(check, from: caller)
        XCTAssertEqual(checked.errorCode, .timeout)
        XCTAssertEqual(checked.detail, VaultBroker.cannotPassNote)

        settingOn = false
        let off = await broker.handle(check, from: caller)
        XCTAssertEqual(off.errorCode, .timeout)
        XCTAssertNil(off.detail, "nothing is said about other Macs while the setting is off")
        XCTAssertEqual(records(), [])
    }

    func testAnOlderToolIsNotRecorded() async {
        let answer = await broker().handle(job(version: 1), from: caller)
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertNil(answer.detail)
        XCTAssertEqual(records(), [])
    }

    func testACommandThatChangedWhileTheWindowWasUpIsNotRecorded() async throws {
        approver.onPresent = { [unowned self] _ in try? self.script("#!/bin/sh\necho changed\n") }
        let answer = await broker().handle(job(), from: caller)
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertEqual(records(), [])
        // The command typed now runs another file, while the file bound when the window opened is unchanged.
        try script("#!/bin/sh\necho a\n", name: "a.sh")
        try script("#!/bin/sh\necho b\n", name: "b.sh")
        let link = project.appendingPathComponent("Scripts/run.sh")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "a.sh")
        approver.onPresent = { _ in
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "b.sh")
        }
        let relinked = await broker().handle(job(["Scripts/run.sh"]), from: caller)
        XCTAssertEqual(relinked.errorCode, .timeout)
        XCTAssertEqual(records(), [])
    }

    func testARequestOverTwoDatabasesIsNotRecorded() async {
        let other = AgentItem(id: UUID(), database: "/tmp/other.kdbx", folder: ["Other"], title: "Key", fields: [], attachments: [])
        vault.items.append(other)
        vault.shared.insert(other.id)
        vault.values[other.id] = [.password: Data("other-value-12345".utf8)]
        var request = job()
        request.secrets?.append(AgentSecretRequest(name: "K", ref: "pp://Other/Key", delivery: .env))
        let answer = await broker().handle(request, from: caller)
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertEqual(answer.detail, VaultBroker.twoDatabasesNote)
        XCTAssertEqual(records(FakeVault.path), [])
        XCTAssertEqual(records("/tmp/other.kdbx"), [])
    }

    // MARK: What a record holds

    func testNoValueIsInTheRecord() async throws {
        _ = await broker().handle(job(), from: caller)
        let text = try XCTUnwrap(databases.read(FakeVault.path)?[AgentWaitingRequests.customDataKey])
        XCTAssertFalse(text.contains(planted), "no secret value")
        XCTAssertFalse(text.contains(plantedLine), "no .env.pp value: only its SHA-256, inside the binding")
        XCTAssertTrue(text.contains(AgentEnvironment.digest(plantedLine)))
    }

    func testASettingsFileIsNeverCarried() throws {
        let npmrc = project.appendingPathComponent(".npmrc")
        try "//registry/:_authToken=npm-token-planted-31\n".write(to: npmrc, atomically: true, encoding: .utf8)
        let home = folder.appendingPathComponent("home.npmrc")
        try "token=home-token-planted-32\n".write(to: home, atomically: true, encoding: .utf8)
        let deploy = project.appendingPathComponent("Scripts/deploy.sh")
        func hash(_ url: URL) throws -> String { "sha256:" + AgentEnvironment.digest(bytes: try Data(contentsOf: url)) }
        let binding = AgentProgramBinding(
            program: deploy.path, contents: [deploy.path: try hash(deploy), npmrc.path: try hash(npmrc), home.path: try hash(home), "/opt/homebrew/bin/wrangler": "file:1:2:3:4"],
            display: "Scripts/deploy.sh"
        )
        let carried = try XCTUnwrap(AgentRequestScripts.collect(binding, project: project.path))
        XCTAssertEqual(Array(carried.texts.keys), [deploy.path])
        XCTAssertEqual(carried.withoutText, [npmrc.path: .notCarried, home.path: .notCarried])
        XCTAssertFalse(carried.texts.values.joined().contains("planted"))
        // A file whose content is no longer the one bound: nothing is recorded.
        try "#!/bin/sh\necho other\n".write(to: deploy, atomically: false, encoding: .utf8)
        XCTAssertNil(AgentRequestScripts.collect(binding, project: project.path))
    }

    func testScriptTextIsCarriedUpTo16KiB() async throws {
        try script("#!/bin/sh\n" + String(repeating: "# padding line\n", count: 1200))
        _ = await broker().handle(job(), from: caller)
        let record = try XCTUnwrap(records().first)
        XCTAssertNil(record.texts)
        XCTAssertEqual(record.withoutText?[project.appendingPathComponent("Scripts/deploy.sh").path], .tooLarge)
    }

    func testNoActivityLineHoldsScriptText() async throws {
        _ = await broker().handle(job(), from: caller)
        XCTAssertFalse(records().isEmpty)
        let lines = String(decoding: AgentCoding.encode(activity.records), as: UTF8.self)
        XCTAssertFalse(lines.contains(scriptMarker))
        XCTAssertFalse(lines.contains(planted))
    }

    // MARK: Limits

    func testARepeatIsTheSameRecordAndWritesNothing() async throws {
        let broker = broker()
        broker.approvalSeconds = 0.001
        let first = await broker.handle(job(), from: caller)
        XCTAssertEqual(databases.writes, 1)
        for _ in 0..<1000 {
            let again = await broker.handle(job(), from: caller)
            XCTAssertEqual(again.request, first.request)
        }
        XCTAssertEqual(databases.writes, 1, "a storm of repeats writes nothing after the first")
        XCTAssertEqual(records().count, 1)
        // More than 12 hours later, a repeat brings `asked` up to date: one write.
        now = now.addingTimeInterval(12 * 3600 + 1)
        let later = await broker.handle(job(), from: caller)
        XCTAssertEqual(later.request, first.request)
        XCTAssertEqual(databases.writes, 2)
        XCTAssertEqual(records().first?.asked, now.timeIntervalSince1970)
    }

    private func distinct(_ index: Int) throws -> AgentRequest {
        try script("#!/bin/sh\necho \(index)\n", name: "job\(index).sh")
        return job(["Scripts/job\(index).sh"])
    }

    func testTheSixthIsNotRecorded() async throws {
        let broker = broker()
        for index in 0..<5 {
            let answer = await broker.handle(try distinct(index), from: caller)
            XCTAssertEqual(answer.errorCode, .askedOwner)
        }
        let sixth = await broker.handle(try distinct(5), from: caller)
        XCTAssertEqual(sixth.errorCode, .timeout)
        XCTAssertNil(sixth.detail, "plain timeout at a limit")
        XCTAssertEqual(records().count, 5)
    }

    func testTheEleventhOfADayIsNotRecorded() async throws {
        let broker = broker()
        for index in 0..<10 {
            let answer = await broker.handle(try distinct(index), from: caller)
            XCTAssertEqual(answer.errorCode, .askedOwner, "\(index)")
            // Answered elsewhere, so the 5 waiting do not stop it first.
            databases.edit(FakeVault.path) { records in
                for i in records.all.indices where records.all[i].state == .waiting {
                    records.all[i].state = .rejected
                    records.all[i].answer = .conflicting
                }
            }
        }
        let eleventh = await broker.handle(try distinct(10), from: caller)
        XCTAssertEqual(eleventh.errorCode, .timeout)
        let filled = databases.read(FakeVault.path) ?? [:]
        // An older copy of the file, without those records, is put back: local state still counts them.
        databases.put(FakeVault.path, [:])
        let again = await broker.handle(try distinct(11), from: caller)
        XCTAssertEqual(again.errorCode, .timeout)
        XCTAssertEqual(records(), [])
        // Local state lost, the file still holding the ten: the file counts them.
        databases.put(FakeVault.path, filled)
        try FileManager.default.removeItem(at: localURL)
        let lost = self.broker()
        let afterLoss = await lost.handle(try distinct(13), from: caller)
        XCTAssertEqual(afterLoss.errorCode, .timeout)
        now = now.addingTimeInterval(86_400)
        let nextDay = await broker.handle(try distinct(12), from: caller)
        XCTAssertEqual(nextDay.errorCode, .askedOwner)
    }

    func testAFailedWriteAnswersTimeout() async {
        databases.failing = true
        let answer = await broker().handle(job(), from: caller)
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertNil(answer.request)
        XCTAssertEqual(activity.records.last?.outcome, .timedOut)
    }

    func testARejectedRequestIsNotRecordedAgain() async throws {
        let broker = broker()
        _ = await broker.handle(job(), from: caller)
        // The owner rejects it on another Mac; the file comes back.
        let waiting = try XCTUnwrap(records().first)
        let waitingCopy = try XCTUnwrap(databases.read(FakeVault.path))
        databases.edit(FakeVault.path) { records in
            records.all[0].state = .rejected
            records.all[0].answer = AgentRequestAnswer(at: self.now.timeIntervalSince1970, mac: "pro", macName: "MacBook Pro")
        }
        now = now.addingTimeInterval(3600)
        let again = await broker.handle(job(), from: caller)
        XCTAssertEqual(again.errorCode, .timeout)
        XCTAssertEqual(again.detail, WaitingRequests.rejectedNote)
        // An older copy of the file, with the request still waiting, is put back: it is still not passed on.
        databases.put(FakeVault.path, [:])
        let afterOlder = await broker.handle(job(), from: caller)
        XCTAssertEqual(afterOlder.errorCode, .timeout)
        XCTAssertEqual(afterOlder.detail, WaitingRequests.rejectedNote)
        let writes = databases.writes
        databases.put(FakeVault.path, waitingCopy)
        let afterWaiting = await broker.handle(job(), from: caller)
        XCTAssertEqual(afterWaiting.errorCode, .timeout)
        XCTAssertEqual(afterWaiting.detail, WaitingRequests.rejectedNote)
        XCTAssertEqual(databases.writes, writes, "the waiting record is not refreshed")
        // 7 days after this Mac learned of it, it is passed on again.
        now = now.addingTimeInterval(7 * 86_400)
        let later = await broker.handle(job(), from: caller)
        XCTAssertEqual(later.errorCode, .askedOwner)
        XCTAssertNotEqual(later.request, waiting.shortID)
        // The owner rejects the new record too: that is learned as a new rejection, and its 7 days start now.
        databases.edit(FakeVault.path) { records in
            let index = try! XCTUnwrap(records.all.firstIndex { $0.shortID == later.request })
            records.all[index].state = .rejected
            records.all[index].answer = AgentRequestAnswer(at: self.now.timeIntervalSince1970, mac: "pro", macName: "MacBook Pro")
        }
        now = now.addingTimeInterval(3600)
        let rejectedAgain = await broker.handle(job(), from: caller)
        XCTAssertEqual(rejectedAgain.errorCode, .timeout)
        XCTAssertEqual(rejectedAgain.detail, WaitingRequests.rejectedNote)
        // What local state no longer needs is dropped when it is next written.
        let local = try XCTUnwrap(broker.waitingRequests?.local.state)
        XCTAssertNil(local.recorded[waiting.id], "the first record's day is long past")
        XCTAssertEqual(local.rejected.count, 1)
    }

    func testAValueThisVersionCannotReadIsNotWrittenOver() async throws {
        let unreadable = ["PasswordPie.AgentRequests": "{\"requests\":[],\"version\":2}"]
        XCTAssertEqual(AgentWaitingRequests.customDataKey, "PasswordPie.AgentRequests")
        databases.put(FakeVault.path, unreadable)
        let answer = await broker().handle(job(), from: caller)
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertNil(answer.request)
        XCTAssertEqual(databases.read(FakeVault.path), unreadable)
        XCTAssertEqual(databases.writes, 0)
        XCTAssertEqual(activity.records.last?.outcome, .timedOut)
    }

    func testAConflictDoesNotStartTheSevenDays() async throws {
        let broker = broker()
        _ = await broker.handle(job(), from: caller)
        databases.edit(FakeVault.path) { records in
            records.all[0].state = .rejected
            records.all[0].answer = .conflicting
        }
        let again = await broker.handle(job(), from: caller)
        XCTAssertEqual(again.errorCode, .askedOwner, "nobody said no: a new request is recorded")
        XCTAssertEqual(records().count, 2)
    }

    func testDenyInTheWindowRejectsTheRecord() async throws {
        let broker = broker()
        let first = await broker.handle(job(), from: caller)
        approver.script = [.deny]
        let denied = await broker.handle(job(), from: caller)
        XCTAssertEqual(denied.errorCode, .denied)
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(record.state, .rejected)
        XCTAssertTrue(record.isOwnersRejection)
        XCTAssertEqual(record.answer?.mac, "m2")
        XCTAssertNil(record.texts)
        XCTAssertEqual(activity.records.last?.outcome, .denied)
        XCTAssertEqual(activity.records.last?.request, first.request)
        let again = await broker.handle(job(), from: caller)
        XCTAssertEqual(again.detail, WaitingRequests.rejectedNote, "not passed on again")
    }

    // MARK: Time

    func testARequestExpiresAfter48Hours() async throws {
        let broker = broker()
        let first = await broker.handle(job(), from: caller)
        now = now.addingTimeInterval(49 * 3600 - 1)
        await broker.expireWaitingRequests()
        XCTAssertEqual(records().first?.state, .waiting, "an hour after the others stop listing it")
        now = now.addingTimeInterval(1)
        await broker.expireWaitingRequests()
        XCTAssertEqual(records().first?.state, .expired)
        XCTAssertNil(records().first?.texts)
        XCTAssertEqual(activity.records.last?.outcome, .expired)
        XCTAssertEqual(activity.records.last?.request, first.request)
        // Only the recording Mac writes it.
        let elsewhere = keeper(mac: "pro")
        databases.edit(FakeVault.path) { $0.all[0].state = .waiting }
        let expiredElsewhere = await elsewhere.expireDue()
        XCTAssertEqual(expiredElsewhere, [])
        XCTAssertEqual(records().first?.state, .waiting)
        // A request handled meanwhile looks for what is due.
        approver.script = [.deny]
        _ = await broker.handle(job(["Scripts/other.sh"]), from: caller)
        XCTAssertEqual(records().first?.state, .expired)
    }

    func testAnExpiryThatCouldNotBeWrittenIsNotLogged() async throws {
        let broker = broker()
        _ = await broker.handle(job(), from: caller)
        now = now.addingTimeInterval(49 * 3600)
        databases.failing = true
        await broker.expireWaitingRequests()
        XCTAssertFalse(activity.records.contains { $0.outcome == .expired })
        databases.failing = false
        await broker.expireWaitingRequests()
        XCTAssertEqual(activity.records.filter { $0.outcome == .expired }.count, 1)
    }

    func testExpiredIsNeverWrittenOverAnAnsweredRecord() async throws {
        let broker = broker()
        _ = await broker.handle(job(), from: caller)
        databases.edit(FakeVault.path) { records in
            records.all[0].state = .approved
            records.all[0].answer = AgentRequestAnswer(at: self.now.timeIntervalSince1970, mac: "pro", length: .once, id: "a1")
        }
        now = now.addingTimeInterval(100 * 3600)
        await broker.expireWaitingRequests()
        XCTAssertEqual(records().first?.state, .approved)
    }

    // MARK: What the caller hears

    func testAskedOwnerExits81AndSaysNotToRunItAgain() {
        XCTAssertEqual(AgentErrorCode.askedOwner.exitCode, 81)
        XCTAssertEqual(AgentErrorCode.askedOwner.rawValue, "asked-owner")
        XCTAssertEqual(Set(AgentErrorCode.allCases.map(\.exitCode)).count, AgentErrorCode.allCases.count, "every code has its own exit")
        let line = AgentRefusal.line(.askedOwner, detail: "6f1c2a9e")
        XCTAssertTrue(line.contains("(request 6f1c2a9e)"))
        XCTAssertTrue(line.contains("Do not run it again now"))
        XCTAssertTrue(line.contains("`passwordpie status`"))
        XCTAssertTrue(line.contains("once the owner has approved it there and the database file has come back"))
        XCTAssertFalse(line.lowercased().contains("try again"), "it never invites a retry")
        XCTAssertTrue(line.hasSuffix(AgentConstants.pasteWarning))
        let mcp = AgentRefusal.mcp(.askedOwner, detail: "6f1c2a9e")
        XCTAssertTrue(mcp.hasPrefix("asked-owner: PasswordPie: "))
        XCTAssertTrue(mcp.contains("passwordpie_status"))
        XCTAssertFalse(mcp.lowercased().contains("try again"))
    }

    func testStatusListsThisAgentsRequests() async throws {
        let broker = broker()
        let asked = await broker.handle(job(), from: caller)
        var status = AgentRequest(type: .status, id: 2)
        status.version = AgentConstants.protocolVersion
        let answer = await broker.handle(status, from: caller)
        XCTAssertEqual(answer.status?.requests, [AgentRequestLine(id: try XCTUnwrap(asked.request), state: .waiting, asked: now)])
        let other = await broker.handle(status, from: Callers.make(agent: "codex", project: project.path))
        XCTAssertEqual(other.status?.requests, [], "another agent's are not listed")
        let text = String(decoding: AgentCoding.encode(answer), as: UTF8.self)
        XCTAssertFalse(text.contains("deploy.sh"), "no command")
        XCTAssertFalse(text.contains("Token"), "no item")
    }

    func testEachMacLogsWhatHappenedThere() async throws {
        // The worker: recorded, denied with the record's id, expired. Nothing is logged for the other Mac here.
        let broker = broker()
        _ = await broker.handle(job(), from: caller)
        approver.script = [.deny]
        _ = await broker.handle(job(), from: caller)
        try script("#!/bin/sh\necho second\n", name: "second.sh")
        _ = await broker.handle(job(["Scripts/second.sh"]), from: caller)
        now = now.addingTimeInterval(49 * 3600)
        await broker.expireWaitingRequests()
        XCTAssertEqual(activity.records.map(\.outcome), [.recordedForOwner, .denied, .recordedForOwner, .expired])
        XCTAssertTrue(activity.records.allSatisfy { $0.request != nil })
    }

    func testTheAnswerSaysWhatItIsFor() {
        let line = AgentRefusal.line(.askedOwner, detail: "6f1c2a9e")
        XCTAssertTrue(line.contains("passed to the owner's other Macs"))
        XCTAssertTrue(line.contains("It will pass without a prompt once the owner has approved it there"))
        XCTAssertTrue(line.contains("which can take hours"))
    }

    func testLocalStateIsMadeAtStartAndAnUnreadableOneCountsAsLost() throws {
        let file = AgentRequestsLocalFile(url: localURL, now: now)
        XCTAssertEqual(file.state.since, now.timeIntervalSince1970)
        let attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        file.change { $0.rejected["s"] = 1 }
        XCTAssertEqual(AgentRequestsLocalFile(url: localURL, now: now.addingTimeInterval(60)).state.rejected, ["s": 1])
        try Data("{broken".utf8).write(to: localURL)
        let lost = AgentRequestsLocalFile(url: localURL, now: now.addingTimeInterval(120))
        XCTAssertEqual(lost.state.since, now.timeIntervalSince1970 + 120)
        XCTAssertEqual(lost.state.rejected, [:])
    }
}

/// Databases' custom data kept in memory, written by edits as the app's session writes them, with a count of writes.
@MainActor
final class MemoryDatabases {
    private var stored: [String: [String: String]] = [:]
    var writes = 0
    var failing = false

    func read(_ path: String) -> [String: String]? { stored[path] ?? [:] }

    func write(_ path: String, _ edit: (inout [String: String]) -> Bool, _ done: (Bool) -> Void) {
        var data = stored[path] ?? [:]
        guard edit(&data) else { return done(false) }
        guard !failing else { return done(false) }
        stored[path] = data
        writes += 1
        done(true)
    }

    func put(_ path: String, _ data: [String: String]) {
        stored[path] = data
    }

    func edit(_ path: String, _ change: (inout AgentWaitingRequests) -> Void) {
        var data = stored[path] ?? [:]
        var records = AgentWaitingRequests(customData: data)
        change(&records)
        records.write(into: &data)
        stored[path] = data
    }
}
