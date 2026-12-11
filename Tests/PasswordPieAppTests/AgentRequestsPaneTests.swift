#if PP_DIRECT
import AppKit
@testable import PasswordPieAgent
@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// Requests from other Macs on the owner's Mac (docs/WAITING_REQUESTS.md, "On the owner's Mac"): saying so once, what
/// the setting and the dialog say it is for, and Allow Once from the list. A real database file in a temporary folder,
/// the real session and `AgentAccess`, with a stand-in for Touch ID and preferences of each test's own.
@MainActor
final class AgentRequestsPaneTests: XCTestCase {
    private var directory: URL!
    private var database: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private let value = "request-pane-value-4471"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("requests-pane-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = directory.appendingPathComponent("Agents.kdbx")
        setenv("PASSWORDPIE_DB", database.path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        UserDefaults.standard.set(true, forKey: "touchIDDeclined.\(database.path)")
        // The switch is turned on by the test's database, not by the migration (AgentSwitchTests).
        VaultSession.agentDefaults.set(true, forKey: VaultSession.agentSwitchMigratedKey)
        suite = "requests-pane-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDownWithError() throws {
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        for key in ["touchIDDeclined", "touchIDEnabled", "touchIDUnlockedAt", "touchIDStale"] {
            UserDefaults.standard.removeObject(forKey: "\(key).\(database.path)")
        }
        VaultSession.agentDefaults.removeObject(forKey: VaultSession.agentSwitchMigratedKey)
        VaultSession.agentDefaults.removeObject(forKey: VaultSession.agentHintsKey)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Setting up

    /// Agents.kdbx unlocked, its switch on, holding Agents/Token shared with agents.
    private func openDatabase() throws -> (VaultSession, UUID) {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.setAgentsMayUse(database.path, true)
        var entry = VaultEntry(groupPath: ["Agents"])
        entry.title = "Token"
        entry.password = value
        session.saveEditing(entry)
        session.setFolderSharedWithAgents(["Agents"], true, in: database.path)
        let id = try XCTUnwrap(session.entries.first { $0.title == "Token" }?.id)
        XCTAssertEqual(session.agentOpenDatabases, [database.path])
        return (session, id)
    }

    private func access(_ session: VaultSession, confirmation: OwnerConfirmation) -> AgentAccess {
        AgentAccess(
            session: session, defaults: defaults, logURL: directory.appendingPathComponent("activity.jsonl"),
            approver: AgentApprovalController(confirmation: confirmation, show: { _ in {} }), confirmation: confirmation,
            hasPremium: { true }, mac: "this-mac", macName: { "MacBook Pro" },
            linkFolder: directory.appendingPathComponent("bin")
        )
    }

    /// A request the M2 recorded: nobody answered there.
    private func record(_ item: UUID, command: String = "Scripts/deploy.sh", mac: String = "other-mac", macName: String = "M2") -> AgentWaitingRequest {
        let project = "/Users/someone/project"
        let ask = AgentRequestAsk(
            mac: mac, macName: macName, agent: "claude-code", agentName: "Claude Code", signature: "signed by Anthropic PBC",
            longGrants: true, premium: true, project: project, command: command,
            program: AgentProgramBinding(program: project + "/" + command, display: command),
            secrets: [AgentGrantSecret(item: item, field: ["password"], delivery: .env, name: "TOKEN")]
        )
        return AgentWaitingRequest(ask: ask, at: Date())
    }

    /// Adds `record` to the database's custom data, as a merge of the M2's copy would, and writes the file.
    private func write(_ record: AgentWaitingRequest, into session: VaultSession) async throws {
        let written = await withCheckedContinuation { continuation in
            session.changeAgentCustomData(in: database.path, { customData in
                var records = AgentWaitingRequests(customData: customData)
                records.all.append(record)
                records.write(into: &customData)
                return true
            }, then: { continuation.resume(returning: $0) })
        }
        XCTAssertTrue(written)
        await session.savesSettled()
    }

    private func onDisk() throws -> [AgentWaitingRequest] {
        let vault = try KDBX.load(data: try Data(contentsOf: database), password: "pw", keyFile: nil)
        return AgentWaitingRequests(customData: vault.customData).all
    }

    // MARK: Saying so once

    func testARequestFromAnotherMacIsAnnouncedOnce() async throws {
        let (session, item) = try openDatabase()
        let access = access(session, confirmation: Answers(true))
        var raised = 0
        access.onRequestsWaiting = { raised += 1 }
        access.refreshRequests(force: true)
        XCTAssertEqual(access.unannouncedRequests, 0)

        try await write(record(item), into: session)
        access.refreshRequests(force: true)
        XCTAssertEqual(access.otherMacRequests.count, 1)
        XCTAssertEqual(access.unannouncedRequests, 1)
        XCTAssertEqual(AgentAccess.requestsNotice(access.unannouncedRequests), "1 request from another Mac is waiting")
        XCTAssertEqual(PanelController.noticeLine(chromeBatch: nil, mergeNotice: nil, requests: access.unannouncedRequests)?.summary,
                       "1 request from another Mac is waiting")
        XCTAssertGreaterThanOrEqual(raised, 1, "the dot is told")
        // One row: requests before what a merge left to say, after a file that cannot be read.
        XCTAssertEqual(PanelController.notice(chromeBatch: nil, mergeNotice: .changedOnBoth(2), requests: 1), .requests)
        XCTAssertEqual(PanelController.notice(chromeBatch: nil, mergeNotice: .unreadable(file: "Agents.kdbx", reason: "r"), requests: 1), .merge)

        access.announceRequests()
        XCTAssertEqual(access.unannouncedRequests, 0)
        access.refreshRequests(force: true)
        XCTAssertEqual(access.unannouncedRequests, 0, "an announced request never raises it again")
        XCTAssertEqual(access.otherMacRequests.count, 1, "it is still listed")
        XCTAssertNil(PanelController.noticeLine(chromeBatch: nil, mergeNotice: nil, requests: access.unannouncedRequests))

        try await write(record(item, command: "Scripts/release.sh"), into: session)
        access.refreshRequests(force: true)
        XCTAssertEqual(access.otherMacRequests.count, 2)
        XCTAssertEqual(access.unannouncedRequests, 1, "only the new one")
    }

    // MARK: What it is for

    func testTheSettingTheDialogAndTheAnswerSayWhatItIsFor() throws {
        let setting = AgentsPane.askOtherMacsNote
        XCTAssertTrue(setting.contains("runs again from the same project folder"), setting)
        XCTAssertTrue(setting.contains("not started again"), "a job that exited is not woken")
        XCTAssertTrue(setting.contains("fresh git worktree"), "a new folder asks again")
        XCTAssertTrue(setting.contains("travelled to that Mac and back"), "the file has to travel both ways")

        let dialog = AgentRequestReview.whatItIsFor.joined(separator: " ")
        XCTAssertEqual(AgentRequestReview.whatItIsFor.count, 3)
        XCTAssertTrue(dialog.contains("runs again from the same project folder"), dialog)

        let answer = AgentRefusal.line(.askedOwner, detail: "x")
        XCTAssertTrue(answer.contains("passed to the owner's other Macs"), answer)

        let (session, _) = try openDatabase()
        let access = access(session, confirmation: Answers(true))
        XCTAssertFalse(access.askOtherMacs, "off by default")
        XCTAssertFalse(defaults.bool(forKey: AgentConstants.askOtherMacsKey))
        access.setAskOtherMacs(true)
        XCTAssertTrue(access.askOtherMacs)
        XCTAssertTrue(defaults.bool(forKey: AgentConstants.askOtherMacsKey))
        XCTAssertTrue(access.waitingRequests.isOn(), "the broker reads the same preference")
    }

    // MARK: Allow Once from the list

    func testAllowOnceFromTheListWritesTheRecordAfterTouchID() async throws {
        let (session, item) = try openDatabase()
        let answers = Answers(false)
        let access = access(session, confirmation: answers)
        let asked = record(item)
        try await write(asked, into: session)
        access.refreshRequests(force: true)
        let row = try XCTUnwrap(access.otherMacRequests.first)
        XCTAssertNotNil(access.review(row).rows, "the item is in this Mac's copy and shared")

        let refused = await access.approveRequest(row, length: .once)
        XCTAssertNotNil(refused, "Touch ID said no")
        await session.savesSettled()
        XCTAssertEqual(try onDisk().map(\.state), [.waiting], "nothing written")

        answers.answer = true
        let done = await access.approveRequest(row, length: .once)
        XCTAssertNil(done)
        await session.savesSettled()
        let records = try onDisk()
        XCTAssertEqual(records.map(\.id), [asked.id])
        XCTAssertEqual(records.first?.state, .approved)
        XCTAssertEqual(records.first?.answer?.length, .once)
        XCTAssertEqual(records.first?.answer?.mac, "this-mac")
        XCTAssertEqual(AgentGrants(customData: try KDBX.load(data: try Data(contentsOf: database), password: "pw", keyFile: nil).customData).all, [],
                       "a one-use approval is the record, not a grant")
        XCTAssertEqual(access.otherMacRequests, [], "no longer waiting")
        XCTAssertEqual(access.oneUseApprovals.map(\.id), [asked.id], "listed where it can be taken back")
    }

    // MARK: The dialog

    /// Without Premium here, 7 and 30 days open the Premium window and approve nothing; an item missing here leaves only
    /// Reject.
    func testTheDialogOpensThePremiumWindowForALastingLengthWithoutPremium() async throws {
        let (session, item) = try openDatabase()
        let access = access(session, confirmation: Answers(true))
        try await write(record(item), into: session)
        access.refreshRequests(force: true)
        let row = try XCTUnwrap(access.otherMacRequests.first)
        var premiumShown = 0
        var approved: [AgentRequestLength] = []
        let model = AgentRequestDialogModel(
            row: row, review: access.review(row), approve: { approved.append($0); return nil }, reject: { nil },
            hasPremium: { false }, showPremium: { premiumShown += 1 }
        )
        XCTAssertTrue(model.canChoose(.days7), "it can be chosen: it opens the Premium window")
        model.allow(.days7)
        XCTAssertEqual(premiumShown, 1)
        XCTAssertEqual(approved, [])

        var closed = false
        model.close = { closed = true }
        model.allow(.once)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(approved, [.once])
        XCTAssertTrue(closed)

        var missing = record(item)
        missing.ask.secrets = [AgentGrantSecret(item: UUID(), field: ["password"], delivery: .env, name: "TOKEN")]
        let gone = AgentAccess.RequestRow(database: database.path, record: missing)
        let onlyReject = AgentRequestDialogModel(
            row: gone, review: access.review(gone), approve: { _ in nil }, reject: { nil }, hasPremium: { true }, showPremium: {}
        )
        XCTAssertTrue(onlyReject.itemMissing)
        XCTAssertFalse(onlyReject.canChoose(.once))
        XCTAssertFalse(onlyReject.canChoose(.days7))

        // Premium bought from the Premium window this dialog opened: 7 and 30 days can be chosen at once.
        var bought = false
        var withoutPremium = access.review(row)
        withoutPremium.lastingNote = AgentRequestReview.premiumHereNote
        let buying = AgentRequestDialogModel(
            row: row, review: withoutPremium, approve: { approved.append($0); return nil }, reject: { nil },
            hasPremium: { bought }, showPremium: { bought = true }
        )
        XCTAssertNotNil(buying.review.lastingNote)
        buying.allow(.days7)
        XCTAssertTrue(bought)
        XCTAssertNil(buying.review.lastingNote)
        XCTAssertFalse(buying.opensPremiumWindow(.days7))
        XCTAssertTrue(buying.canChoose(.days7))
        buying.allow(.days7)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(approved.last, .days7)
    }

    func testRejectAllAndRevokeSayWhatCouldNotBeWritten() async throws {
        let (session, item) = try openDatabase()
        let access = access(session, confirmation: Answers(true))
        let first = record(item, command: "Scripts/a.sh")
        let second = record(item, command: "Scripts/b.sh")
        try await write(first, into: session)
        try await write(second, into: session)
        access.refreshRequests(force: true)
        XCTAssertEqual(access.otherMacRequests.count, 2)
        // The second was answered on another Mac meanwhile; the list has not been read again.
        let answered = await withCheckedContinuation { continuation in
            session.changeAgentCustomData(in: database.path, { customData in
                var records = AgentWaitingRequests(customData: customData)
                guard let index = records.all.firstIndex(where: { $0.id == second.id }) else { return false }
                records.all[index].state = .rejected
                records.all[index].answer = AgentRequestAnswer(at: Date().timeIntervalSince1970.rounded(), mac: "air", macName: "MacBook Air")
                records.write(into: &customData)
                return true
            }, then: { continuation.resume(returning: $0) })
        }
        XCTAssertTrue(answered)
        await session.savesSettled()
        await access.rejectAllRequests()
        XCTAssertNil(access.requestsProblem, "the one answered meanwhile is not a failed write")
        XCTAssertTrue(access.otherMacRequests.isEmpty)

        // A one-use approval whose Revoke cannot be written: the pane says so, and it is still listed.
        let third = record(item, command: "Scripts/c.sh")
        try await write(third, into: session)
        access.refreshRequests(force: true)
        let row = try XCTUnwrap(access.otherMacRequests.first { $0.record.id == third.id })
        let why = await access.approveRequest(row, length: .once)
        XCTAssertNil(why)
        await session.savesSettled()
        access.refreshRequests(force: true)
        let approval = try XCTUnwrap(access.oneUseApprovals.first { $0.record.id == third.id })
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: database.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: database.path) }
        await access.revokeOneUse(approval)
        await session.savesSettled()
        if access.oneUseApprovals.contains(where: { $0.record.id == third.id }) {
            XCTAssertEqual(access.requestsProblem, AgentAccess.revokeOneUseFailed)
        } else {
            XCTFail("the write was expected to fail with the folder read-only")
        }
    }

    func testAGrantFromARequestIsListedOnceAndRejectingAnAnsweredOneIsNoProblem() async throws {
        let (session, item) = try openDatabase()
        let access = access(session, confirmation: Answers(true))
        // A request this Mac recorded, approved for 7 days here: a grant for this Mac, made from a request.
        let own = record(item, mac: "this-mac", macName: "MacBook Pro")
        try await write(own, into: session)
        access.refreshRequests(force: true)
        let row = try XCTUnwrap(access.otherMacRequests.first { $0.record.id == own.id })
        let why = await access.approveRequest(row, length: .days7)
        XCTAssertNil(why)
        await session.savesSettled()
        access.refreshStanding()
        XCTAssertEqual(access.grantsFromRequests.flatMap(\.grants).filter { $0.request == own.id }.count, 1)
        XCTAssertTrue(access.standing.allSatisfy { $0.request == nil }, "not listed twice")
        // Reject on a row whose request was answered meanwhile: it leaves the list, and nothing failed.
        await access.rejectRequest(row)
        XCTAssertNil(access.requestsProblem)
    }

    // MARK: Taking it back

    /// Revoke, Revoke All, unsharing an item and turning the database's switch off each end a one-use approval not used
    /// yet: its record is rejected, as the owner's rejection, in the file.
    func testWhatEndsAGrantEndsAOneUseApproval() async throws {
        let (session, item) = try openDatabase()
        let access = access(session, confirmation: Answers(true))
        func approvedOnce(_ command: String) async throws -> AgentWaitingRequest {
            let request = record(item, command: command)
            try await write(request, into: session)
            access.refreshRequests(force: true)
            let row = try XCTUnwrap(access.otherMacRequests.first { $0.record.id == request.id })
            let why = await access.approveRequest(row, length: .once)
            XCTAssertNil(why)
            await session.savesSettled()
            XCTAssertEqual(try onDisk().first { $0.id == request.id }?.state, .approved)
            return request
        }
        func ended(_ request: AgentWaitingRequest, line: UInt = #line) async throws {
            for _ in 0..<100 where try onDisk().first(where: { $0.id == request.id })?.isOwnersRejection != true {
                try await Task.sleep(nanoseconds: 50_000_000)
                await session.savesSettled()
            }
            XCTAssertEqual(try onDisk().first { $0.id == request.id }?.isOwnersRejection, true, line: line)
        }

        let revoked = try await approvedOnce("Scripts/a.sh")
        access.refreshRequests(force: true)
        await access.revokeOneUse(try XCTUnwrap(access.oneUseApprovals.first { $0.record.id == revoked.id }))
        await session.savesSettled()
        try await ended(revoked)

        let all = try await approvedOnce("Scripts/b.sh")
        access.revokeAll()
        try await ended(all)

        let unshared = try await approvedOnce("Scripts/c.sh")
        session.setFolderSharedWithAgents(["Agents"], false, in: database.path)
        await session.savesSettled()
        try await ended(unshared)

        session.setFolderSharedWithAgents(["Agents"], true, in: database.path)
        await session.savesSettled()
        let switchedOff = try await approvedOnce("Scripts/d.sh")
        session.setAgentsMayUse(database.path, false)
        await session.savesSettled()
        try await ended(switchedOff)
    }
}

@MainActor
private final class Answers: OwnerConfirmation {
    var answer: Bool
    init(_ answer: Bool) { self.answer = answer }
    func confirm(reason: String) async -> Bool { answer }
    func cancel() {}
}
#endif
