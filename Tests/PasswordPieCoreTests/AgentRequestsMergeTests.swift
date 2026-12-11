import Foundation
@testable import PasswordPieCore
import XCTest

/// The requests a Mac nobody answered at passed to the owner's other Macs, merged record by record in every build
/// (docs/WAITING_REQUESTS.md, "Merging"). A state only moves on; two Macs that answered differently make a rejection; the
/// result is the same whichever copy is merged into which, in whatever order three copies meet, and merging twice
/// changes nothing. A standing permission whose request ended rejected is revoked, and stays so.
final class AgentRequestsMergeTests: XCTestCase {
    private let id = "6f1c2a9e0b7d4c53a1e08f2b9d3c7a10"
    private let ask = #"{"agent":"claude","mac":"m2","project":"/p","subject":"s1"}"#

    private func record(
        _ state: String, answer: String? = nil, asked: Int = 1000, first: Int = 1000, used: Int? = nil, texts: String? = nil,
        ask: String? = nil, id: String? = nil
    ) -> String {
        var parts = [#""id":"\#(id ?? self.id)""#, #""ask":\#(ask ?? self.ask)"#, #""first":\#(first)"#, #""asked":\#(asked)"#, #""state":"\#(state)""#]
        if let answer { parts.append(#""answer":\#(answer)"#) }
        if let used { parts.append(#""used":\#(used)"#) }
        if let texts { parts.append(#""texts":\#(texts)"#) }
        return "{" + parts.joined(separator: ",") + "}"
    }

    private func file(_ records: String...) -> String {
        #"{"requests":[\#(records.joined(separator: ","))],"version":1}"#
    }

    private func onlyRecord(_ text: String?, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(text).utf8)) as? [String: Any], file: file, line: line)
        let list = try XCTUnwrap(object["requests"] as? [[String: Any]], file: file, line: line)
        XCTAssertEqual(list.count, 1, file: file, line: line)
        return try XCTUnwrap(list.first, file: file, line: line)
    }

    private func state(_ text: String?) throws -> String { try onlyRecord(text)["state"] as? String ?? "" }
    private func answer(_ text: String?) throws -> String { AgentRequestsRecord.canonical(try onlyRecord(text)["answer"]) }

    private let approvedOnce = #"{"at":2000,"ends":600000,"id":"a1","length":"once","mac":"pro","macName":"MacBook Pro"}"#
    private let approved7 = #"{"at":2100,"ends":700000,"id":"g7","length":"7d","mac":"air","macName":"MacBook Air"}"#
    private let rejectedPro = #"{"at":2200,"mac":"pro","macName":"MacBook Pro"}"#
    private let rejectedAir = #"{"at":2300,"mac":"air","macName":"MacBook Air"}"#
    private let conflict = #"{"conflict":true}"#

    // MARK: Every pair of states

    /// The merged state of each pair, both ways round: waiting < approved, expired < rejected < used; approvals that are
    /// not the same, and an approval against an expiry, are a conflict.
    func testEveryPairOfStatesMergesTheSameBothWays() throws {
        let states: [(name: String, text: String)] = [
            ("waiting", record("waiting", texts: #"{"/p/run.sh":"echo"}"#)),
            ("approved once", record("approved", answer: approvedOnce)),
            ("approved 7d", record("approved", answer: approved7)),
            ("expired", record("expired")),
            ("rejected pro", record("rejected", answer: rejectedPro)),
            ("rejected air", record("rejected", answer: rejectedAir)),
            ("conflict", record("rejected", answer: conflict)),
            ("used", record("used", answer: approvedOnce, used: 3000)),
        ]
        let expected: [String: (state: String, answer: String?)] = [
            "waiting|waiting": ("waiting", nil),
            "waiting|approved once": ("approved", approvedOnce),
            "waiting|approved 7d": ("approved", approved7),
            "waiting|expired": ("expired", nil),
            "waiting|rejected pro": ("rejected", rejectedPro),
            "waiting|rejected air": ("rejected", rejectedAir),
            "waiting|conflict": ("rejected", conflict),
            "waiting|used": ("used", approvedOnce),
            "approved once|approved once": ("approved", approvedOnce),
            "approved once|approved 7d": ("rejected", conflict),
            "approved once|expired": ("rejected", conflict),
            "approved once|rejected pro": ("rejected", rejectedPro),
            "approved once|rejected air": ("rejected", rejectedAir),
            "approved once|conflict": ("rejected", conflict),
            "approved once|used": ("used", approvedOnce),
            "approved 7d|approved 7d": ("approved", approved7),
            "approved 7d|expired": ("rejected", conflict),
            "approved 7d|rejected pro": ("rejected", rejectedPro),
            "approved 7d|rejected air": ("rejected", rejectedAir),
            "approved 7d|conflict": ("rejected", conflict),
            "approved 7d|used": ("used", approvedOnce),
            "expired|expired": ("expired", nil),
            "expired|rejected pro": ("rejected", rejectedPro),
            "expired|rejected air": ("rejected", rejectedAir),
            "expired|conflict": ("rejected", conflict),
            "expired|used": ("used", approvedOnce),
            // Of two owner's rejections, the answer that sorts first as text; the owner's counts over a conflict.
            "rejected pro|rejected pro": ("rejected", rejectedPro),
            "rejected pro|rejected air": ("rejected", min(rejectedPro, rejectedAir)),
            "rejected pro|conflict": ("rejected", rejectedPro),
            "rejected pro|used": ("used", approvedOnce),
            "rejected air|rejected air": ("rejected", rejectedAir),
            "rejected air|conflict": ("rejected", rejectedAir),
            "rejected air|used": ("used", approvedOnce),
            "conflict|conflict": ("rejected", conflict),
            "conflict|used": ("used", approvedOnce),
            "used|used": ("used", approvedOnce),
        ]
        for (i, a) in states.enumerated() {
            for b in states[i...] {
                let want = try XCTUnwrap(expected["\(a.name)|\(b.name)"], "\(a.name)|\(b.name)")
                let one = AgentRequestsRecord.merged(file(a.text), file(b.text))
                let two = AgentRequestsRecord.merged(file(b.text), file(a.text))
                XCTAssertEqual(try state(one), want.state, "\(a.name) into \(b.name)")
                XCTAssertEqual(try state(two), want.state, "\(b.name) into \(a.name)")
                XCTAssertEqual(try answer(one), want.answer.map { AgentRequestsRecord.canonical(try? JSONSerialization.jsonObject(with: Data($0.utf8))) } ?? "")
                XCTAssertEqual(AgentRequestsRecord.canonical(try onlyRecord(one)), AgentRequestsRecord.canonical(try onlyRecord(two)), "\(a.name)|\(b.name)")
                // Texts are kept only while the merged state is waiting.
                XCTAssertEqual(try onlyRecord(one)["texts"] != nil, want.state == "waiting", "\(a.name)|\(b.name)")
            }
        }
    }

    func testARecordNeverGoesBack() throws {
        // A copy that still holds it waiting cannot make an answered one wait again.
        let answered = file(record("approved", answer: approvedOnce))
        XCTAssertEqual(AgentRequestsRecord.merged(answered, file(record("waiting"))), answered, "nothing new: the text is kept as it is")
        // A copy that holds it approved cannot bring back one that was used.
        let used = file(record("used", answer: approvedOnce, used: 3000))
        XCTAssertEqual(AgentRequestsRecord.merged(used, answered), used)
        XCTAssertEqual(try state(AgentRequestsRecord.merged(answered, used)), "used")
    }

    func testTimesAndTextsMergeByTheirOwnOrder() throws {
        let here = file(record("waiting", asked: 5000, first: 1000, texts: #"{"/p/a.sh":"b","/p/b.sh":"x"}"#))
        let there = file(record("waiting", asked: 9000, first: 2000, texts: #"{"/p/a.sh":"a","/p/c.sh":"y"}"#))
        for merged in [AgentRequestsRecord.merged(here, there), AgentRequestsRecord.merged(there, here)] {
            let record = try onlyRecord(merged)
            XCTAssertEqual(record["first"] as? Int, 1000, "the earlier")
            XCTAssertEqual(record["asked"] as? Int, 9000, "the later")
            XCTAssertEqual(record["texts"] as? [String: String], ["/p/a.sh": "a", "/p/b.sh": "x", "/p/c.sh": "y"], "per path, the one that sorts first")
        }
        let used = [file(record("used", answer: approvedOnce, used: 4000)), file(record("used", answer: approvedOnce, used: 3000))]
        XCTAssertEqual(try onlyRecord(AgentRequestsRecord.merged(used[0], used[1]))["used"] as? Int, 3000)
        XCTAssertEqual(try onlyRecord(AgentRequestsRecord.merged(used[1], used[0]))["used"] as? Int, 3000)
    }

    func testTwoCopiesThatDifferInWhatWasAskedAreNotTheSameRequest() throws {
        let other = #"{"agent":"claude","mac":"m2","project":"/elsewhere","subject":"s2"}"#
        for (a, b) in [("waiting", "waiting"), ("waiting", "approved"), ("approved", "approved")] {
            let here = file(record(a, answer: a == "approved" ? approvedOnce : nil))
            let there = file(record(b, answer: b == "approved" ? approvedOnce : nil, ask: other))
            for merged in [AgentRequestsRecord.merged(here, there), AgentRequestsRecord.merged(there, here)] {
                XCTAssertEqual(try state(merged), "rejected", "never waiting or approved")
                XCTAssertEqual(try answer(merged), conflict)
                XCTAssertEqual(AgentRequestsRecord.canonical(try onlyRecord(merged)["ask"]), min(ask, other), "the ask that sorts first")
            }
        }
        // Already past a conflict: the owner's rejection or a use stays as it is.
        let usedHere = file(record("used", answer: approvedOnce, used: 3000))
        XCTAssertEqual(try state(AgentRequestsRecord.merged(usedHere, file(record("waiting", ask: other)))), "used")
    }

    // MARK: Order of meeting

    func testThreeCopiesInEveryOrderAndACopyMergedTwice() throws {
        let copies = [
            file(record("waiting", asked: 1000), record("waiting", id: "b2")),
            file(record("approved", answer: approvedOnce, asked: 1500), record("rejected", answer: rejectedAir, id: "b2")),
            file(record("rejected", answer: rejectedPro, asked: 1200), record("waiting", texts: #"{"/p/x":"1"}"#, id: "c3")),
        ]
        var results: Set<String> = []
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            var text: String? = copies[order[0]]
            for index in order.dropFirst() { text = AgentRequestsRecord.merged(text, copies[index]) }
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(text).utf8)))
            results.insert(AgentRequestsRecord.canonical(object))
            // Merging any copy again changes nothing.
            for copy in copies { XCTAssertEqual(AgentRequestsRecord.merged(text, copy), text) }
            XCTAssertEqual(AgentRequestsRecord.merged(text, text), text)
        }
        XCTAssertEqual(results.count, 1, "the same whatever order three copies meet in")
    }

    func testWhatThisVersionCannotReadIsLeftAlone() {
        let here = file(record("waiting"))
        XCTAssertEqual(AgentRequestsRecord.merged(here, nil), here)
        XCTAssertEqual(AgentRequestsRecord.merged(nil, here), here)
        XCTAssertEqual(AgentRequestsRecord.merged("{future", here), "{future")
        XCTAssertEqual(AgentRequestsRecord.merged(here, "{future"), here)
        XCTAssertEqual(AgentRequestsRecord.merged(here, #"{"requests":[],"version":2}"#), here, "another version is not read")
        // A record in a state this version does not know is kept here and ignored from the other copy.
        let unknown = file(record("paused", id: "ff"))
        XCTAssertEqual(AgentRequestsRecord.merged(here, unknown), here)
        let kept = AgentRequestsRecord.merged(unknown, here)
        XCTAssertTrue(kept?.contains("paused") == true)
        XCTAssertTrue(kept?.contains(id) == true)
    }

    // MARK: Clocks

    /// Each Mac writes its own clock's times. The recording Mac's clock writes `asked` and `expired`; another Mac 50
    /// minutes or 3 hours off approves. Whatever order the copies meet in, the record never goes back to waiting, and
    /// approved-then-expired is a conflict, never an approval.
    func testClocksThatDifferDoNotMakeARecordChangeBack() throws {
        for skew in [50 * 60, 3 * 3600, -3 * 3600] {
            let asked = 1_780_272_000
            let waiting = file(record("waiting", asked: asked, first: asked))
            // The owner's Mac approves 47 hours after `asked` by its own clock, which is `skew` ahead of the recorder's.
            let approval = #"{"at":\#(asked + 47 * 3600 + skew),"ends":\#(asked + 47 * 3600 + skew + 604_800),"id":"a1","length":"once","mac":"pro"}"#
            let approved = file(record("approved", answer: approval, asked: asked, first: asked))
            // The recording Mac, which has not seen the approval, expires it at 49 hours by its own clock.
            let expired = file(record("expired", asked: asked, first: asked))
            for (a, b) in [(waiting, approved), (approved, waiting)] {
                XCTAssertEqual(try state(AgentRequestsRecord.merged(a, b)), "approved")
            }
            for (a, b) in [(approved, expired), (expired, approved)] {
                let merged = AgentRequestsRecord.merged(a, b)
                XCTAssertEqual(try state(merged), "rejected", "an approval that met an expiry does not count")
                XCTAssertEqual(try answer(merged), conflict)
                for again in [waiting, approved, expired] {
                    XCTAssertEqual(try state(AgentRequestsRecord.merged(merged, again)), "rejected", "and never comes back")
                }
            }
        }
    }

    // MARK: Grants made from a request

    private let grantID = "9A3C4F1E-2B6D-4E8F-A1B2-C3D4E5F60718"

    private func grants(request: String? = nil, revoked: String? = nil) -> String {
        let named = request.map { #","request":"\#($0)""# } ?? ""
        let grant = #"{"agent":"claude","ends":790000000,"id":"\#(grantID)","length":"7d","mac":"m2"\#(named)}"#
        let other = #"{"agent":"claude","ends":790000000,"id":"11111111-1111-1111-1111-111111111111","length":"7d","mac":"m2"}"#
        return #"{"grants":[\#(grant),\#(other)],\#(revoked.map { #""revoked":\#($0),"# } ?? "")"version":1}"#
    }

    func testAGrantWhoseRequestIsRejectedIsRevokedUntilItsEnd() throws {
        let rejected = file(record("rejected", answer: conflict))
        let text = try XCTUnwrap(AgentGrantsRecord.revokingRejected(grants(request: id), requests: rejected))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual((object["grants"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["11111111-1111-1111-1111-111111111111"])
        let revoked = try XCTUnwrap(object["revoked"] as? [[String: Any]])
        XCTAssertEqual(revoked.compactMap { $0["id"] as? String }, [grantID])
        XCTAssertEqual(revoked.first?["ends"] as? Int, 790_000_000)
        // Approved, waiting or used: nothing changes. A grant without a request: nothing changes.
        for state in [record("approved", answer: approved7), record("waiting"), record("used", answer: approvedOnce, used: 1)] {
            XCTAssertEqual(AgentGrantsRecord.revokingRejected(grants(request: id), requests: file(state)), grants(request: id))
        }
        XCTAssertEqual(AgentGrantsRecord.revokingRejected(grants(), requests: rejected), grants())
        XCTAssertEqual(AgentGrantsRecord.revokingRejected(grants(request: "other"), requests: rejected), grants(request: "other"))
    }

    /// Through a real merge: the rejection on one Mac meets the grant on the other, either way round, and the grant is
    /// revoked. Then the record is dropped (30 days on), and an older copy that still holds the grant and the approval is
    /// merged: the revoked list keeps it out.
    func testARejectedApprovalDoesNotComeBackAfterItsRecordIsDropped() throws {
        let approvedHere = file(record("approved", answer: #"{"at":2100,"ends":790000000,"id":"\#(grantID)","length":"7d","mac":"pro"}"#))
        var pro = MergeCopy()
        pro.customData = [(AgentGrantsRecord.customDataKey, grants(request: id), nil), (AgentRequestsRecord.customDataKey, approvedHere, nil)]
        var air = MergeCopy()
        air.customData = [(AgentRequestsRecord.customDataKey, file(record("rejected", answer: rejectedAir)), nil)]

        let one = try merged(try air.vault(), into: try pro.vault())
        let two = try merged(try pro.vault(), into: try air.vault())
        for outcome in [one, two] {
            let grants = try XCTUnwrap(outcome.vault.customData[AgentGrantsRecord.customDataKey])
            XCTAssertFalse(grants.contains(#""request""#), "the grant itself is gone")
            XCTAssertTrue(grants.contains(grantID), "and listed as revoked")
            XCTAssertEqual(try state(outcome.vault.customData[AgentRequestsRecord.customDataKey]), "rejected")
        }

        // Later the record is dropped from the file; an older copy, with the grant and the approval, arrives.
        var later = one.vault
        later.customData[AgentRequestsRecord.customDataKey] = nil
        later = try KDBX.load(data: try KDBX.save(vault: &later, password: "secret"), password: "secret")
        XCTAssertNil(later.customData[AgentRequestsRecord.customDataKey])
        let again = try merged(try pro.vault(), into: later)
        let text = try XCTUnwrap(again.vault.customData[AgentGrantsRecord.customDataKey])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertFalse((object["grants"] as? [[String: Any]] ?? []).contains { $0["id"] as? String == grantID }, "the revoked grant does not come back")
        XCTAssertEqual(try state(again.vault.customData[AgentRequestsRecord.customDataKey]), "approved", "the old record is back, harmless: its grant stays revoked")
    }

    func testRequestsMergeThroughARealMergeEitherWayRound() throws {
        var here = MergeCopy()
        here.customData = [(AgentRequestsRecord.customDataKey, file(record("waiting"), record("waiting", id: "b2")), nil)]
        var there = MergeCopy()
        there.customData = [(AgentRequestsRecord.customDataKey, file(record("approved", answer: approvedOnce)), 999_999)]
        let one = try merged(try there.vault(), into: try here.vault())
        let two = try merged(try here.vault(), into: try there.vault())
        XCTAssertEqual(one.vault.customData[AgentRequestsRecord.customDataKey], two.vault.customData[AgentRequestsRecord.customDataKey])
        XCTAssertTrue(one.report.changed)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(one.vault.customData[AgentRequestsRecord.customDataKey]).utf8)) as? [String: Any])
        XCTAssertEqual((object["requests"] as? [[String: Any]])?.map { "\($0["id"]!) \($0["state"]!)" }, ["\(id) approved", "b2 waiting"].sorted())
        XCTAssertFalse(try merged(try here.vault(), into: one.vault).report.changed, "an older copy adds nothing")
    }
}
