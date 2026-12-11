import CryptoKit
import Foundation

// Recording a request for the owner's other Macs (docs/WAITING_REQUESTS.md, "Recording"), the limits it is held to, and
// this Mac's own memory of what it did, which no copy of the database can take back ("Local state").

/// What this Mac remembers outside the synced file: `~/Library/Application Support/PasswordPie/agent-requests.json`,
/// mode 0600, never synced, replaced whole on each change.
public struct AgentRequestsLocalState: Codable, Equatable, Sendable {
    /// When this file was made, in seconds since 1970 by this Mac's clock. A one-use approval of a request asked before it
    /// counts as used: after a lost file PasswordPie cannot know which were.
    public var since: Double
    /// One-use approvals used here: record id (lower case), and the approval's end.
    public var used: [String: Double] = [:]
    /// Approvals first seen here: record id (lower case), and when.
    public var seen: [String: Double] = [:]
    /// Answers whose arrival this Mac has logged: record id (lower case), and when. Apart from `seen`, which checking a
    /// grant made from a request also fills. Optional, so a file written before it was added is still read.
    public var logged: [String: Double]?
    /// Requests the owner rejected: subject, and when this Mac learned of it.
    public var rejected: [String: Double] = [:]
    /// New records this Mac made, in the last day: record id (lower case), and when.
    public var recorded: [String: Double] = [:]

    public init(since: Date) {
        self.since = since.timeIntervalSince1970
    }

    /// Entries are dropped a day after the time they guard has passed.
    public mutating func forgetPast(now: Date) {
        let time = now.timeIntervalSince1970
        let day = AgentRequestLimits.day
        used = used.filter { time < $0.value + day }
        // An approval first seen counts at most 49 hours after `asked`, and a lasting one at most 30 days after first sight.
        seen = seen.filter { time < $0.value + AgentGrantLength.days30.seconds + day }
        logged = logged?.filter { time < $0.value + AgentGrantLength.days30.seconds + day }
        rejected = rejected.filter { time < $0.value + AgentRequestLimits.rejectedFor + day }
        recorded = recorded.filter { time < $0.value + day + day }
    }
}

/// Reads and writes `AgentRequestsLocalState`. A missing file is made at once, with this moment as `since`; one that
/// cannot be read counts as lost and is made again the same way.
@MainActor
public final class AgentRequestsLocalFile {
    public let url: URL
    public private(set) var state: AgentRequestsLocalState

    /// The file's name, in Application Support/PasswordPie or beside a moved activity log.
    public nonisolated static let fileName = "agent-requests.json"

    public nonisolated static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("PasswordPie").appendingPathComponent(fileName)
    }

    public init(url: URL = AgentRequestsLocalFile.defaultURL, now: Date = Date()) {
        self.url = url
        if let data = try? Data(contentsOf: url), let read = try? JSONDecoder().decode(AgentRequestsLocalState.self, from: data) {
            state = read
        } else {
            state = AgentRequestsLocalState(since: now)
            _ = write()
        }
    }

    /// Changes the state and writes the file. False when it could not be written: the change is then not kept, and
    /// whatever needed it must not happen.
    @discardableResult
    public func change(_ edit: (inout AgentRequestsLocalState) -> Void) -> Bool {
        var next = state
        edit(&next)
        guard next != state else { return true }
        let before = state
        state = next
        guard write() else {
            state = before
            return false
        }
        return true
    }

    private func write() -> Bool {
        let folder = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
            if rename(temporary.path, url.path) != 0 {
                try? FileManager.default.removeItem(at: temporary)
                return false
            }
            return true
        } catch {
            return false
        }
    }
}

/// What recording a request came to.
public enum AgentRecordingOutcome: Equatable, Sendable {
    /// Kept in the database: a new record, or the waiting record of the same request. The caller hears `asked-owner`.
    case recorded(AgentWaitingRequest)
    /// Not recorded; the caller hears `timeout`, with `note` when there is something to say.
    case notRecorded(note: String?)
}

/// The requests recorded for the owner's other Macs, in every database open to agents. The app hands it how to read
/// and change each open database's custom data, and its own Premium check.
@MainActor
public final class WaitingRequests {
    /// This Mac's identifier and its computer name.
    public let mac: String
    public var macName: () -> String
    public var clock: () -> Date = Date.init
    public var hasPremium: () -> Bool
    /// This Mac's setting "Ask on my other Macs when nobody answers here".
    public var isOn: () -> Bool
    /// Records changed (made, answered, expired): the Agents pane reads them again.
    public var onChange: (() -> Void)?
    public let local: AgentRequestsLocalFile
    /// One-use approvals used in this run of the app: never used again, whatever the files say.
    var usedInThisRun: Set<String> = []

    /// The custom data of the database at a path, or nil while it is not open to agents.
    let read: (String) -> [String: String]?
    /// Changes the custom data of the database at a path and writes that file, while agents may use it; the edit returns
    /// false to write nothing. `done` gets whether the file holds the change.
    private let write: (String, @escaping (inout [String: String]) -> Bool, @escaping (Bool) -> Void) -> Void
    /// The paths of the databases open to agents.
    private let databases: () -> [String]

    public init(
        mac: String = AgentMacIdentity.current, macName: @escaping () -> String = { Host.current().localizedName ?? "this Mac" },
        hasPremium: @escaping () -> Bool, isOn: @escaping () -> Bool, local: AgentRequestsLocalFile,
        read: @escaping (String) -> [String: String]?,
        write: @escaping (String, @escaping (inout [String: String]) -> Bool, @escaping (Bool) -> Void) -> Void,
        databases: @escaping () -> [String]
    ) {
        self.mac = mac
        self.macName = macName
        self.hasPremium = hasPremium
        self.isOn = isOn
        self.local = local
        self.read = read
        self.write = write
        self.databases = databases
    }

    // MARK: Reading

    /// Every record of every database open to agents, with its database.
    public var all: [(database: String, record: AgentWaitingRequest)] {
        databases().flatMap { path in
            (read(path).map { AgentWaitingRequests(customData: $0).all } ?? []).map { (path, $0) }
        }
    }

    /// This agent's records made on this Mac, in this project, for `status`.
    public func lines(for caller: AgentCaller) -> [AgentRequestLine] {
        all.map(\.record).filter { $0.ask.mac == mac && $0.ask.agent == caller.grantIdentity && $0.ask.project == caller.project }
            .sorted { $0.asked < $1.asked }
            .map { AgentRequestLine(id: $0.shortID, state: $0.state, asked: $0.askedDate) }
    }

    /// The owner's rejections of this Mac's records that local state does not know yet: noted, with now, so the 7 days
    /// count from when this Mac learned of it, and an older copy of the file that still holds the record waiting does
    /// not make room for it again. A rejection of a record asked after the one local state knows of (the same request,
    /// recorded again once its 7 days had passed) is a new one: `asked` is this Mac's own clock.
    public func learnRejections() {
        let now = clock()
        let known = local.state.rejected
        let rejected = all.map(\.record).filter { record in
            record.ask.mac == mac && record.isOwnersRejection && (known[record.ask.subject].map { $0 < record.asked } ?? true)
        }
        guard !rejected.isEmpty else { return }
        local.change { state in
            state.forgetPast(now: now)
            for record in rejected { state.rejected[record.ask.subject] = now.timeIntervalSince1970 }
        }
    }

    // MARK: Recording

    /// Records `ask` in `database`, or finds the waiting record of the same request, inside the limits. The limits are
    /// checked again in the write, which sees every record kept in the file then. Answers only after the write.
    public func record(_ ask: AgentRequestAsk, texts: [String: String], withoutText: [String: AgentRequestWithoutText], in database: String) async -> AgentRecordingOutcome {
        learnRejections()
        let now = clock()
        let others = all.filter { $0.database != database }.map(\.record)
        var outcome: AgentRecordingOutcome = .notRecorded(note: nil)
        var made: AgentWaitingRequest?
        let recentLocal = local.state.recorded
        let rejected = local.state.rejected.mapValues { Date(timeIntervalSince1970: $0) }
        let mac = mac
        let written = await change(in: database) { customData in
            var records = AgentWaitingRequests(customData: customData)
            // A value this version cannot read is left as it is: nothing is recorded in it.
            if records.unreadable {
                outcome = .notRecorded(note: nil)
                return false
            }
            let here = Set(records.all.map(\.id))
            let every = records.all + others.filter { !here.contains($0.id) }
            // New records made on this Mac in the last day, from the file and from local state: an older copy of the file
            // does not make room.
            // Counted by record id: two made in the same second are two.
            var madeHere = recentLocal
            for record in every where record.ask.mac == mac { madeHere[record.id] = madeHere[record.id] ?? record.first }
            let recent = madeHere.values.map { Date(timeIntervalSince1970: $0) }
            switch AgentRequestLimits.decide(ask, records: every, recent: recent, rejected: rejected, now: now) {
            case .same(let id):
                if let record = records[id] { outcome = .recorded(record) } else { outcome = .notRecorded(note: nil) }
                return false
            case .refresh(let id):
                guard let index = records.all.firstIndex(where: { $0.id == id }) else {
                    // The same request waits in another database: that record is the one.
                    outcome = others.first { $0.id == id }.map { .recorded($0) } ?? .notRecorded(note: nil)
                    return false
                }
                records.all[index].asked = now.timeIntervalSince1970.rounded()
                outcome = .recorded(records.all[index])
            case .record:
                let grants = Set(AgentGrants(customData: customData).all.map { $0.id.uuidString })
                guard let room = AgentRequestLimits.makingRoom(in: records.all, grants: grants, now: now) else {
                    outcome = .notRecorded(note: nil)
                    return false
                }
                let record = AgentWaitingRequest(ask: ask, at: now, texts: texts, withoutText: withoutText)
                records.all = room + [record]
                made = record
                outcome = .recorded(record)
            case .refused(.rejected):
                outcome = .notRecorded(note: Self.rejectedNote)
                return false
            case .refused:
                outcome = .notRecorded(note: nil)
                return false
            }
            records.write(into: &customData)
            return true
        }
        // A new record counts only once the file holds it. A repeat names a record that waits in the file already,
        // whether or not its new `asked` was written.
        if let made {
            guard written else { return .notRecorded(note: nil) }
            local.change { state in
                state.forgetPast(now: now)
                state.recorded[made.id] = made.first
            }
        }
        return outcome
    }

    /// Deny in this Mac's window: the waiting record of the same request is rejected, as the owner's rejection. Returns
    /// the record's short id when there was one.
    public func denied(subject: String) async -> String? {
        let now = clock()
        let mac = mac
        let name = macName()
        for (database, record) in all where record.ask.mac == mac && record.ask.subject == subject && record.state == .waiting {
            let written = await change(in: database) { customData in
                var records = AgentWaitingRequests(customData: customData)
                guard let index = records.all.firstIndex(where: { $0.id == record.id && $0.state == .waiting }) else { return false }
                records.all[index].state = .rejected
                records.all[index].answer = AgentRequestAnswer(at: now.timeIntervalSince1970.rounded(), mac: mac, macName: name)
                records.all[index].texts = nil
                records.all[index].withoutText = nil
                records.write(into: &customData)
                return true
            }
            local.change { $0.rejected[subject] = now.timeIntervalSince1970 }
            return written ? record.shortID : nil
        }
        return nil
    }

    /// Writes `expired` over this Mac's records that are still waiting 49 hours after they were last asked, by this Mac's
    /// clock: one write per database. Returns the records expired.
    @discardableResult
    public func expireDue() async -> [AgentWaitingRequest] {
        let now = clock()
        let mac = mac
        var expired: [AgentWaitingRequest] = []
        let due = Dictionary(grouping: all.filter { AgentRequestLimits.isDueToExpire($0.record, mac: mac, now: now) }, by: \.database)
        for (database, entries) in due {
            let ids = Set(entries.map(\.record.id))
            var changed: [AgentWaitingRequest] = []
            let written = await change(in: database) { customData in
                var records = AgentWaitingRequests(customData: customData)
                for index in records.all.indices where ids.contains(records.all[index].id)
                    && AgentRequestLimits.isDueToExpire(records.all[index], mac: mac, now: now) {
                    records.all[index].state = .expired
                    records.all[index].texts = nil
                    records.all[index].withoutText = nil
                    changed.append(records.all[index])
                }
                guard !changed.isEmpty else { return false }
                records.write(into: &customData)
                return true
            }
            if written { expired += changed }
        }
        return expired
    }

    static let rejectedNote = "The owner rejected this request on another Mac; it is not passed on again for 7 days."

    func change(in database: String, _ edit: @escaping (inout [String: String]) -> Bool) async -> Bool {
        let written = await withCheckedContinuation { continuation in
            write(database, edit) { continuation.resume(returning: $0) }
        }
        onChange?()
        return written
    }
}
