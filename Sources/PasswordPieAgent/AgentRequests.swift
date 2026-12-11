import CryptoKit
import Foundation

// Requests a Mac nobody answered at passes to the owner's other Macs (docs/WAITING_REQUESTS.md). A request no standing
// permission covers that waited its full 2 minutes is recorded in the database that holds its items; the owner answers
// it on the Mac they are at; the file travels back, and the job's next run from the same project folder is covered.
// This file is the record, its subject and its limits, as plain values and functions. The merge of two copies of the
// file is in the core library (`AgentRequestsRecord`), in every build.

/// Where a waiting request is.
public enum AgentRequestState: String, Codable, Sendable, CaseIterable {
    case waiting, approved, expired, rejected, used
}

/// The lengths the owner may approve a waiting request for. Not "this agent session" (it is over by morning) and not
/// 8 hours (it ends before the next night).
public enum AgentRequestLength: String, Codable, Sendable, CaseIterable {
    case once
    case days7 = "7d"
    case days30 = "30d"

    public var seconds: TimeInterval {
        switch self {
        case .once: return AgentRequestLimits.oneUseLasts
        case .days7: return AgentGrantLength.days7.seconds
        case .days30: return AgentGrantLength.days30.seconds
        }
    }

    /// The standing permission's length, for 7 and 30 days.
    public var grantLength: AgentGrantLength? {
        switch self {
        case .once: return nil
        case .days7: return .days7
        case .days30: return .days30
        }
    }

    /// Once is free; 7 and 30 days are Premium.
    public var needsPremium: Bool { self != .once }

    /// "once", "7 days", "30 days".
    public var label: String {
        switch self {
        case .once: return "once"
        case .days7: return "7 days"
        case .days30: return "30 days"
        }
    }
}

/// What was asked. Written once by the recording Mac and never changed.
public struct AgentRequestAsk: Codable, Equatable, Sendable {
    /// The recording Mac's identifier (`AgentMacIdentity`): what a permission made from this request is bound to.
    public var mac: String
    /// Its computer name, for the owner's eyes only.
    public var macName: String
    /// The agent as a grant is bound to it (`AgentCaller.grantIdentity`), and in the words its window shows.
    public var agent: String
    public var agentName: String
    public var signature: String
    public var pid: Int32?
    public var startedIn: String?
    public var via: String?
    /// Whether that caller may hold a permission longer than its session.
    public var longGrants: Bool
    /// Whether PasswordPie on the recording Mac had Premium when it recorded.
    public var premium: Bool
    public var project: String
    public var command: String?
    /// The program binding, whole, as a grant keeps it. Its `key` is what a permission must equal.
    public var program: AgentProgramBinding
    public var reason: String?
    public var secrets: [AgentGrantSecret]
    /// `AgentWaitingRequest.subject(…)`: two requests with the same subject are the same request.
    public var subject: String

    public init(
        mac: String, macName: String, agent: String, agentName: String, signature: String, pid: Int32? = nil, startedIn: String? = nil,
        via: String? = nil, longGrants: Bool, premium: Bool, project: String, command: String?, program: AgentProgramBinding,
        reason: String? = nil, secrets: [AgentGrantSecret]
    ) {
        self.mac = mac
        self.macName = AgentRequestText.clean(macName, limit: 80)
        self.agent = agent
        self.agentName = AgentRequestText.clean(agentName, limit: 80)
        self.signature = AgentRequestText.clean(signature, limit: 200)
        self.pid = pid
        self.startedIn = startedIn.map { AgentRequestText.clean($0, limit: 80) }
        self.via = via.map { AgentRequestText.clean($0, limit: 200) }
        self.longGrants = longGrants
        self.premium = premium
        self.project = project
        self.command = command.map { AgentRequestText.clean($0, limit: 2000) }
        self.program = program
        self.reason = reason.map { AgentRequestText.clean($0, limit: 500) }
        self.secrets = secrets
        subject = AgentWaitingRequest.subject(mac: mac, agent: agent, project: project, programKey: program.key, secrets: secrets)
    }
}

/// How a record was answered.
public struct AgentRequestAnswer: Codable, Equatable, Sendable {
    /// When, in seconds since 1970, by the answering Mac's clock. Nil in a conflict.
    public var at: Double?
    /// The answering Mac's identifier and name.
    public var mac: String?
    public var macName: String?
    /// An approval's length, its end by the answering Mac's clock, and the permission's id (for 7 and 30 days, the
    /// grant's).
    public var length: AgentRequestLength?
    public var ends: Double?
    public var id: String?
    /// Two Macs answered differently, or the approval met an expiry: a rejection nobody made.
    public var conflict: Bool?

    public init(
        at: Double? = nil, mac: String? = nil, macName: String? = nil, length: AgentRequestLength? = nil, ends: Double? = nil, id: String? = nil,
        conflict: Bool? = nil
    ) {
        self.at = at
        self.mac = mac
        self.macName = macName
        self.length = length
        self.ends = ends
        self.id = id
        self.conflict = conflict
    }

    public static let conflicting = AgentRequestAnswer(conflict: true)
    public var isConflict: Bool { conflict == true }
}

/// One waiting request, as kept under `PasswordPie.AgentRequests` in the database that holds its items.
public struct AgentWaitingRequest: Codable, Equatable, Identifiable, Sendable {
    /// 16 random bytes in hex, made by the recording Mac.
    public var id: String
    public var ask: AgentRequestAsk
    /// When it was first recorded and last asked, in seconds since 1970, by the recording Mac's clock.
    public var first: Double
    public var asked: Double
    public var state: AgentRequestState
    /// While waiting only: the text of the project's files that say what runs, by path.
    public var texts: [String: String]?
    /// While waiting only: the bound files whose text is not carried, each with why.
    public var withoutText: [String: AgentRequestWithoutText]?
    public var answer: AgentRequestAnswer?
    /// For a one-use approval: when the recording Mac used it.
    public var used: Double?

    public init(
        id: String = AgentWaitingRequest.newID(), ask: AgentRequestAsk, at: Date, texts: [String: String]? = nil,
        withoutText: [String: AgentRequestWithoutText]? = nil
    ) {
        self.id = id
        self.ask = ask
        first = at.timeIntervalSince1970.rounded()
        asked = first
        state = .waiting
        self.texts = texts?.isEmpty == true ? nil : texts
        self.withoutText = withoutText?.isEmpty == true ? nil : withoutText
    }

    /// 32 lower-case hex digits.
    public static func newID() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    /// The first 8 digits: what the caller and the owner see.
    public var shortID: String { String(id.prefix(8)).lowercased() }

    public var askedDate: Date { Date(timeIntervalSince1970: asked) }
    public var firstDate: Date { Date(timeIntervalSince1970: first) }

    /// Rejected with Reject or Deny, not by the merge rule.
    public var isOwnersRejection: Bool { state == .rejected && answer.map { !$0.isConflict } == true }

    /// SHA-256 over the Mac, the agent, the project, the program key and the sorted secrets, each written with its
    /// length, so no part can be read as another.
    public static func subject(mac: String, agent: String, project: String, programKey: String, secrets: [AgentGrantSecret]) -> String {
        func part(_ text: String) -> String { "\(text.utf8.count):\(text)" }
        let sorted = secrets.map { secret in
            part(secret.item.uuidString) + part("\(secret.field.count)") + secret.field.map(part).joined() + part(secret.delivery.rawValue)
                + part(secret.name ?? "")
        }.sorted()
        let text = [mac, agent, project, programKey].map(part).joined() + part("\(sorted.count)") + sorted.map(part).joined()
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Why a bound file's text is not in the record.
public enum AgentRequestWithoutText: String, Codable, Sendable {
    case tooLarge = "too large"
    case notText = "not text"
    case unreadable
    /// A settings file, or a file outside the project folder: bound by its content and never shown.
    case notCarried = "not carried"
}

/// Every waiting request of one database.
public struct AgentWaitingRequests: Equatable, Sendable {
    public static let customDataKey = "PasswordPie.AgentRequests"

    public var all: [AgentWaitingRequest] = []

    public init(_ records: [AgentWaitingRequest] = []) {
        all = records
    }

    /// True when the value under the key is one this version cannot read as a whole (not a JSON object, a `version` other
    /// than 1, or no list of records): `write(into:)` leaves it as it is.
    public private(set) var unreadable = false

    /// A record of the value this version cannot read, as JSON text; `write(into:)` keeps it after the readable ones.
    private var unreadableRecords: [String] = []

    /// What `customData` holds; nothing when it holds nothing this version can read. A record this version cannot read
    /// is not in `all`, and is kept as it is when written back.
    public init(customData: [String: String]) {
        guard let text = customData[Self.customDataKey] else { return }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              (object["version"] as? Int ?? 1) == 1, let list = object["requests"] as? [[String: Any]] else {
            unreadable = true
            return
        }
        for record in list {
            let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
            if let data, let decoded = try? JSONDecoder().decode(AgentWaitingRequest.self, from: data) {
                all.append(decoded)
            } else if let data {
                unreadableRecords.append(String(decoding: data, as: UTF8.self))
            }
        }
    }

    public var isEmpty: Bool { all.isEmpty }

    /// Writes these into `customData`, with the records this version could not read after them, or removes the key when
    /// there is nothing to keep. A value this version cannot read as a whole is left alone, as is `customData` when a
    /// record cannot be encoded.
    public func write(into customData: inout [String: String]) {
        guard !unreadable else { return }
        guard !all.isEmpty || !unreadableRecords.isEmpty else {
            customData[Self.customDataKey] = nil
            return
        }
        let sorted = all.sorted { $0.id < $1.id }
        guard let texts = try? sorted.map({ String(decoding: try Self.encoder.encode($0), as: UTF8.self) }) else { return }
        customData[Self.customDataKey] = "{\"requests\":[" + (texts + unreadableRecords).joined(separator: ",") + "],\"version\":1}"
    }

    public subscript(id: String) -> AgentWaitingRequest? {
        all.first { $0.id.lowercased() == id.lowercased() }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}

/// Names and words that come from outside PasswordPie: cut to a length, without control or direction-changing
/// characters.
public enum AgentRequestText {
    public static func clean(_ text: String, limit: Int) -> String {
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        let kept = text.unicodeScalars.filter { !hidden.contains($0.properties.generalCategory) }
        let cleaned = String(String.UnicodeScalarView(kept))
        return cleaned.count > limit ? String(cleaned.prefix(limit - 1)) + "…" : cleaned
    }
}

/// The limits recording is held to, because any process on the worker can ask, and the clock rules that keep expiry
/// from depending on two Macs' clocks agreeing (docs/WAITING_REQUESTS.md, "Time", "Size" and "Limits").
public enum AgentRequestLimits {
    /// Waiting at once, per recording Mac, over every database open to agents.
    public static let waitingPerMac = 5
    /// New records in 24 hours, per recording Mac.
    public static let newPerDay = 10
    public static let day: TimeInterval = 86_400
    /// A request the owner rejected is not recorded again for this long, from when this Mac learned of the rejection.
    public static let rejectedFor: TimeInterval = 7 * 86_400
    /// A Mac lists and may approve a record this long after it was last asked, by its own clock.
    public static let listedFor: TimeInterval = 48 * 3600
    /// The recording Mac writes `expired` this long after `asked`, one hour after the others stop listing it; and uses
    /// an approval only when it first sees it within this long of `asked`.
    public static let expiresAfter: TimeInterval = 49 * 3600
    /// A repeat brings `asked` up to date only when it is older than this.
    public static let refreshAfter: TimeInterval = 12 * 3600
    /// An unused one-use approval ends after this.
    public static let oneUseLasts: TimeInterval = 7 * 86_400
    /// Script text of one request.
    public static let scriptTextBytes = 16_384
    /// One record without its texts, as JSON.
    public static let recordBytes = 16_384
    /// Records in one database.
    public static let recordsPerDatabase = 100
    /// An answered record is kept this long after its last change; a record still waiting this long after it was last
    /// asked is dropped by any Mac.
    public static let keptFor: TimeInterval = 30 * 86_400

    /// Listed, and may be approved, on a Mac whose clock says `now`.
    public static func isListed(_ record: AgentWaitingRequest, now: Date) -> Bool {
        record.state == .waiting && now.timeIntervalSince1970 < record.asked + listedFor
    }

    /// The recording Mac writes `expired` over a record still waiting in its own copy, by its own clock.
    public static func isDueToExpire(_ record: AgentWaitingRequest, mac: String, now: Date) -> Bool {
        record.state == .waiting && record.ask.mac == mac && now.timeIntervalSince1970 >= record.asked + expiresAfter
    }

    /// An approval first seen on the recording Mac at `seen` may be used: within 49 hours of `asked`.
    public static func arrivedInTime(_ record: AgentWaitingRequest, seen: Date) -> Bool {
        seen.timeIntervalSince1970 < record.asked + expiresAfter
    }

    /// This Mac's records still waiting, over every database open to agents.
    public static func waiting(of mac: String, in records: [AgentWaitingRequest], now: Date) -> Int {
        records.filter { $0.ask.mac == mac && $0.state == .waiting && now.timeIntervalSince1970 < $0.asked + expiresAfter }.count
    }

    /// What recording a request comes to.
    public enum Decision: Equatable, Sendable {
        /// A new record.
        case record
        /// The waiting record of the same request: nothing is written.
        case same(String)
        /// The waiting record of the same request, whose `asked` is brought up to date: one write.
        case refresh(String)
        case refused(Refusal)
    }

    public enum Refusal: Equatable, Sendable {
        case waitingLimit
        case dayLimit
        /// The owner rejected this request less than 7 days ago.
        case rejected
        case tooLarge
        case databaseFull
    }

    /// Whether `ask` is recorded, given every record of this Mac's open databases, when new records were made here in
    /// the last day (from the file and from local state), and when this Mac learned of each rejected subject.
    public static func decide(
        _ ask: AgentRequestAsk, records: [AgentWaitingRequest], recent: [Date], rejected: [String: Date], now: Date
    ) -> Decision {
        let time = now.timeIntervalSince1970
        if let same = records.first(where: {
            $0.ask.subject == ask.subject && $0.ask.mac == ask.mac && $0.state == .waiting && time < $0.asked + expiresAfter
        }) {
            return time - same.asked > refreshAfter ? .refresh(same.id) : .same(same.id)
        }
        if let learned = rejected[ask.subject], now.timeIntervalSince(learned) < rejectedFor { return .refused(.rejected) }
        if waiting(of: ask.mac, in: records, now: now) >= waitingPerMac { return .refused(.waitingLimit) }
        if recent.filter({ now.timeIntervalSince($0) < day && $0 <= now }).count >= newPerDay { return .refused(.dayLimit) }
        if size(of: ask) > recordBytes { return .refused(.tooLarge) }
        return .record
    }

    /// The bytes of a record of `ask` without its texts, as JSON.
    public static func size(of ask: AgentRequestAsk) -> Int {
        let record = AgentWaitingRequest(id: String(repeating: "0", count: 32), ask: ask, at: Date(timeIntervalSince1970: 0))
        return (try? JSONEncoder().encode(record).count) ?? Int.max
    }

    /// The texts of one request, at most `scriptTextBytes` together: each file in order, carried while it fits; a file
    /// that would pass the limit, is not UTF-8 text, or could not be read is said in `withoutText`.
    public static func carried(_ files: [(path: String, bytes: Data?)]) -> (texts: [String: String], withoutText: [String: AgentRequestWithoutText]) {
        var texts: [String: String] = [:], without: [String: AgentRequestWithoutText] = [:]
        var total = 0
        for file in files {
            guard let bytes = file.bytes else {
                without[file.path] = .unreadable
                continue
            }
            guard let text = String(data: bytes, encoding: .utf8), !bytes.contains(0) else {
                without[file.path] = .notText
                continue
            }
            guard total + bytes.count <= scriptTextBytes else {
                without[file.path] = .tooLarge
                continue
            }
            total += bytes.count
            texts[file.path] = text
        }
        return (texts, without)
    }

    /// Whether a record may be dropped from the file now: an answered one 30 days after its last change, unless a grant
    /// still in the file names it or its one-use approval could still be used (a rejection keeps the same request from
    /// being recorded for 7 days, well inside the 30); a waiting one 30 days after it was last asked.
    public static func mayDrop(_ record: AgentWaitingRequest, grants: Set<String>, now: Date) -> Bool {
        let time = now.timeIntervalSince1970
        switch record.state {
        case .waiting:
            return time >= record.asked + keptFor
        case .approved, .expired, .rejected, .used:
            let changed = max(record.asked, record.answer?.at ?? 0, record.used ?? 0)
            guard time >= changed + keptFor else { return false }
            if let id = record.answer?.id, grants.contains(id.uppercased()) { return false }
            if record.state == .approved, record.answer?.length == .once, let ends = record.answer?.ends, time < ends { return false }
            return true
        }
    }

    /// Room for one more record: what may be dropped, oldest first, while the database holds `recordsPerDatabase` or
    /// more. Nil when there is no room and nothing may be dropped.
    public static func makingRoom(in records: [AgentWaitingRequest], grants: Set<String>, now: Date) -> [AgentWaitingRequest]? {
        var kept = records.filter { !mayDrop($0, grants: grants, now: now) }
        guard kept.count >= recordsPerDatabase else { return kept }
        // Past the limit with nothing more that may be dropped by age: the oldest answered one that no permission rests on.
        let early = kept.filter { record in
            guard record.state != .waiting else { return false }
            if let id = record.answer?.id, grants.contains(id.uppercased()) { return false }
            if record.state == .approved { return false }
            if record.isOwnersRejection, let at = record.answer?.at, now.timeIntervalSince1970 < at + rejectedFor { return false }
            return true
        }.sorted { $0.asked < $1.asked }
        var drop = kept.count - recordsPerDatabase + 1
        for record in early where drop > 0 {
            kept.removeAll { $0.id == record.id }
            drop -= 1
        }
        return drop > 0 ? nil : kept
    }
}
