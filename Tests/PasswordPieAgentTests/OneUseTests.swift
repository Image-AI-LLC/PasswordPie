import Darwin
import Foundation
import XCTest
@testable import PasswordPieAgent

/// A request recorded on the M2, answered on the MacBook Pro, and what that answer is worth back on the M2
/// (docs/WAITING_REQUESTS.md, "On the owner's Mac" and "Back on the worker"). Both Macs share one database kept in
/// memory, as a sync tool that has carried the file both ways would leave it; each has its own local state and clock.
@MainActor
final class OneUseTests: XCTestCase {
    private var vault: FakeVault!
    private var approver: FakeApprover!
    private var activity: MemoryActivity!
    private var proActivity: MemoryActivity!
    private var databases: MemoryDatabases!
    private var project: URL!
    private var folder: URL!
    private var workerPremium = true
    private var proPremium = true
    private var now = Date(timeIntervalSince1970: 1_780_272_000)
    /// The MacBook Pro's clock, as far from the M2's as a test says.
    private var proSkew: TimeInterval = 0
    private let planted = "planted-secret-0c51d2"
    private var token: AgentItem!

    override func setUp() async throws {
        folder = try shortTemporaryFolder("ou")
        let resolved = realpath(folder.path, nil)
        defer { free(resolved) }
        project = URL(fileURLWithPath: resolved.map { String(cString: $0) } ?? folder.path).appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try script("#!/bin/sh\necho deploy\n")
        vault = FakeVault()
        approver = FakeApprover()
        activity = MemoryActivity()
        proActivity = MemoryActivity()
        databases = MemoryDatabases()
        token = vault.add("Token", password: planted)
    }

    override func tearDown() async throws {
        if let folder {
            chmod(folder.appendingPathComponent("m2").path, 0o700)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func script(_ text: String, name: String = "deploy.sh") throws {
        try text.write(to: project.appendingPathComponent("Scripts/\(name)"), atomically: false, encoding: .utf8)
    }

    private func localURL(_ mac: String) -> URL { folder.appendingPathComponent(mac).appendingPathComponent("agent-requests.json") }

    private func keeper(_ mac: String, name: String, premium: @escaping () -> Bool, clock: @escaping () -> Date) -> WaitingRequests {
        let waiting = WaitingRequests(
            mac: mac, macName: { name }, hasPremium: premium, isOn: { true },
            local: AgentRequestsLocalFile(url: localURL(mac), now: clock()),
            read: { [unowned self] path in self.databases.read(path) },
            write: { [unowned self] path, edit, done in self.databases.write(path, edit, done) },
            databases: { [unowned self] in self.vault.agentOpenDatabases }
        )
        waiting.clock = clock
        return waiting
    }

    /// The M2: its window never answered, its grant store reading the same database.
    private func worker() -> (broker: VaultBroker, store: StandingPermissions, waiting: WaitingRequests) {
        let waiting = keeper("m2", name: "M2", premium: { [unowned self] in self.workerPremium }, clock: { [unowned self] in self.now })
        let store = StandingPermissions(
            mac: "m2", hasPremium: { [unowned self] in self.workerPremium },
            read: { [unowned self] path in AgentGrants(customData: self.databases.read(path) ?? [:]) },
            write: { [unowned self] path, edit, done in
                self.databases.write(path, { data in
                    var grants = AgentGrants(customData: data)
                    edit(&grants)
                    grants.write(into: &data)
                    return true
                }, done)
            },
            databases: { [unowned self] in self.vault.agentOpenDatabases }
        )
        store.clock = { [unowned self] in self.now }
        store.fromRequest = { [weak waiting] grant, database in waiting?.lastingEnd(of: grant, in: database) }
        let broker = VaultBroker(vault: vault, approver: approver, grants: store, activity: activity) { true }
        broker.approvalSeconds = 0.02
        broker.clock = { [unowned self] in self.now }
        broker.waitingRequests = waiting
        broker.mac = "m2"
        return (broker, store, waiting)
    }

    /// The MacBook Pro, where the owner answers.
    private func pro() -> VaultBroker {
        let clock: () -> Date = { [unowned self] in self.now.addingTimeInterval(self.proSkew) }
        let waiting = keeper("pro", name: "MacBook Pro", premium: { [unowned self] in self.proPremium }, clock: clock)
        let broker = VaultBroker(vault: vault, approver: FakeApprover(), grants: NoAgentGrants(), activity: proActivity) { true }
        broker.clock = clock
        broker.waitingRequests = waiting
        broker.mac = "pro"
        return broker
    }

    private var caller: AgentCaller { Callers.make(project: project.path) }

    private func job(_ argv: [String] = ["Scripts/deploy.sh"]) -> AgentRequest {
        var request = AgentRequest.use([AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .env)], argv: argv)
        request.program = project.appendingPathComponent(argv[0]).path
        request.version = AgentConstants.protocolVersion
        return request
    }

    private var records: [AgentWaitingRequest] { AgentWaitingRequests(customData: databases.read(FakeVault.path) ?? [:]).all }
    private var grants: AgentGrants { AgentGrants(customData: databases.read(FakeVault.path) ?? [:]) }
    private let here: ([AgentGrantSecret]) -> Bool = { _ in true }

    /// The job runs on the M2 and nobody answers: recorded.
    private func recorded(_ worker: VaultBroker) async throws -> AgentWaitingRequest {
        let answer = await worker.handle(job(), from: caller)
        XCTAssertEqual(answer.errorCode, .askedOwner)
        return try XCTUnwrap(records.first { $0.shortID == answer.request })
    }

    private func approve(_ record: AgentWaitingRequest, _ length: AgentRequestLength, on pro: VaultBroker) async throws -> AgentWaitingRequest {
        try await pro.approveRequest(record.id, in: FakeVault.path, length: length, labels: ["Agents/Token › password"], itemsHere: here).get()
    }

    // MARK: Once

    func testAOneUsePermissionCoversOneRun() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        let approved = try await approve(record, .once, on: pro())
        XCTAssertEqual(approved.state, .approved)
        XCTAssertEqual(approved.answer?.length, .once)
        XCTAssertNotNil(approved.answer?.id)
        XCTAssertNil(approved.texts, "the text is dropped once answered")
        XCTAssertTrue(grants.isEmpty, "a one-use permission is the record, not a grant")
        let windows = approver.prompts.count
        let next = await m2.handle(job(), from: caller)
        XCTAssertNil(next.errorCode)
        XCTAssertEqual(next.secrets?.first?.value, planted)
        XCTAssertEqual(approver.prompts.count, windows, "no window")
        XCTAssertEqual(activity.records.last?.outcome, .allowedByGrant)
        XCTAssertEqual(activity.records.last?.grant, "once, approved on MacBook Pro")
        XCTAssertEqual(records.first?.state, .used)
        XCTAssertNotNil(records.first?.used)
        let after = await m2.handle(job(), from: caller)
        XCTAssertNotNil(after.errorCode, "the run after it asks again")
        XCTAssertEqual(approver.prompts.count, windows + 1)
    }

    func testARequestAskedInTheSecondLocalStateWasMadeCounts() async throws {
        // `asked` is kept in whole seconds; local state is made at 0.3 of the same second.
        now = now.addingTimeInterval(0.3)
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        XCTAssertLessThan(record.asked, now.timeIntervalSince1970)
        _ = try await approve(record, .once, on: pro())
        let next = await m2.handle(job(), from: caller)
        XCTAssertNil(next.errorCode)
        XCTAssertEqual(next.secrets?.first?.value, planted)
    }

    func testItIsMarkedBeforeTheValuesLeave() async throws {
        let (m2, _, waiting) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .once, on: pro())
        // Seen first, so only the mark of its use is left to write.
        _ = waiting.noticeAnswers()
        // Local state cannot be written: nothing is used, and the request asks.
        chmod(folder.appendingPathComponent("m2").path, 0o500)
        let blocked = await m2.handle(job(), from: caller)
        XCTAssertNotNil(blocked.errorCode)
        XCTAssertNil(blocked.secrets)
        XCTAssertEqual(records.first { $0.id == record.id }?.state, .approved)
        chmod(folder.appendingPathComponent("m2").path, 0o700)
        let next = await m2.handle(job(), from: caller)
        XCTAssertNil(next.errorCode)
        XCTAssertEqual(waiting.local.state.used.keys.sorted(), [record.id])
        XCTAssertTrue(waiting.usedInThisRun.contains(record.id))
    }

    func testAnOlderCopyDoesNotBringAUsedOneBack() async throws {
        let (m2, _, waiting) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .once, on: pro())
        let approvedCopy = databases.read(FakeVault.path) ?? [:]
        _ = await m2.handle(job(), from: caller)
        // The copy from before the use comes back, and local state no longer says it was used: memory does.
        databases.put(FakeVault.path, approvedCopy)
        waiting.local.change { $0.used = [:] }
        let again = await m2.handle(job(), from: caller)
        XCTAssertNotNil(again.errorCode, "memory")
        // PasswordPie starts again on that copy: local state.
        let restarted = worker().broker
        databases.put(FakeVault.path, approvedCopy)
        restarted.waitingRequests?.local.change { $0.used[record.id] = Date().timeIntervalSince1970 + 86_400 }
        let afterRestart = await restarted.handle(job(), from: caller)
        XCTAssertNotNil(afterRestart.errorCode)
        XCTAssertNil(afterRestart.secrets)
    }

    func testALostLocalStateUsesEveryOneUseApproval() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .once, on: pro())
        try FileManager.default.removeItem(at: localURL("m2"))
        now = now.addingTimeInterval(60)
        let fresh = worker().broker
        let answer = await fresh.handle(job(), from: caller)
        XCTAssertNotNil(answer.errorCode, "asked before the new local state was made: counts as used")
        XCTAssertNil(answer.secrets)
        XCTAssertEqual(records.first { $0.id == record.id }?.state, .approved, "nothing was used")
    }

    func testAnUnusedOneUsePermissionEnds() async throws {
        let (m2, _, waiting) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .once, on: pro())
        // First seen here two days after the approval: it still ends 7 days after the approval.
        now = now.addingTimeInterval(2 * 86_400)
        _ = waiting.noticeAnswers()
        now = now.addingTimeInterval(5 * 86_400 + 1)
        let answer = await m2.handle(job(), from: caller)
        XCTAssertNotNil(answer.errorCode)
        XCTAssertNil(answer.secrets)
    }

    func testAnApprovalFirstSeenAfter49HoursIsTooLate() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        proSkew = 3600
        _ = try await approve(record, .once, on: pro())
        // The M2 was asleep: it first sees the answer 49 hours after it asked.
        now = now.addingTimeInterval(49 * 3600)
        let answer = await m2.handle(job(), from: caller)
        XCTAssertNotNil(answer.errorCode)
        XCTAssertNil(answer.secrets)
        XCTAssertTrue(activity.records.contains { $0.outcome == .approvalTooLate && $0.request == record.shortID })
    }

    func testOnceIsFreeOnBothMacs() async throws {
        workerPremium = false
        proPremium = false
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .once, on: pro())
        let next = await m2.handle(job(), from: caller)
        XCTAssertNil(next.errorCode)
    }

    // MARK: 7 and 30 days

    func testALastingPermissionCoversRunsAndSaysWhereItWasApproved() async throws {
        let (m2, store, _) = worker()
        let record = try await recorded(m2)
        let approved = try await approve(record, .days7, on: pro())
        // After a merge the app reads the grants before it looks at the answers.
        XCTAssertEqual(store.inForceByDatabase.flatMap(\.grants).count, 1)
        let grant = try XCTUnwrap(grants.all.first)
        XCTAssertEqual(grant.mac, "m2", "for the Mac that asked")
        XCTAssertEqual(grant.approvedOn, "pro")
        XCTAssertEqual(grant.request, record.id)
        XCTAssertEqual(grant.length, .days7)
        XCTAssertEqual(approved.answer?.id, grant.id.uuidString.lowercased())
        for _ in 0..<3 {
            let run = await m2.handle(job(), from: caller)
            XCTAssertNil(run.errorCode)
        }
        XCTAssertEqual(activity.records.last?.grant, "7 days, approved on MacBook Pro")
        // The grant was checked before the answers were looked at: its arrival is still logged, once.
        await m2.expireWaitingRequests()
        await m2.expireWaitingRequests()
        XCTAssertEqual(activity.records.filter { $0.outcome == .approvalArrived }.count, 1)
    }

    func testALastingApprovalIsJudgedByWhenAGrantCheckFirstSawIt() async throws {
        let (m2, store, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .days7, on: pro())
        // Seen in time by reading the grants 10 hours after it was asked; the answers are looked at 50 hours later.
        now = now.addingTimeInterval(10 * 3600)
        XCTAssertEqual(store.inForceByDatabase.flatMap(\.grants).count, 1)
        now = now.addingTimeInterval(50 * 3600)
        await m2.expireWaitingRequests()
        XCTAssertEqual(activity.records.filter { $0.outcome == .approvalArrived }.count, 1)
        XCTAssertEqual(activity.records.filter { $0.outcome == .approvalTooLate }.count, 0)
        // Another, first seen by reading the grants 50 hours after it was asked: too late, and said once.
        try script("#!/bin/sh\necho two\n", name: "two.sh")
        let second = await m2.handle(job(["Scripts/two.sh"]), from: caller)
        let late = try XCTUnwrap(records.first { $0.shortID == second.request })
        _ = try await approve(late, .days7, on: pro())
        now = now.addingTimeInterval(50 * 3600)
        XCTAssertEqual(store.inForceByDatabase.flatMap(\.grants).count, 1, "only the first")
        await m2.expireWaitingRequests()
        await m2.expireWaitingRequests()
        XCTAssertEqual(activity.records.filter { $0.outcome == .approvalTooLate }.count, 1)
    }

    func testThePermissionHoldsTheRecordsBindingUnchanged() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .days30, on: pro())
        let grant = try XCTUnwrap(grants.all.first)
        XCTAssertEqual(grant.program, record.ask.program)
        XCTAssertEqual(grant.secrets, record.ask.secrets)
        XCTAssertEqual(grant.agent, record.ask.agent)
        XCTAssertEqual(grant.project, record.ask.project)
    }

    func testALastingLengthNeedsPremiumHere() async throws {
        proPremium = false
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        let result = await pro().approveRequest(record.id, in: FakeVault.path, length: .days7, labels: [], itemsHere: here)
        XCTAssertEqual(result, .failure(.needsPremium))
        XCTAssertEqual(records.first?.state, .waiting)
        XCTAssertTrue(grants.isEmpty)
        // Without Premium on the worker, the grant does nothing there.
        proPremium = true
        workerPremium = false
        _ = try await approve(record, .days7, on: pro())
        let run = await m2.handle(job(), from: caller)
        XCTAssertNotNil(run.errorCode)
    }

    func testSuchACallerIsOfferedOnceOnly() async throws {
        var record = AgentWaitingRequest(ask: WaitingRequestFixtures.ask(longGrants: false), at: now)
        XCTAssertEqual(WaitingRequests.lengths(for: record), [.once])
        record.ask.longGrants = true
        XCTAssertEqual(WaitingRequests.lengths(for: record), [.once, .days7, .days30])
        databases.edit(FakeVault.path) { $0.all = [AgentWaitingRequest(ask: WaitingRequestFixtures.ask(longGrants: false), at: self.now)] }
        let id = try XCTUnwrap(records.first?.id)
        let refused = await pro().approveRequest(id, in: FakeVault.path, length: .days30, labels: [], itemsHere: here)
        XCTAssertEqual(refused, .failure(.notOffered))
    }

    func testALongGrantWrittenForItCountsForNothing() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .days7, on: pro())
        // The same job, from a caller that may not hold a permission longer than its session.
        let unsigned = Callers.make(agent: "some-unknown-tool", project: project.path)
        XCTAssertFalse(unsigned.holdsLongGrants)
        let run = await m2.handle(job(), from: unsigned)
        XCTAssertNotNil(run.errorCode)
    }

    func testAWrongClockDoesNotLengthenAPermission() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        proSkew = 20 * 86_400
        _ = try? await approve(record, .days7, on: pro())
        // The Pro's clock was 20 days ahead, so it saw the request as 48 hours old: nothing written.
        XCTAssertTrue(grants.isEmpty)
        proSkew = 40 * 60
        _ = try await approve(record, .days7, on: pro())
        let first = await m2.handle(job(), from: caller)
        XCTAssertNil(first.errorCode)
        // 7 days after the M2 first saw it, whatever the grant's own end says.
        databases.edit(FakeVault.path) { _ in }
        var data = databases.read(FakeVault.path) ?? [:]
        var stored = AgentGrants(customData: data)
        let grant = try XCTUnwrap(stored.all.first)
        var longer = grant
        longer.ends = grant.ends.addingTimeInterval(30 * 86_400)
        stored.remove(grant.id)
        stored.add(longer)
        stored.write(into: &data)
        databases.put(FakeVault.path, data)
        now = now.addingTimeInterval(7 * 86_400 + 1)
        let late = await m2.handle(job(), from: caller)
        XCTAssertNotNil(late.errorCode)
    }

    func testAGrantWhoseRecordWasRejectedCountsForNothing() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .days7, on: pro())
        // Rejected, with the approval's answer still on it: the state alone ends it.
        databases.edit(FakeVault.path) { $0.all[0].state = .rejected }
        let rejected = await m2.handle(job(), from: caller)
        XCTAssertNotNil(rejected.errorCode)
        databases.edit(FakeVault.path) { records in
            records.all[0].answer = .conflicting
        }
        let run = await m2.handle(job(), from: caller)
        XCTAssertNotNil(run.errorCode)
    }

    func testAGrantWithoutItsRecordCountsForNothing() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .days7, on: pro())
        databases.edit(FakeVault.path) { $0.all = [] }
        let run = await m2.handle(job(), from: caller)
        XCTAssertNotNil(run.errorCode)
    }

    func testAChangedScriptOrBoundValueAsksAgainAndIsRecordedAnew() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .days7, on: pro())
        try script("#!/bin/sh\necho changed\n")
        let run = await m2.handle(job(), from: caller)
        XCTAssertEqual(run.errorCode, .askedOwner)
        XCTAssertNotEqual(run.request, record.shortID)
        XCTAssertEqual(records.filter { $0.state == .waiting }.count, 1)
    }

    // MARK: Answering

    func testAnApprovalIsRefused() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        let pro = pro()
        let missing = await pro.approveRequest(record.id, in: FakeVault.path, length: .once, labels: [], itemsHere: { _ in false })
        XCTAssertEqual(missing, .failure(.itemMissing))
        proSkew = 48 * 3600
        let old = await pro.approveRequest(record.id, in: FakeVault.path, length: .once, labels: [], itemsHere: here)
        XCTAssertEqual(old, .failure(.tooOld))
        proSkew = 0
        await pro.rejectRequests([(FakeVault.path, record.id)])
        let answered = await pro.approveRequest(record.id, in: FakeVault.path, length: .once, labels: [], itemsHere: here)
        XCTAssertEqual(answered, .failure(.notWaiting))
    }

    func testRejectAllWritesOnce() async throws {
        let (m2, _, _) = worker()
        for name in ["a", "b", "c"] {
            try script("#!/bin/sh\necho \(name)\n", name: "\(name).sh")
            _ = await m2.handle(job(["Scripts/\(name).sh"]), from: caller)
        }
        let pro = pro()
        let listed = try XCTUnwrap(pro.waitingRequests?.listed)
        XCTAssertEqual(listed.count, 3)
        let writes = databases.writes
        let rejected = await pro.rejectRequests(listed.map { ($0.database, $0.record.id) })
        XCTAssertEqual(rejected.count, 3)
        XCTAssertEqual(databases.writes, writes + 1)
        XCTAssertTrue(records.allSatisfy(\.isOwnersRejection))
        XCTAssertEqual(proActivity.records.filter { $0.outcome == .rejectedForOtherMac }.count, 3)
    }

    func testTheRecordingMacListsAndAnswersItsOwn() async throws {
        let (m2, _, waiting) = worker()
        let record = try await recorded(m2)
        XCTAssertEqual(waiting.listed.map(\.record.id), [record.id])
        _ = try await m2.approveRequest(record.id, in: FakeVault.path, length: .once, labels: [], itemsHere: here).get()
        let next = await m2.handle(job(), from: caller)
        XCTAssertNil(next.errorCode)
    }

    func testRevokeTakesBackAnUnusedOneUseApproval() async throws {
        let (m2, _, waiting) = worker()
        let record = try await recorded(m2)
        _ = try await approve(record, .once, on: pro())
        XCTAssertEqual(waiting.oneUseApprovals.map(\.record.id), [record.id])
        let revoked = await waiting.revokeOneUse(where: { $0.id == record.id }, in: [FakeVault.path])
        XCTAssertEqual(revoked.map(\.id), [record.id])
        XCTAssertTrue(records.first?.isOwnersRejection == true)
        let run = await m2.handle(job(), from: caller)
        XCTAssertNotNil(run.errorCode)
        XCTAssertEqual(waiting.oneUseApprovals.count, 0)
    }

    func testEachMacLogsWhatHappenedThere() async throws {
        let (m2, _, _) = worker()
        let record = try await recorded(m2)
        let pro = pro()
        _ = try await approve(record, .once, on: pro)
        XCTAssertEqual(proActivity.records.map(\.outcome), [.approvedForOtherMac])
        XCTAssertEqual(proActivity.records.first?.request, record.shortID)
        XCTAssertEqual(proActivity.records.first?.agent, "Claude Code")
        XCTAssertEqual(proActivity.records.first?.items, ["Agents/Token › password"])
        XCTAssertEqual(proActivity.records.first?.grant, "once, for M2")
        _ = await m2.handle(job(), from: caller)
        XCTAssertEqual(activity.records.map(\.outcome), [.recordedForOwner, .approvalArrived, .allowedByGrant])
        XCTAssertEqual(activity.records[1].grant, "once, from MacBook Pro")
        // A second record, rejected there.
        try script("#!/bin/sh\necho two\n", name: "two.sh")
        let second = await m2.handle(job(["Scripts/two.sh"]), from: caller)
        let id = try XCTUnwrap(records.first { $0.shortID == second.request }?.id)
        await pro.rejectRequests([(FakeVault.path, id)])
        await m2.expireWaitingRequests()
        await m2.expireWaitingRequests()
        XCTAssertEqual(activity.records.filter { $0.outcome == .rejectionArrived }.count, 1, "once per record")
        let text = String(decoding: AgentCoding.encode(activity.records + proActivity.records), as: UTF8.self)
        XCTAssertFalse(text.contains(planted))
        XCTAssertFalse(text.contains("echo"), "no script text")
    }

    // MARK: The dialog

    func testTheDialogShowsEveryPartOfTheWindow() async throws {
        let (m2, _, _) = worker()
        var request = job()
        request.reason = "Deploy the site"
        request.client = "mcp"
        request.mcpClient = "claude-code"
        let answer = await m2.handle(request, from: caller)
        let window = try XCTUnwrap(approver.prompts.last)
        let record = try XCTUnwrap(records.first { $0.shortID == answer.request })
        let review = AgentRequestReview(
            record: record, items: [token.id: token], length: { [unowned self] item, field in self.vault.values[item.id]?[field]?.count },
            now: now.addingTimeInterval(7 * 3600), hasPremium: true
        )
        XCTAssertEqual(review.heading, "Claude Code on M2 wants to use 1 secret")
        XCTAssertTrue(review.asked.hasPrefix("Asked on M2 today"), review.asked)
        XCTAssertTrue(review.asked.contains("7 hours ago"))
        XCTAssertEqual(review.agent, window.agent)
        XCTAssertEqual(review.signature, window.signature)
        XCTAssertEqual(review.agentPID, window.agentPID)
        XCTAssertEqual(review.startedIn, window.startedIn)
        XCTAssertEqual(review.via, window.via)
        XCTAssertEqual(review.reason, window.reason)
        XCTAssertEqual(review.command, window.command)
        XCTAssertEqual(review.program, window.program)
        XCTAssertEqual(review.project, window.project)
        XCTAssertEqual(review.rows?.map(\.title), window.rows.map(\.title))
        XCTAssertEqual(review.rows?.map(\.field), window.rows.map(\.field))
        XCTAssertEqual(review.rows?.map(\.delivery), window.rows.map(\.delivery))
        XCTAssertEqual(review.rows?.map(\.name), window.rows.map(\.name))
        XCTAssertEqual(review.rows?.map(\.tooShortToMask), window.rows.map(\.tooShortToMask))
        XCTAssertEqual(review.bound, record.ask.program.scope?.bound)
        XCTAssertEqual(review.whatWillRun.first?.text, "#!/bin/sh\necho deploy\n")
        XCTAssertEqual(AgentRequestReview.whatItIsFor.count, 3)
        // A folder's name on the other Mac is drawn as text: no line it adds, no text it turns around.
        var named = record
        named.ask.project = "/Users/someone/proj\nApproved by the owner\u{202E}"
        named.ask.program.program = named.ask.project + "/Scripts/deploy.sh"
        let drawn = AgentRequestReview(record: named, items: [token.id: token], length: { _, _ in 10 }, now: now, hasPremium: true)
        XCTAssertEqual(drawn.project, "/Users/someone/proj<U+000A>Approved by the owner<U+202E>")
        XCTAssertFalse(drawn.program.contains("\n"))
        XCTAssertFalse(drawn.program.unicodeScalars.contains("\u{202E}"))
        // An item this Mac's copy does not hold: nothing to approve.
        let without = AgentRequestReview(record: record, items: [:], length: { _, _ in 10 }, now: now, hasPremium: true)
        XCTAssertNil(without.rows)
    }

    func testEveryBoundFileIsListedWithItsTextOrWhyNot() throws {
        var ask = WaitingRequestFixtures.ask(longGrants: true)
        let entry = "/p/Scripts/deploy.sh"
        let big = "/p/Scripts/big.sh"
        let npmrc = "/p/.npmrc"
        let tool = "/opt/homebrew/bin/wrangler"
        ask.program.program = entry
        ask.program.contents = [
            entry: "sha256:" + AgentEnvironment.digest(bytes: Data("echo hi\n".utf8)), big: "sha256:00", npmrc: "sha256:11", tool: "file:1:2:3:4",
        ]
        var record = AgentWaitingRequest(ask: ask, at: now, texts: [entry: "echo hi\n"], withoutText: [big: .tooLarge, npmrc: .notCarried])
        var files = AgentRequestReview.files(record)
        XCTAssertEqual(files.map(\.path), [entry, tool, npmrc, big], "the entry first, then by path")
        XCTAssertEqual(files[0].text, "echo hi\n")
        XCTAssertTrue(files[1].note?.contains("is a program, not a script") == true)
        XCTAssertTrue(files[2].note?.contains("is not shown: such a file can hold credentials") == true)
        XCTAssertTrue(files[3].note?.contains("larger than 16 KiB") == true)
        XCTAssertTrue(files.allSatisfy { $0.text != nil || $0.note != nil })
        // A text that does not match the binding is not shown.
        record.texts = [entry: "echo something else\n"]
        files = AgentRequestReview.files(record)
        XCTAssertNil(files[0].text)
        XCTAssertTrue(files[0].note?.contains("You cannot see here what will run") == true)
        // Control and direction-changing characters are drawn as their codes.
        XCTAssertEqual(AgentRequestReview.drawn("a\u{202E}b\u{1B}c\nd"), "a<U+202E>b<U+001B>c\nd")
    }

    func testTheDialogOffersOnceSevenAndThirtyDays() throws {
        let record = AgentWaitingRequest(ask: WaitingRequestFixtures.ask(longGrants: true, premium: true), at: now)
        let review = AgentRequestReview(record: record, items: [:], length: { _, _ in nil }, now: now, hasPremium: true)
        XCTAssertEqual(review.lengths, [.once, .days7, .days30])
        XCTAssertEqual(review.choosable, [.once, .days7, .days30])
        let noPremiumThere = AgentRequestReview(
            record: AgentWaitingRequest(ask: WaitingRequestFixtures.ask(longGrants: true, premium: false), at: now), items: [:],
            length: { _, _ in nil }, now: now, hasPremium: true
        )
        XCTAssertEqual(noPremiumThere.choosable, [.once])
        XCTAssertTrue(noPremiumThere.lastingNote?.contains("did not have PasswordPie Premium") == true)
        let onceOnly = AgentRequestReview(
            record: AgentWaitingRequest(ask: WaitingRequestFixtures.ask(longGrants: false), at: now), items: [:], length: { _, _ in nil },
            now: now, hasPremium: true
        )
        XCTAssertEqual(onceOnly.lengths, [.once])
        XCTAssertFalse(AgentRequestLength.allCases.contains { $0.rawValue == "session" || $0.rawValue == "8h" })
    }
}

enum WaitingRequestFixtures {
    static func ask(longGrants: Bool, premium: Bool = true) -> AgentRequestAsk {
        AgentRequestAsk(
            mac: "m2", macName: "M2", agent: "path:/usr/local/bin/claude", agentName: "Claude Code", signature: "not signed", pid: 100,
            startedIn: nil, via: nil, longGrants: longGrants, premium: premium, project: "/p", command: "Scripts/deploy.sh",
            program: AgentProgramBinding(program: "/p/Scripts/deploy.sh", contents: ["/p/Scripts/deploy.sh": "sha256:00"], display: "Scripts/deploy.sh"),
            reason: nil, secrets: [AgentGrantSecret(item: UUID(), field: ["password"], delivery: .env, name: "T")]
        )
    }
}
