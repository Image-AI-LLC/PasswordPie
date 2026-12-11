import Foundation
@testable import PasswordPieAgent
import XCTest

/// The waiting request's record, its subject and its limits, as plain values (docs/WAITING_REQUESTS.md, "The record",
/// "Time" and "Limits"). Recording itself, and the answer the caller hears, come in later stages.
final class AgentRequestsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_272_000)
    private let token = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let key = UUID(uuidString: "66666666-7777-8888-9999-AAAAAAAAAAAA")!

    private func binding(_ script: String = "sha256:aa") -> AgentProgramBinding {
        AgentProgramBinding(program: "/bin/sh", targets: ["/p/deploy.sh"], contents: ["/p/deploy.sh": script], display: "deploy.sh", environment: [:], added: [:])
    }

    private func ask(
        mac: String = "m2", agent: String = "claude", project: String = "/p", program: AgentProgramBinding? = nil, secrets: [AgentGrantSecret]? = nil,
        reason: String? = nil
    ) -> AgentRequestAsk {
        AgentRequestAsk(
            mac: mac, macName: "M2", agent: agent, agentName: "Claude Code", signature: "signed", longGrants: true, premium: true, project: project,
            command: "sh deploy.sh", program: program ?? binding(), reason: reason,
            secrets: secrets ?? [AgentGrantSecret(item: token, field: ["password"], delivery: .env, name: "TOKEN")]
        )
    }

    private func waiting(_ ask: AgentRequestAsk, at: Date? = nil, id: String? = nil) -> AgentWaitingRequest {
        AgentWaitingRequest(id: id ?? AgentWaitingRequest.newID(), ask: ask, at: at ?? now)
    }

    // MARK: The record

    func testARecordRoundTripsAsPlainJSONTheCoreLibraryReads() throws {
        var record = waiting(ask(), id: "6f1c2a9e0b7d4c53a1e08f2b9d3c7a10")
        record.texts = ["/p/deploy.sh": "#!/bin/sh\necho hi\n"]
        record.withoutText = ["/Users/ada/.npmrc": .notCarried]
        var data: [String: String] = [:]
        AgentWaitingRequests([record]).write(into: &data)
        XCTAssertEqual(AgentWaitingRequests(customData: data).all, [record])

        let text = try XCTUnwrap(data[AgentWaitingRequests.customDataKey])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        let stored = try XCTUnwrap((object["requests"] as? [[String: Any]])?.first)
        XCTAssertEqual(stored["id"] as? String, "6f1c2a9e0b7d4c53a1e08f2b9d3c7a10")
        XCTAssertEqual(stored["state"] as? String, "waiting")
        XCTAssertEqual(stored["asked"] as? Int, 1_780_272_000, "seconds since 1970, whole")
        XCTAssertEqual((stored["withoutText"] as? [String: String])?["/Users/ada/.npmrc"], "not carried")
        XCTAssertNotNil(stored["ask"] as? [String: Any])
        XCTAssertEqual(record.shortID, "6f1c2a9e")

        // Nothing to keep: the key goes.
        AgentWaitingRequests().write(into: &data)
        XCTAssertNil(data[AgentWaitingRequests.customDataKey])
    }

    func testWhatThisVersionCannotReadSurvivesReadAndWrite() throws {
        let key = AgentWaitingRequests.customDataKey
        var first = waiting(ask(), id: "aa")
        var data: [String: String] = [:]
        AgentWaitingRequests([first]).write(into: &data)
        // A record from a newer build, beside a readable one.
        let text = try XCTUnwrap(data[key])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        var list = try XCTUnwrap(object["requests"] as? [[String: Any]])
        var paused = list[0]
        paused["id"] = "bb"
        paused["state"] = "paused"
        list.append(paused)
        object["requests"] = list
        data[key] = String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)

        var requests = AgentWaitingRequests(customData: data)
        XCTAssertEqual(requests.all.map(\.id), ["aa"])
        first.state = .rejected
        requests.all = [first]
        requests.write(into: &data)
        let after = try XCTUnwrap(data[key])
        let stored = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(after.utf8)) as? [String: Any])?["requests"] as? [[String: Any]])
        XCTAssertEqual(stored.map { $0["id"] as? String }, ["aa", "bb"])
        XCTAssertEqual(stored.map { $0["state"] as? String }, ["rejected", "paused"])

        for unreadable in ["{\"version\":2,\"requests\":[]}", "{future", "{\"version\":1,\"requests\":[1]}"] {
            var held = [key: unreadable]
            var requests = AgentWaitingRequests(customData: held)
            XCTAssertTrue(requests.unreadable)
            requests.all.append(waiting(ask(), id: "cc"))
            requests.write(into: &held)
            XCTAssertEqual(held[key], unreadable)
        }
    }

    func testIDsAre16RandomBytesInHex() {
        let ids = (0..<50).map { _ in AgentWaitingRequest.newID() }
        XCTAssertEqual(Set(ids).count, 50)
        XCTAssertTrue(ids.allSatisfy { $0.count == 32 && $0.allSatisfy { "0123456789abcdef".contains($0) } })
    }

    func testWordsFromOutsideAreCutAndHoldNoControlOrDirectionCharacters() {
        let asked = AgentRequestAsk(
            mac: "m2", macName: "M2\u{202E}evil\n", agent: "a", agentName: String(repeating: "x", count: 500), signature: "s", longGrants: false,
            premium: false, project: "/p", command: "run\u{0007}", program: binding(), reason: "line\u{2028}two",
            secrets: []
        )
        XCTAssertEqual(asked.macName, "M2evil")
        XCTAssertEqual(asked.agentName.count, 80)
        XCTAssertEqual(asked.command, "run")
        XCTAssertEqual(asked.reason, "linetwo")
    }

    // MARK: The subject

    func testTheSubjectIsTheSameRequestAndNothingElse() {
        let base = ask()
        XCTAssertEqual(base.subject, ask().subject)
        XCTAssertEqual(base.subject.count, 64)
        // The order the secrets were asked in does not matter.
        let two = [AgentGrantSecret(item: token, field: ["password"], delivery: .env, name: "TOKEN"),
                   AgentGrantSecret(item: key, field: ["Key ID"], delivery: .env, name: "KEY_ID")]
        XCTAssertEqual(ask(secrets: two).subject, ask(secrets: two.reversed()).subject)
        // Each part changes it.
        let others = [
            ask(mac: "air"), ask(agent: "codex"), ask(project: "/q"), ask(program: binding("sha256:bb")), ask(secrets: two),
            ask(secrets: [AgentGrantSecret(item: token, field: ["password"], delivery: .file, name: "TOKEN")]),
            ask(secrets: [AgentGrantSecret(item: token, field: ["password"], delivery: .env, name: "OTHER")]),
        ]
        for other in others { XCTAssertNotEqual(other.subject, base.subject) }
        // The agent's own words are not part of it.
        XCTAssertEqual(ask(reason: "because").subject, base.subject)
        // Each part is written with its length: one part's end cannot be read as the next part's start.
        XCTAssertNotEqual(
            AgentWaitingRequest.subject(mac: "ab", agent: "c", project: "/p", programKey: "k", secrets: []),
            AgentWaitingRequest.subject(mac: "a", agent: "bc", project: "/p", programKey: "k", secrets: [])
        )
    }

    // MARK: Time

    func testListedFor48HoursExpiredAt49ByTheRecordingMacOnly() {
        let record = waiting(ask())
        XCTAssertTrue(AgentRequestLimits.isListed(record, now: now.addingTimeInterval(48 * 3600 - 1)))
        XCTAssertFalse(AgentRequestLimits.isListed(record, now: now.addingTimeInterval(48 * 3600)))
        XCTAssertFalse(AgentRequestLimits.isDueToExpire(record, mac: "m2", now: now.addingTimeInterval(49 * 3600 - 1)), "an hour late")
        XCTAssertTrue(AgentRequestLimits.isDueToExpire(record, mac: "m2", now: now.addingTimeInterval(49 * 3600)))
        XCTAssertFalse(AgentRequestLimits.isDueToExpire(record, mac: "pro", now: now.addingTimeInterval(100 * 3600)), "only the Mac whose clock wrote asked")
        var answered = record
        answered.state = .approved
        XCTAssertFalse(AgentRequestLimits.isDueToExpire(answered, mac: "m2", now: now.addingTimeInterval(100 * 3600)), "only over a waiting record")
        XCTAssertFalse(AgentRequestLimits.isListed(answered, now: now))
        XCTAssertTrue(AgentRequestLimits.arrivedInTime(record, seen: now.addingTimeInterval(49 * 3600 - 1)))
        XCTAssertFalse(AgentRequestLimits.arrivedInTime(record, seen: now.addingTimeInterval(49 * 3600)))
    }

    // MARK: Limits

    func testARepeatIsTheSameRecordAndIsBroughtUpToDateEvery12Hours() {
        let record = waiting(ask())
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [record], recent: [now], rejected: [:], now: now.addingTimeInterval(60)), .same(record.id))
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [record], recent: [now], rejected: [:], now: now.addingTimeInterval(12 * 3600)), .same(record.id))
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [record], recent: [now], rejected: [:], now: now.addingTimeInterval(12 * 3600 + 1)), .refresh(record.id))
        // Another Mac's record of the same subject is not this Mac's.
        var other = record
        other.ask.mac = "air"
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [other], recent: [], rejected: [:], now: now), .record)
        // An answered record is not the waiting one: a new request.
        var answered = record
        answered.state = .rejected
        answered.answer = .conflicting
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [answered], recent: [], rejected: [:], now: now), .record)
    }

    func testTheSixthWaitingIsNotRecorded() {
        let five = (0..<5).map { waiting(ask(project: "/p\($0)")) }
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: Array(five.prefix(4)), recent: [], rejected: [:], now: now), .record)
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: five, recent: [], rejected: [:], now: now), .refused(.waitingLimit))
        // Another Mac's do not count; this Mac's answered or expired ones do not count.
        let elsewhere = five.map { record -> AgentWaitingRequest in
            var record = record
            record.ask.mac = "air"
            return record
        }
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: elsewhere, recent: [], rejected: [:], now: now), .record)
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: five, recent: [], rejected: [:], now: now.addingTimeInterval(49 * 3600)), .record)
    }

    func testTheEleventhOfADayIsNotRecorded() {
        let ten = (0..<10).map { now.addingTimeInterval(TimeInterval(-$0 * 3600)) }
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [], recent: Array(ten.prefix(9)), rejected: [:], now: now), .record)
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [], recent: ten, rejected: [:], now: now), .refused(.dayLimit))
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [], recent: ten, rejected: [:], now: now.addingTimeInterval(86_400 - 9 * 3600)), .record, "a day after the oldest")
    }

    func testARejectedRequestIsNotRecordedAgainFor7Days() {
        let rejected = [ask().subject: now]
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [], recent: [], rejected: rejected, now: now.addingTimeInterval(7 * 86_400 - 1)), .refused(.rejected))
        XCTAssertEqual(AgentRequestLimits.decide(ask(), records: [], recent: [], rejected: rejected, now: now.addingTimeInterval(7 * 86_400)), .record)
        XCTAssertEqual(AgentRequestLimits.decide(ask(project: "/q"), records: [], recent: [], rejected: rejected, now: now), .record, "another request")
    }

    func testARecordOverItsSizeIsNotRecorded() {
        let big = AgentProgramBinding(
            program: "/bin/sh", targets: (0..<400).map { "/p/target-\($0)-" + String(repeating: "x", count: 30) }, contents: [:], display: "x",
            environment: [:], added: [:]
        )
        XCTAssertGreaterThan(AgentRequestLimits.size(of: ask(program: big)), AgentRequestLimits.recordBytes)
        XCTAssertEqual(AgentRequestLimits.decide(ask(program: big), records: [], recent: [], rejected: [:], now: now), .refused(.tooLarge))
        XCTAssertLessThan(AgentRequestLimits.size(of: ask()), AgentRequestLimits.recordBytes)
    }

    func testScriptTextIsCarriedUpTo16KiB() {
        let half = Data(String(repeating: "a", count: 8192).utf8)
        let carried = AgentRequestLimits.carried([
            (path: "/p/one.sh", bytes: half), (path: "/p/two.sh", bytes: half), (path: "/p/three.sh", bytes: Data("x".utf8)),
            (path: "/p/binary", bytes: Data([0x00, 0xFF, 0xFE])), (path: "/p/gone.sh", bytes: nil),
        ])
        XCTAssertEqual(Set(carried.texts.keys), ["/p/one.sh", "/p/two.sh"], "16,384 bytes together, and no more")
        XCTAssertEqual(carried.withoutText, ["/p/three.sh": .tooLarge, "/p/binary": .notText, "/p/gone.sh": .unreadable])
    }

    func testTheCapDropsOnlyWhatMayBeDropped() {
        func answered(_ state: AgentRequestState, days: Double, answer: AgentRequestAnswer? = nil) -> AgentWaitingRequest {
            var record = waiting(ask(project: "/p\(UUID())"), at: now.addingTimeInterval(-days * 86_400))
            record.state = state
            record.answer = answer
            return record
        }
        // Answered, 31 days ago: may be dropped. Unless a grant still in the file names it, or a one-use approval could
        // still be used.
        let old = answered(.rejected, days: 31, answer: AgentRequestAnswer(at: now.addingTimeInterval(-31 * 86_400).timeIntervalSince1970, mac: "pro"))
        XCTAssertTrue(AgentRequestLimits.mayDrop(old, grants: [], now: now))
        let grant = UUID().uuidString
        let lasting = answered(.approved, days: 31, answer: AgentRequestAnswer(length: .days30, ends: now.addingTimeInterval(86_400).timeIntervalSince1970, id: grant))
        XCTAssertFalse(AgentRequestLimits.mayDrop(lasting, grants: [grant], now: now))
        XCTAssertTrue(AgentRequestLimits.mayDrop(lasting, grants: [], now: now))
        let once = answered(.approved, days: 31, answer: AgentRequestAnswer(length: .once, ends: now.addingTimeInterval(60).timeIntervalSince1970, id: "a"))
        XCTAssertFalse(AgentRequestLimits.mayDrop(once, grants: [], now: now))
        XCTAssertFalse(AgentRequestLimits.mayDrop(answered(.used, days: 29), grants: [], now: now), "kept 30 days")
        XCTAssertTrue(AgentRequestLimits.mayDrop(answered(.waiting, days: 30), grants: [], now: now), "a waiting one whose Mac is gone")
        XCTAssertFalse(AgentRequestLimits.mayDrop(answered(.waiting, days: 29), grants: [], now: now))

        // 100 records, none old: the oldest answered one no permission rests on makes room; with none, no room.
        var full = (0..<99).map { answered(.waiting, days: Double($0) / 100) }
        let expired = answered(.expired, days: 2)
        full.append(expired)
        let room = AgentRequestLimits.makingRoom(in: full, grants: [], now: now)
        XCTAssertEqual(room?.count, 99)
        XCTAssertFalse(room?.contains { $0.id == expired.id } ?? true)
        var blocked = (0..<99).map { answered(.waiting, days: Double($0) / 100) }
        blocked.append(answered(.approved, days: 2, answer: AgentRequestAnswer(length: .days7, id: grant)))
        XCTAssertNil(AgentRequestLimits.makingRoom(in: blocked, grants: [grant], now: now))
        XCTAssertEqual(AgentRequestLimits.makingRoom(in: Array(full.prefix(10)), grants: [], now: now)?.count, 10, "room already")
    }

    func testLengthsOfferedAreOnceSevenAndThirtyDays() {
        XCTAssertEqual(AgentRequestLength.allCases.map(\.rawValue), ["once", "7d", "30d"])
        XCTAssertFalse(AgentRequestLength.once.needsPremium)
        XCTAssertTrue(AgentRequestLength.days7.needsPremium)
        XCTAssertTrue(AgentRequestLength.days30.needsPremium)
        XCTAssertEqual(AgentRequestLength.once.seconds, 7 * 86_400, "an unused one-use approval ends after 7 days")
        XCTAssertEqual(AgentRequestLength.days30.grantLength, .days30)
        XCTAssertNil(AgentRequestLength.once.grantLength)
    }
}
