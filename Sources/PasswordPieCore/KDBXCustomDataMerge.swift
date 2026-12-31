import Foundation

// The database's custom data that PasswordPie writes, merged record by record when two copies of a database are merged
// (`KDBXMerge.swift`). Each of these changes on every Mac that uses the file, so "the later copy wins" would lose one
// Mac's records, and joining the two lists would bring back whatever one Mac took away. So a record that was taken
// away stays listed as taken away, with a time.
//
// These are in every build: the App Store app has no agent access, but it merges a file that the downloaded app uses on
// another Mac, and must not undo what was unshared or revoked there.
//
// A value this version cannot read is left as it is in the copy merged into, and ignored in the other.

// MARK: What agents may ask for

/// The stored form of `AgentSharing` (docs/AGENTS.md, "Sharing"): key `PasswordPie.AgentSharing`.
struct AgentSharingRecord: Codable, Equatable, Sendable {
    static let customDataKey = "PasswordPie.AgentSharing"

    var version = 1
    /// Shared items, by KeePass UUID.
    var items: [String] = []
    /// Shared folders, by group path below the root group.
    var folders: [[String]] = []
    /// When each shared item was shared, in seconds since 1970. Missing for one shared before times were kept.
    var itemTimes: [String: Double]?
    /// Items that were unshared, and when. Kept so that an older copy of the file cannot share them again.
    var unsharedItems: [String: Double]?
    var folderTimes: [FolderTime]?
    var unsharedFolders: [FolderTime]?

    struct FolderTime: Codable, Equatable, Sendable {
        var path: [String]
        var at: Double
    }

    enum Key: Hashable, Sendable {
        case item(UUID)
        case folder([String])
    }

    struct State: Equatable, Sendable {
        var shared: Bool
        /// 0 for an item shared before times were kept: earlier than anything that has a time.
        var at: Double
    }

    init(states: [Key: State]) {
        var itemTimes: [String: Double] = [:], unsharedItems: [String: Double] = [:]
        var folderTimes: [FolderTime] = [], unsharedFolders: [FolderTime] = []
        for (key, state) in states {
            switch key {
            case .item(let id):
                if state.shared {
                    items.append(id.uuidString)
                    if state.at > 0 { itemTimes[id.uuidString] = state.at }
                } else {
                    unsharedItems[id.uuidString] = state.at
                }
            case .folder(let path):
                if state.shared {
                    folders.append(path)
                    if state.at > 0 { folderTimes.append(FolderTime(path: path, at: state.at)) }
                } else {
                    unsharedFolders.append(FolderTime(path: path, at: state.at))
                }
            }
        }
        items.sort()
        folders.sort { $0.lexicographicallyPrecedes($1) }
        folderTimes.sort { $0.path.lexicographicallyPrecedes($1.path) }
        unsharedFolders.sort { $0.path.lexicographicallyPrecedes($1.path) }
        self.itemTimes = itemTimes.isEmpty ? nil : itemTimes
        self.unsharedItems = unsharedItems.isEmpty ? nil : unsharedItems
        self.folderTimes = folderTimes.isEmpty ? nil : folderTimes
        self.unsharedFolders = unsharedFolders.isEmpty ? nil : unsharedFolders
    }

    init?(text: String?) {
        guard let text, let stored = try? JSONDecoder().decode(AgentSharingRecord.self, from: Data(text.utf8)) else { return nil }
        self = stored
    }

    /// Every item and folder this names, shared or unshared. Named both ways, the later one counts, and unshared when
    /// the times are the same.
    var states: [Key: State] {
        var states: [Key: State] = [:]
        func note(_ key: Key, _ state: State) {
            states[key] = states[key].map { Self.later($0, state) } ?? state
        }
        for text in items {
            guard let id = UUID(uuidString: text) else { continue }
            note(.item(id), State(shared: true, at: itemTimes?[text] ?? itemTimes?[id.uuidString] ?? 0))
        }
        for (text, at) in unsharedItems ?? [:] {
            guard let id = UUID(uuidString: text) else { continue }
            note(.item(id), State(shared: false, at: at))
        }
        for path in folders where !path.isEmpty {
            note(.folder(path), State(shared: true, at: folderTimes?.first { $0.path == path }?.at ?? 0))
        }
        for folder in unsharedFolders ?? [] where !folder.path.isEmpty {
            note(.folder(folder.path), State(shared: false, at: folder.at))
        }
        return states
    }

    var text: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The later of two things said about one item or folder. At the same time, unshared: the safe one.
    static func later(_ lhs: State, _ rhs: State) -> State {
        if lhs.at != rhs.at { return lhs.at > rhs.at ? lhs : rhs }
        return lhs.shared ? rhs : lhs
    }

    /// A login's consent is not consent to sign with a wallet of the same UUID. Keep the
    /// tombstone on replay, and use the record's clock, not the clock of the merging Mac.
    static func unsharing(_ ids: Set<UUID>, in text: String?) -> String? {
        guard !ids.isEmpty else { return text }
        var states = AgentSharingRecord(text: text)?.states ?? [:]
        for id in ids where states[.item(id)]?.shared != false {
            let at = states[.item(id)]?.at ?? 0
            states[.item(id)] = State(shared: false, at: max(at + 1, at.nextUp))
        }
        return AgentSharingRecord(states: states).text
    }

    /// For each item and folder the later of what the two copies say. One only a copy names stays as that copy has it.
    static func merged(_ ours: String?, _ theirs: String?) -> String? {
        guard let other = AgentSharingRecord(text: theirs) else { return ours }
        guard let mine = AgentSharingRecord(text: ours) else {
            // Nothing here: theirs. Something here this version cannot read: left alone.
            return ours ?? theirs
        }
        let (own, their) = (mine.states, other.states)
        let merged = own.merging(their) { later($0, $1) }
        if merged == own { return ours }
        if merged == their { return theirs }
        return AgentSharingRecord(states: merged).text
    }
}

// MARK: Agents may use this database

/// The database's own switch "Agents may use this database" (docs/ONE_COPY.md, "The switch"): key
/// `PasswordPie.AgentAccess`, JSON `{"version":1,"enabled":true,"at":<seconds since 1970>}`, `at` being when the owner
/// last turned it. No record means off; a record this version cannot read means off, and is left as it is.
struct AgentAccessRecord: Codable, Equatable, Sendable {
    static let customDataKey = "PasswordPie.AgentAccess"

    var version = 1
    var enabled: Bool
    var at: Double

    init(enabled: Bool, at: Double) {
        self.enabled = enabled
        self.at = at
    }

    /// Nil for no text, and for one this version cannot read (not JSON, a field missing, another version).
    init?(text: String?) {
        guard let text, let stored = try? JSONDecoder().decode(AgentAccessRecord.self, from: Data(text.utf8)),
              stored.version == 1, stored.at.isFinite else { return nil }
        self = stored
    }

    var text: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The later decision of the two copies; at the same second, off. Theirs unreadable: ours. Nothing here: theirs.
    /// Something here this version cannot read: left alone. The text of the copy that wins is kept as it is, so a merge
    /// that changes nothing writes nothing.
    static func merged(_ ours: String?, _ theirs: String?) -> String? {
        guard let other = AgentAccessRecord(text: theirs) else { return ours }
        guard let mine = AgentAccessRecord(text: ours) else { return ours ?? theirs }
        if mine == other { return ours }
        if mine.at != other.at { return mine.at > other.at ? ours : theirs }
        return mine.enabled ? theirs : ours
    }
}

// MARK: Standing permissions

/// The stored form of the standing permissions (`AgentGrants` in the agent library): key `PasswordPie.AgentGrants`, JSON
/// with `grants` and `revoked`, each record with an `id`. Read here as plain JSON, because the agent library is not part
/// of the App Store app and a grant's other fields are not this file's business: a record is kept whole.
enum AgentGrantsRecord {
    static let customDataKey = "PasswordPie.AgentGrants"

    private struct Parsed {
        var version: Int
        var grants: [String: [String: Any]]
        var revoked: [String: [String: Any]]
    }

    private static func parse(_ text: String?) -> Parsed? {
        guard let text, let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let grants = object["grants"] as? [[String: Any]] else { return nil }
        func byID(_ records: [[String: Any]]) -> [String: [String: Any]] {
            var result: [String: [String: Any]] = [:]
            for record in records {
                guard let id = (record["id"] as? String)?.uppercased(), result[id] == nil else { continue }
                result[id] = record
            }
            return result
        }
        return Parsed(
            version: object["version"] as? Int ?? 1,
            grants: byID(grants),
            revoked: byID(object["revoked"] as? [[String: Any]] ?? [])
        )
    }

    private static func canonical(_ record: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func canonical(_ records: [String: [String: Any]]) -> [String: String] {
        records.mapValues(canonical)
    }

    /// Every grant either copy has, except those either copy lists as revoked. A revoked grant stays listed as revoked,
    /// so the copy that still has it cannot bring it back. Should the two copies hold one grant differently, the one
    /// that ends sooner is kept.
    static func merged(_ ours: String?, _ theirs: String?) -> String? {
        guard let other = parse(theirs) else { return ours }
        guard let mine = parse(ours) else { return ours ?? theirs }
        // One revoked record held differently: the one that lasts longer, so both copies keep the same.
        let revoked = mine.revoked.merging(other.revoked) { own, their in
            let (a, b) = (canonical(own), canonical(their))
            let (ownEnds, theirEnds) = ((own["ends"] as? NSNumber)?.doubleValue ?? 0, (their["ends"] as? NSNumber)?.doubleValue ?? 0)
            return theirEnds > ownEnds || (theirEnds == ownEnds && b < a) ? their : own
        }
        var grants = mine.grants
        for (id, record) in other.grants {
            guard let own = grants[id] else {
                grants[id] = record
                continue
            }
            let (a, b) = (canonical(own), canonical(record))
            guard a != b else { continue }
            let (ownEnds, theirEnds) = ((own["ends"] as? NSNumber)?.doubleValue ?? 0, (record["ends"] as? NSNumber)?.doubleValue ?? 0)
            if theirEnds < ownEnds || (theirEnds == ownEnds && b < a) { grants[id] = record }
        }
        for id in revoked.keys { grants[id] = nil }
        let (grantTexts, revokedTexts) = (canonical(grants), canonical(revoked))
        if grantTexts == canonical(mine.grants), revokedTexts == canonical(mine.revoked) { return ours }
        if grantTexts == canonical(other.grants), revokedTexts == canonical(other.revoked) { return theirs }
        guard !grants.isEmpty || !revoked.isEmpty else { return nil }
        var object: [String: Any] = [
            "version": max(mine.version, other.version),
            "grants": grants.keys.sorted().compactMap { grants[$0] }
        ]
        if !revoked.isEmpty { object["revoked"] = revoked.keys.sorted().compactMap { revoked[$0] } }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return ours }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: Saves agents proposed

/// The stored form of the saves agents proposed (`AgentProposals` in the agent library, docs/AGENTS.md, "Saving a
/// secret"): key `PasswordPie.AgentProposals`, JSON with `proposals`, each record with an `id` and a `state` (`pending`,
/// `saved`, `rejected`). Read here as plain JSON, as the standing permissions are: a record is kept whole.
enum AgentProposalsRecord {
    static let customDataKey = "PasswordPie.AgentProposals"

    private static func parse(_ text: String?) -> (version: Int, records: [String: [String: Any]])? {
        guard let text, let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let proposals = object["proposals"] as? [[String: Any]] else { return nil }
        var records: [String: [String: Any]] = [:]
        for record in proposals {
            guard let id = (record["id"] as? String)?.uppercased(), records[id] == nil else { continue }
            records[id] = record
        }
        return (object["version"] as? Int ?? 1, records)
    }

    private static func canonical(_ record: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Answered before pending, so a copy that still holds a proposal pending cannot bring back its value; saved before
    /// rejected, since the item holds it then.
    private static func rank(_ record: [String: Any]) -> Int {
        switch record["state"] as? String {
        case "saved": return 2
        case "rejected": return 1
        default: return 0
        }
    }

    /// Every proposal either copy has. One both hold differently: the answered one, then the same whichever copy is
    /// merged into which.
    static func merged(_ ours: String?, _ theirs: String?) -> String? {
        guard let other = parse(theirs) else { return ours }
        guard let mine = parse(ours) else { return ours ?? theirs }
        var records = mine.records
        for (id, record) in other.records {
            guard let own = records[id] else {
                records[id] = record
                continue
            }
            let (a, b) = (rank(own), rank(record))
            if b > a || (b == a && canonical(record) < canonical(own)) { records[id] = record }
        }
        let texts = records.mapValues(canonical)
        if texts == mine.records.mapValues(canonical) { return ours }
        if texts == other.records.mapValues(canonical) { return theirs }
        let object: [String: Any] = [
            "version": max(mine.version, other.version),
            "proposals": records.keys.sorted().compactMap { records[$0] },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return ours }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: Items moved to another database

/// The stored form of the items moved out of this database (docs/ONE_COPY.md, "A moved item does not come back"): key
/// `PasswordPie.MovedAway`, `{"version":1,"items":[{"item":"<UUID>","at":<seconds since 1970>,"away":true}]}`. An item
/// moved back in is listed with `away: false` and the time it came back, so an older copy cannot mark it away again.
struct MovedAwayRecord: Equatable, Sendable {
    static let customDataKey = "PasswordPie.MovedAway"

    struct State: Equatable, Sendable {
        var away: Bool
        /// Whole seconds since 1970.
        var at: Int64
    }

    var version = 1
    var states: [UUID: State] = [:]

    private struct Stored: Codable {
        var version: Int
        var items: [Item]
    }

    private struct Item: Codable {
        var item: String
        var at: Int64
        var away: Bool

        init(item: String, at: Int64, away: Bool) {
            self.item = item
            self.at = at
            self.away = away
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            item = try container.decode(String.self, forKey: .item)
            away = try container.decode(Bool.self, forKey: .away)
            // A time with a fraction counts from its whole second.
            if let whole = try? container.decode(Int64.self, forKey: .at) {
                at = whole
            } else {
                let seconds = try container.decode(Double.self, forKey: .at)
                guard seconds.isFinite, abs(seconds) < 1e15 else {
                    throw DecodingError.dataCorruptedError(forKey: .at, in: container, debugDescription: "Not a time.")
                }
                at = Int64(seconds.rounded(.down))
            }
        }
    }

    init(states: [UUID: State] = [:], version: Int = 1) {
        self.states = states
        self.version = version
    }

    init?(text: String?) {
        guard let text, let stored = try? JSONDecoder().decode(Stored.self, from: Data(text.utf8)),
              stored.version == 1 else { return nil }
        version = stored.version
        for item in stored.items {
            guard let id = UUID(uuidString: item.item) else { continue }
            let state = State(away: item.away, at: item.at)
            states[id] = states[id].map { Self.later($0, state) } ?? state
        }
    }

    /// Sorted keys, items in UUID order: the same states always give the same text.
    var text: String? {
        let items = states.sorted { $0.key.uuidString < $1.key.uuidString }
            .map { Item(item: $0.key.uuidString, at: $0.value.at, away: $0.value.away) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(Stored(version: version, items: items))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The later of two things said about one item. At the same second, away: a second live copy is what must not be.
    static func later(_ lhs: State, _ rhs: State) -> State {
        if lhs.at != rhs.at { return lhs.at > rhs.at ? lhs : rhs }
        return lhs.away ? lhs : rhs
    }

    /// Item by item, the later of what the two copies say. Theirs unreadable: ours. Ours missing: theirs. Ours present
    /// and unreadable: left alone.
    static func merged(_ ours: String?, _ theirs: String?) -> String? {
        guard let other = MovedAwayRecord(text: theirs) else { return ours }
        guard let mine = MovedAwayRecord(text: ours) else { return ours ?? theirs }
        let merged = mine.states.merging(other.states) { later($0, $1) }
        if merged == mine.states { return ours }
        if merged == other.states { return theirs }
        return MovedAwayRecord(states: merged, version: max(mine.version, other.version)).text
    }
}

/// What a database says about items moved out of it, for the app to read and write (docs/ONE_COPY.md, section 8).
public struct MovedAway: Equatable, Sendable {
    public static let customDataKey = MovedAwayRecord.customDataKey

    private var record: MovedAwayRecord
    /// False when the database holds a record this version cannot read. `write(into:)` leaves such a record alone.
    public let isReadable: Bool

    public init(customData: [String: String]) {
        let text = customData[MovedAwayRecord.customDataKey]
        if let parsed = MovedAwayRecord(text: text) {
            record = parsed
            isReadable = true
        } else {
            record = MovedAwayRecord()
            isReadable = text == nil
        }
    }

    /// The items the record names, moved away or moved back.
    public var items: Set<UUID> {
        Set(record.states.keys)
    }

    /// True when the item was moved out of this database and not moved back since.
    public func isAway(_ id: UUID) -> Bool {
        record.states[id]?.away == true
    }

    /// When the item was moved out, while it is away.
    public func movedAt(_ id: UUID) -> Date? {
        guard let state = record.states[id], state.away else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(state.at))
    }

    /// Records a move out (`away`) or back in, at `at` in whole seconds, or one second after the time already recorded
    /// for the item when `at` is not later: what is written now must win over what was there.
    public mutating func set(_ id: UUID, away: Bool, at: Date) {
        var seconds = Int64(at.timeIntervalSince1970.rounded(.down))
        if let stored = record.states[id], seconds <= stored.at { seconds = stored.at + 1 }
        record.states[id] = MovedAwayRecord.State(away: away, at: seconds)
    }

    /// Writes the record into the database's custom data. A record this version could not read is left as it is.
    public func write(into customData: inout [String: String]) {
        guard isReadable else { return }
        customData[MovedAwayRecord.customDataKey] = record.states.isEmpty ? nil : record.text
    }

    /// The text `write(into:)` would store, nil when there is nothing to store or the stored record is unreadable.
    var text: String? {
        guard isReadable, !record.states.isEmpty else { return nil }
        return record.text
    }

    var states: [UUID: MovedAwayRecord.State] {
        record.states
    }
}

// MARK: Items changed on both Macs

/// The items a merge found changed in both copies, kept in the database (key `PasswordPie.ChangedOnBoth`) so that every
/// Mac can say so once, not only the Mac that did the merge: the Mac whose change went into the history is the one that
/// needs to hear it. Item UUIDs and times, never a title or a value.
public enum MergeConflictLog {
    public static let customDataKey = "PasswordPie.ChangedOnBoth"
    /// The newest this many are kept.
    static let limit = 200

    public struct Record: Codable, Hashable, Sendable, Identifiable {
        public var item: UUID
        /// When the version that became current was last changed, in seconds since 1970.
        public var kept: Int64
        /// When the version that went into the item's history was.
        public var older: Int64

        public init(item: UUID, kept: Int64, older: Int64) {
            self.item = item
            self.kept = kept
            self.older = older
        }

        public var id: String { "\(item.uuidString) \(kept) \(older)" }
        public var keptDate: Date { Date(timeIntervalSince1970: TimeInterval(kept)) }
        public var olderDate: Date { Date(timeIntervalSince1970: TimeInterval(older)) }
    }

    private struct Stored: Codable {
        var version: Int
        var items: [Record]
    }

    private static func parse(_ text: String?) -> Set<Record>? {
        guard let text, let stored = try? JSONDecoder().decode(Stored.self, from: Data(text.utf8)) else { return nil }
        return Set(stored.items)
    }

    /// What the database lists, oldest first.
    public static func records(in customData: [String: String]) -> [Record] {
        ordered(parse(customData[customDataKey]) ?? [])
    }

    private static func ordered(_ records: Set<Record>) -> [Record] {
        records.sorted {
            if $0.kept != $1.kept { return $0.kept < $1.kept }
            if $0.item != $1.item { return $0.item.uuidString < $1.item.uuidString }
            return $0.older < $1.older
        }
    }

    /// Both copies' records and the ones this merge found, the newest `limit` of them.
    static func merged(_ ours: String?, _ theirs: String?, adding found: [Record]) -> String? {
        let mine = parse(ours)
        // Something here this version cannot read is left alone.
        if ours != nil, mine == nil { return ours }
        let other = parse(theirs) ?? []
        let merged = Set(ordered((mine ?? []).union(other).union(found)).suffix(limit))
        if let mine, merged == mine { return ours }
        if theirs != nil, merged == other { return theirs }
        guard !merged.isEmpty else { return ours }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Stored(version: 1, items: ordered(merged))) else { return ours }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: Requests waiting for the owner's other Macs

/// The stored form of the requests a Mac nobody answered at passed to the owner's other Macs (docs/WAITING_REQUESTS.md,
/// "The record" and "Merging"): key `PasswordPie.AgentRequests`, JSON `{"version":1,"requests":[…]}`, each record with
/// an `id`, an `ask` written once, `first` and `asked` times, a `state` and, once answered, an `answer`. Read here as plain
/// JSON, as the standing permissions are, so every build merges it the same way: a record is never taken back to an
/// earlier state, and two Macs that answered it differently make it rejected.
enum AgentRequestsRecord {
    static let customDataKey = "PasswordPie.AgentRequests"

    /// `waiting` < `approved`, `expired` < `rejected` < `used`. `approved` and `expired` sit side by side: when they meet
    /// the result is a rejection, a conflict.
    enum State: String {
        case waiting, approved, expired, rejected, used

        var rank: Int {
            switch self {
            case .waiting: return 0
            case .approved, .expired: return 1
            case .rejected: return 2
            case .used: return 3
            }
        }
    }

    /// What a conflict's `answer` is: the same bytes on every Mac that works it out.
    static let conflictAnswer: [String: Any] = ["conflict": true]

    private struct Parsed {
        /// Readable records, by id in lower case.
        var records: [String: [String: Any]]
        /// Records of the copy merged into that this version cannot read, kept as they are.
        var unreadable: [[String: Any]]
    }

    private static func parse(_ text: String?, keepingUnreadable: Bool) -> Parsed? {
        guard let text, let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              (object["version"] as? Int ?? 1) == 1, let requests = object["requests"] as? [[String: Any]] else { return nil }
        var parsed = Parsed(records: [:], unreadable: [])
        for record in requests {
            guard let id = (record["id"] as? String)?.lowercased(), !id.isEmpty, isReadable(record) else {
                if keepingUnreadable { parsed.unreadable.append(record) }
                continue
            }
            guard parsed.records[id] == nil else { continue }
            parsed.records[id] = record
        }
        return parsed
    }

    private static func isReadable(_ record: [String: Any]) -> Bool {
        guard let state = record["state"] as? String, State(rawValue: state) != nil, record["ask"] is [String: Any] else { return false }
        return true
    }

    static func state(of record: [String: Any]) -> State {
        (record["state"] as? String).flatMap(State.init(rawValue:)) ?? .waiting
    }

    /// The owner's rejection carries when and where; a conflict carries `{"conflict":true}`, and a rejection with no
    /// answer counts as one.
    static func isOwnersRejection(_ record: [String: Any]) -> Bool {
        guard state(of: record) == .rejected, let answer = record["answer"] as? [String: Any] else { return false }
        return answer["conflict"] as? Bool != true
    }

    static func canonical(_ value: Any?) -> String {
        guard let value else { return "" }
        if let text = value as? String { return text }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "\(value)"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Of two states with their answers, the one further along; at the same place, the rules of "Merging".
    private static func join(_ a: [String: Any], _ b: [String: Any]) -> (state: State, answer: Any?) {
        let (sa, sb) = (state(of: a), state(of: b))
        let (aa, ab) = (a["answer"], b["answer"])
        if sa.rank != sb.rank { return sa.rank > sb.rank ? (sa, aa) : (sb, ab) }
        switch sa.rank {
        case 0:
            return (.waiting, nil)
        case 1:
            if sa == .expired, sb == .expired { return (.expired, nil) }
            // Two approvals that are the same approval stand; anything else here is a conflict.
            if sa == .approved, sb == .approved, aa != nil, canonical(aa) == canonical(ab) { return (.approved, aa) }
            return (.rejected, conflictAnswer)
        case 2:
            switch (isOwnersRejection(a), isOwnersRejection(b)) {
            case (true, true): return (.rejected, canonical(aa) <= canonical(ab) ? aa : ab)
            case (true, false): return (.rejected, aa)
            case (false, true): return (.rejected, ab)
            case (false, false): return (.rejected, conflictAnswer)
            }
        default:
            // Used both ways: the same use; of two answers, the one that sorts first.
            if aa == nil { return (.used, ab) }
            if ab == nil { return (.used, aa) }
            return (.used, canonical(aa) <= canonical(ab) ? aa : ab)
        }
    }

    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue.isFinite ? number : nil
    }

    private static func pick(_ a: Any?, _ b: Any?, earlier: Bool) -> NSNumber? {
        switch (number(a), number(b)) {
        case (nil, nil): return nil
        case (let x?, nil): return x
        case (nil, let y?): return y
        case (let x?, let y?):
            if x.doubleValue == y.doubleValue { return canonical(x) <= canonical(y) ? x : y }
            return (x.doubleValue < y.doubleValue) == earlier ? x : y
        }
    }

    /// Per path, the text that sorts first.
    private static func texts(_ a: Any?, _ b: Any?) -> [String: Any]? {
        let (x, y) = (a as? [String: Any] ?? [:], b as? [String: Any] ?? [:])
        let merged = x.merging(y) { canonical($0) <= canonical($1) ? $0 : $1 }
        return merged.isEmpty ? nil : merged
    }

    /// One record both copies hold. Each part is the greatest or the least of two values under a fixed order, so the
    /// result is the same whichever copy is merged into which.
    static func merge(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
        let (ca, cb) = (canonical(a), canonical(b))
        if ca == cb { return a }
        var merged = ca <= cb ? a : b
        var (state, answer) = join(a, b)
        let (askA, askB) = (canonical(a["ask"]), canonical(b["ask"]))
        if askA != askB {
            // Not the same request: never waiting or approved.
            merged["ask"] = askA <= askB ? a["ask"] : b["ask"]
            if state.rank < State.rejected.rank { (state, answer) = (.rejected, conflictAnswer) }
        }
        merged["state"] = state.rawValue
        merged["answer"] = answer
        merged["first"] = pick(a["first"], b["first"], earlier: true)
        merged["asked"] = pick(a["asked"], b["asked"], earlier: false)
        merged["used"] = pick(a["used"], b["used"], earlier: true)
        if state == .waiting {
            merged["texts"] = texts(a["texts"], b["texts"])
            merged["withoutText"] = texts(a["withoutText"], b["withoutText"])
        } else {
            merged["texts"] = nil
            merged["withoutText"] = nil
        }
        return merged
    }

    /// Every record either copy has, merged by `id`. Nothing new: the text of the copy that holds it all, as it is.
    static func merged(_ ours: String?, _ theirs: String?) -> String? {
        guard let other = parse(theirs, keepingUnreadable: false) else { return ours }
        guard let mine = parse(ours, keepingUnreadable: true) else { return ours ?? theirs }
        var records = mine.records
        for (id, record) in other.records {
            records[id] = records[id].map { merge($0, record) } ?? record
        }
        let texts = records.mapValues(canonical)
        if texts == mine.records.mapValues(canonical) { return ours }
        if mine.unreadable.isEmpty, texts == other.records.mapValues(canonical) { return theirs }
        return text(records.keys.sorted().compactMap { records[$0] } + mine.unreadable)
    }

    static func text(_ requests: [[String: Any]]) -> String? {
        let object: [String: Any] = ["version": 1, "requests": requests]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The ids of the records `text` holds as rejected, the owner's or a conflict, in lower case.
    static func rejected(in text: String?) -> Set<String> {
        guard let parsed = parse(text, keepingUnreadable: false) else { return [] }
        return Set(parsed.records.filter { state(of: $0.value) == .rejected }.keys)
    }
}

extension AgentGrantsRecord {
    /// At the end of every merge: a grant made from a request (its `request`) whose record the merged file holds as
    /// rejected goes onto the revoked list until its `ends`, as a grant the owner revoked does. The revoked list is merged
    /// by every build and outlives the record, so an older copy of the file cannot bring the grant back.
    static func revokingRejected(_ grants: String?, requests: String?) -> String? {
        let rejected = AgentRequestsRecord.rejected(in: requests)
        guard !rejected.isEmpty, let grants, var object = try? JSONSerialization.jsonObject(with: Data(grants.utf8)) as? [String: Any],
              let list = object["grants"] as? [[String: Any]] else { return grants }
        var revoked = object["revoked"] as? [[String: Any]] ?? []
        let known = Set(revoked.compactMap { ($0["id"] as? String)?.uppercased() })
        var kept: [[String: Any]] = []
        var changed = false
        for grant in list {
            guard let request = (grant["request"] as? String)?.lowercased(), rejected.contains(request) else {
                kept.append(grant)
                continue
            }
            changed = true
            if let id = grant["id"] as? String, !known.contains(id.uppercased()) {
                var record: [String: Any] = ["id": id]
                record["ends"] = grant["ends"]
                revoked.append(record)
            }
        }
        guard changed else { return grants }
        object["grants"] = kept
        object["revoked"] = revoked.sorted { (($0["id"] as? String) ?? "").uppercased() < (($1["id"] as? String) ?? "").uppercased() }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return grants }
        return String(decoding: data, as: UTF8.self)
    }
}
