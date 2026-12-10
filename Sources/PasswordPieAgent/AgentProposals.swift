import Foundation

// Saves an agent proposed (`passwordpie save`), kept in the agents database until the owner saves or rejects them. See
// docs/AGENTS.md, "Saving a secret". In the database's custom data, so a proposal waits through a restart on a Mac
// nobody sits at and comes with the file to the Mac the owner is at; the value stays under the master key, and is not an
// item: nothing lists, searches, fills or hands it out.

/// One save an agent proposed.
public struct AgentProposal: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case pending
        case saved
        case rejected
    }

    /// Eight hex digits, for the agent and the owner to name it by.
    public var id: String
    public var created: Date
    /// `AgentMacIdentity` of the Mac it was made on.
    public var mac: String
    /// The agent's identity as a grant keeps it (signing team and identifier, or the executable's path), for `status`.
    public var agent: String
    public var agentName: String
    public var signature: String
    public var project: String
    /// The agent's own words, shown as its claim.
    public var reason: String?
    /// "MCP" when it came through the MCP server.
    public var via: String?
    /// The shared item it changes, when one was there. Nil: a new item at `folder` and `title`.
    public var item: UUID?
    public var folder: [String]
    public var title: String
    /// The field as a reference spells it after the item (`["API key"]`, `["attachment", "AuthKey.p8"]`).
    public var field: [String]
    /// What it was when proposed. The owner's list says what it is now.
    public var change: AgentSaveChange
    /// The value, base64, while pending only. Saving or rejecting drops it.
    public var value: String?
    public var state: State
    public var decided: Date?
    /// The item it was saved into.
    public var savedItem: UUID?
    /// True when the owner saved it in its window: it never waited, and the hourly limit does not count it. Nil otherwise,
    /// and in a record an older build wrote.
    public var savedInWindow: Bool?
    /// True when it is the output of a command the owner approved in its window: kept whatever the limits say, and the
    /// hourly limit does not count it. It still counts as waiting. Nil otherwise, and in a record an older build wrote.
    public var approvedCommand: Bool?

    public init(
        id: String, created: Date, mac: String, agent: String, agentName: String, signature: String, project: String,
        reason: String?, via: String?, item: UUID?, folder: [String], title: String, field: AgentField, change: AgentSaveChange,
        value: Data
    ) {
        self.id = id
        self.created = created
        self.mac = mac
        self.agent = agent
        self.agentName = agentName
        self.signature = signature
        self.project = project
        self.reason = reason
        self.via = via
        self.item = item
        self.folder = folder
        self.title = title
        self.field = field.referenceSuffix
        self.change = change
        self.value = value.base64EncodedString()
        state = .pending
    }

    public var fieldValue: AgentField {
        if field.count == 2, field[0] == "attachment" { return .attachment(field[1]) }
        return AgentField(name: field.first ?? "password")
    }

    public var bytes: Data? { value.flatMap { Data(base64Encoded: $0) } }

    /// Where it goes, as a reference: `pp://Agents/Stripe/API key`.
    public var ref: String {
        AgentReference.path(folder: folder, title: title, field: fieldValue == .password ? nil : fieldValue)
    }

    /// For the activity log: "Agents/Stripe › field API key".
    public var logLabel: String {
        let place = folder.isEmpty ? title : folder.joined(separator: "/") + "/" + title
        return "\(place) › \(fieldValue.label)"
    }

    /// The proposal as answered: no value from now on.
    public func answered(_ state: State, at time: Date, item: UUID? = nil) -> AgentProposal {
        var copy = self
        copy.state = state
        copy.decided = time
        copy.value = nil
        copy.savedItem = item
        return copy
    }

    /// Eight hex digits that `taken` does not hold.
    public static func newID(avoiding taken: Set<String>) -> String {
        while true {
            let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
            if !taken.contains(id) { return id }
        }
    }
}

/// Every proposal of one database, as kept in its custom data under `customDataKey`.
public struct AgentProposals: Equatable, Sendable {
    public static let customDataKey = "PasswordPie.AgentProposals"
    /// A proposal older than this counts as gone, answered or not, and is dropped on the next write.
    public static let lifetime: TimeInterval = 30 * 86_400
    /// At most this many wait at once, from every agent and every Mac.
    public static let maxPending = 20
    /// At most this many of one agent (its identity as a grant keeps it, on any Mac) wait at once.
    public static let maxPendingPerAgent = 5
    /// At most this many of one agent are kept to wait in `rateWindow`, whatever became of them since.
    public static let maxKeptPerHour = 5
    public static let rateWindow: TimeInterval = 3600

    public private(set) var all: [AgentProposal] = []

    public init(_ proposals: [AgentProposal] = []) {
        all = proposals
    }

    private struct Stored: Codable {
        var version: Int
        var proposals: [AgentProposal]
    }

    /// What `customData` holds; nothing when it holds nothing readable.
    public init(customData: [String: String]) {
        guard let text = customData[Self.customDataKey], let stored = try? Self.decoder.decode(Stored.self, from: Data(text.utf8)) else { return }
        all = stored.proposals
    }

    /// Writes these into `customData`, or removes the key when there is nothing to keep.
    public func write(into customData: inout [String: String]) {
        guard !all.isEmpty, let data = try? Self.encoder.encode(Stored(version: 1, proposals: all.sorted { $0.id < $1.id })) else {
            customData[Self.customDataKey] = nil
            return
        }
        customData[Self.customDataKey] = String(decoding: data, as: UTF8.self)
    }

    /// The ones still kept at `now`: younger than `lifetime`.
    public func current(now: Date) -> [AgentProposal] {
        all.filter { now.timeIntervalSince($0.created) < Self.lifetime }.sorted { $0.created < $1.created }
    }

    public func pending(now: Date) -> [AgentProposal] {
        current(now: now).filter { $0.state == .pending }
    }

    public mutating func add(_ proposal: AgentProposal) {
        all.removeAll { $0.id == proposal.id }
        all.append(proposal)
    }

    public mutating func replace(_ proposal: AgentProposal) {
        guard let index = all.firstIndex(where: { $0.id == proposal.id }) else { return }
        all[index] = proposal
    }

    /// Why one more proposal of `agent` cannot be kept to wait now, or nil. The agent's own limits are said first. The
    /// broker asks before any window opens, and the store again inside the write, which sees every proposal kept before it.
    public func refusal(keepingFor agent: String, now: Date) -> AgentProposeResult? {
        let kept = current(now: now)
        let waiting = kept.filter { $0.state == .pending }
        if waiting.filter({ $0.agent == agent }).count >= Self.maxPendingPerAgent { return .agentFull }
        let lastHour = kept.filter { $0.agent == agent && $0.savedInWindow != true && $0.approvedCommand != true && now.timeIntervalSince($0.created) < Self.rateWindow }
        if lastHour.count >= Self.maxKeptPerHour { return .tooFast }
        if waiting.count >= Self.maxPending { return .full }
        return nil
    }

    /// As `refusal(keepingFor:now:)`, for this proposal: none for the output of a command the owner approved.
    public func refusal(keeping proposal: AgentProposal, now: Date) -> AgentProposeResult? {
        proposal.approvedCommand == true ? nil : refusal(keepingFor: proposal.agent, now: now)
    }

    /// Drops what is past its lifetime, with its value.
    public mutating func forgetEnded(now: Date) {
        all = current(now: now)
    }

    // Times as seconds since 1970, which the core library's merge reads without this library.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

/// How a save the owner answered went, when the item is written.
public enum AgentSaveResult: Equatable, Sendable {
    /// Written into this item, which `change` describes.
    case saved(item: UUID, change: AgentSaveChange)
    /// Nothing written, and why, for the owner: the item is gone, no longer shared, or the place is two items now.
    case failed(String)
}

/// How keeping a new proposal went.
public enum AgentProposeResult: Equatable, Sendable {
    case kept
    /// `AgentProposals.maxPending` already wait: nothing was kept.
    case full
    /// `AgentProposals.maxPendingPerAgent` of this agent already wait: nothing was kept.
    case agentFull
    /// `AgentProposals.maxKeptPerHour` of this agent were kept to wait in the last hour: nothing was kept.
    case tooFast
    /// The agents database could not be written.
    case notWritten
}

/// Where proposals are kept and how a saved one is written. The app's keeps each in a database's custom data
/// (`AgentSaves`): a change in the database of the item it changes, a new item in the default database for agent saves.
@MainActor
public protocol AgentSaveStore: AnyObject {
    /// The proposals of every database open to agents, without those past their lifetime, oldest first; nil while none is
    /// open to agents.
    var proposals: [AgentProposal]? { get }
    /// The proposals kept in `database`, or for nil in the default database for agent saves, where a new item goes; nil
    /// while that database is not open to agents (a save there is then refused).
    func proposals(in database: String?) -> [AgentProposal]?
    /// Keeps a new proposal waiting in `database` (nil: the default database for agent saves) and writes the file, unless
    /// `AgentProposals.refusal(keeping:now:)` says no when it is written, counting the proposals of every database open to
    /// agents (never for the output of an approved command).
    func propose(_ proposal: AgentProposal, in database: String?) async -> AgentProposeResult
    /// The owner saved a waiting one from the list: writes the value into the item and marks the proposal saved, in one
    /// write of the file that keeps it.
    func save(_ id: String) async -> AgentSaveResult
    /// The owner saved it in its window: in one write of `database` (nil: the default database for agent saves), the item
    /// made or changed and the proposal kept as saved, without its value and with `savedInWindow`. When it fails nothing
    /// at all is written. No limit applies.
    func saveNow(_ proposal: AgentProposal, in database: String?) async -> AgentSaveResult
    /// The owner rejected it: marks it rejected, without its value. False when it could not be written.
    func reject(_ id: String) async -> Bool
    /// Reject All in the list: one write of each database open to agents marks every waiting proposal it keeps rejected,
    /// without its value. The proposals rejected, for Activity; empty when none waited (nothing is written); nil when no
    /// database could be written.
    func rejectAll() async -> [AgentProposal]?
}
