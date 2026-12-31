import Foundation

// Standing permissions ("do not ask me every time"; "this agent session" is free, longer is Premium). A grant covers a
// later request only when the items and fields, the delivery, the agent, the project, the program and this Mac all
// match, and its time has not run out. Grants are kept in the database's custom data (Decided 2), never in the app's
// preferences, so `defaults write` cannot add one. Only the approval window, after Touch ID, creates one. See
// docs/AGENTS.md, "Standing permissions".

/// How long a standing permission lasts. 30 days is the most.
public enum AgentGrantLength: String, Codable, CaseIterable, Sendable {
    /// Until the agent process ends, and at most 12 hours.
    case session
    case hours8 = "8h"
    case days7 = "7d"
    case days30 = "30d"

    public var seconds: TimeInterval {
        switch self {
        case .session: return 12 * 3600
        case .hours8: return 8 * 3600
        case .days7: return 7 * 86_400
        case .days30: return 30 * 86_400
        }
    }

    /// "this agent session", "8 hours", "7 days", "30 days".
    public var label: String {
        switch self {
        case .session: return "this agent session"
        case .hours8: return "8 hours"
        case .days7: return "7 days"
        case .days30: return "30 days"
        }
    }

    /// The menu's words: "This agent session", "8 hours".
    public var menuTitle: String {
        self == .session ? "This agent session" : label
    }

    /// Preselected the first time.
    public static let `default` = AgentGrantLength.days7

    /// "This agent session" is free. A length that outlives the session is Premium.
    public var needsPremium: Bool { self != .session }
}

/// What the approval window may offer beside Allow Once.
public enum AgentLastingChoice: Equatable, Sendable {
    /// Not offered at all: a raw read, or a request that is not a run.
    case notOffered
    /// Shown greyed, with why (inline code, an unknown launcher…).
    case unavailable(String)
    case offered
    /// Only "this agent session": no agent was found in the processes that started the tool, or the one found is
    /// neither a known agent host nor a program with a valid signature of its own (`AgentCaller.holdsLongGrants`). A
    /// longer one could not be bound to it: it would cover whatever else has no agent, or runs from the same path.
    case sessionOnly
}

/// One secret a grant covers: which item and field, and how it is handed over.
public struct AgentGrantSecret: Codable, Equatable, Hashable, Sendable {
    public var item: UUID
    /// The field as a reference spells it after the item: ["password"], ["Key ID"], ["attachment", "AuthKey.p8"].
    public var field: [String]
    public var delivery: AgentDelivery
    public var name: String?

    public init(item: UUID, field: [String], delivery: AgentDelivery, name: String?) {
        self.item = item
        self.field = field
        self.delivery = delivery
        self.name = name
    }

    public init(_ secret: AgentResolvedSecret) {
        self.init(item: secret.item.id, field: secret.field.referenceSuffix, delivery: secret.delivery, name: secret.name)
    }
}

public struct AgentGrant: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// This Mac's identifier (`AgentMacIdentity`): the same database opened on another Mac does not use it.
    public var mac: String
    public var created: Date
    public var ends: Date
    public var length: AgentGrantLength
    /// For "this agent session": the agent session it belongs to (`AgentCaller.sessionKey`).
    public var session: String?
    /// `run` (`use`), or `login`.
    public var kind: AgentRequestKind
    /// The agent program's identity (`AgentProcess.identity`: for an interpreter, with its script), or "none" with no
    /// agent in the chain.
    public var agent: String
    public var agentName: String
    public var project: String
    public var program: AgentProgramBinding?
    public var secrets: [AgentGrantSecret]
    /// "Developer/Token › password", for the Agents pane. Names, never values.
    public var labels: [String]
    /// `login`: the site ("github.com"). A login grant is bound to the item, this site and the agent, in any project.
    public var site: String?
    /// `login`: true when it also covers sending the form (`--submit`). False, or nil in a grant an earlier version
    /// recorded: filling only.
    public var submit: Bool?
    /// Made from a request recorded for the owner's other Macs: the record's id (lower case). Such a grant counts only
    /// while that record says approved and names it (docs/WAITING_REQUESTS.md, "Back on the worker").
    public var request: String?
    /// The identifier of the Mac where the owner approved it; `mac` is the Mac that asked.
    public var approvedOn: String?

    public init(
        id: UUID = UUID(), mac: String, created: Date, length: AgentGrantLength, session: String?, kind: AgentRequestKind, agent: String,
        agentName: String, project: String, program: AgentProgramBinding?, secrets: [AgentGrantSecret], labels: [String],
        site: String? = nil, submit: Bool? = nil, request: String? = nil, approvedOn: String? = nil
    ) {
        self.id = id
        self.mac = mac
        self.created = created
        ends = created.addingTimeInterval(length.seconds)
        self.length = length
        self.session = session
        self.kind = kind
        self.agent = agent
        self.agentName = agentName
        self.project = project
        self.program = program
        self.secrets = secrets
        self.labels = labels
        self.site = site
        self.submit = submit
        self.request = request
        self.approvedOn = approvedOn
    }

    /// "7 days, this project": Activity's "allowed by …" and the tool's `status`.
    public var description: String {
        kind == .login ? "\(length.label), \(site ?? "this site")" : "\(length.label), this project"
    }

    public func isInForce(at now: Date) -> Bool { now < ends }

    /// Free only as a grant of the session length that is tied to an agent session, so it ends when that agent quits.
    /// A grant in the file that is one without the other counts as a longer one.
    public var needsPremium: Bool { length.needsPremium || session == nil }

    /// A session grant is this agent session's. A longer one counts only for a caller that would be offered one now: a
    /// grant an earlier version recorded for a program that is not signed, or for an interpreter whatever it ran, is
    /// kept until its time and never used.
    public func isUsable(by caller: AgentCaller) -> Bool {
        if let session { return session == caller.sessionKey }
        return caller.holdsLongGrants
    }
}

/// The agent a grant is bound to: its identity (`AgentProcess.identity`), or with no agent in the chain, "none".
public extension AgentCaller {
    var grantIdentity: String { agent?.identity ?? "none" }
}

/// Every grant of one database, as kept in its custom data under `customDataKey`.
public struct AgentGrants: Equatable, Sendable {
    public static let customDataKey = "PasswordPie.AgentGrants"

    public private(set) var all: [AgentGrant] = []
    /// Grants taken away before their time ran out, until that time. Merging another Mac's copy of the file, which may
    /// still hold one, does not bring it back (`AgentGrantsRecord.merged` in the core library).
    public private(set) var revoked: [Revoked] = []

    public struct Revoked: Codable, Equatable, Sendable {
        public var id: UUID
        public var ends: Date
    }

    public init(_ grants: [AgentGrant] = []) {
        all = grants
    }

    /// What `customData` holds; nothing when it holds nothing readable.
    public init(customData: [String: String]) {
        guard let text = customData[Self.customDataKey],
              let stored = try? Self.decoder.decode(Stored.self, from: Data(text.utf8)) else { return }
        all = stored.grants
        revoked = stored.revoked ?? []
    }

    /// True when no grant is kept.
    public var isEmpty: Bool { all.isEmpty }

    /// Writes these into `customData`, or removes the key when there is nothing to keep.
    public func write(into customData: inout [String: String]) {
        guard !all.isEmpty || !revoked.isEmpty else {
            customData[Self.customDataKey] = nil
            return
        }
        let data = (try? Self.encoder.encode(Stored(version: 1, grants: all, revoked: revoked.isEmpty ? nil : revoked))) ?? Data()
        customData[Self.customDataKey] = String(decoding: data, as: UTF8.self)
    }

    public mutating func add(_ grant: AgentGrant) {
        all.append(grant)
    }

    public mutating func remove(_ id: UUID) {
        removeAll { $0.id == id }
    }

    public mutating func removeAll(where predicate: (AgentGrant) -> Bool) {
        for grant in all where predicate(grant) && !revoked.contains(where: { $0.id == grant.id }) {
            revoked.append(Revoked(id: grant.id, ends: grant.ends))
        }
        all.removeAll(where: predicate)
    }

    /// Drops the record of a taken-away grant once the grant would have ended by itself.
    public mutating func forgetEnded(now: Date) {
        revoked.removeAll { $0.ends <= now }
    }

    /// The grants that count on this Mac now: this Mac's, not ended, and a session grant only while its agent session
    /// runs (`sessionAlive`).
    public func inForce(mac: String, now: Date, sessionAlive: (String) -> Bool) -> [AgentGrant] {
        all.filter { grant in
            grant.mac == mac && grant.isInForce(at: now) && (grant.session.map(sessionAlive) ?? true)
        }
    }

    /// The grant among `grants` that covers every secret of `query` bound to `program`, if one does.
    public static func covering(_ query: AgentGrantQuery, program: AgentProgramBinding?, in grants: [AgentGrant]) -> AgentGrant? {
        guard query.canGrant, !query.raw, !query.secrets.isEmpty else { return nil }
        let asked = Set(query.secrets.map(AgentGrantSecret.init))
        return grants.first { grant in
            guard grant.kind == query.kind, grant.agent == query.caller.grantIdentity, grant.isUsable(by: query.caller),
                  asked.isSubset(of: Set(grant.secrets)) else { return false }
            if query.kind == .login {
                // The item, the site and the agent: a login runs no command, and the same browser serves every project.
                // A grant for filling does not cover sending the form.
                guard let site = query.site else { return false }
                return grant.site == site && (!query.submit || grant.submit == true)
            }
            return grant.project == query.caller.project && grant.program?.key == program?.key
        }
    }

    /// The grants for this agent in this project.
    public static func applying(to caller: AgentCaller, in grants: [AgentGrant]) -> [AgentGrant] {
        grants.filter { grant in
            grant.agent == caller.grantIdentity && (grant.kind == .login || grant.project == caller.project) && grant.isUsable(by: caller)
        }
    }

    private struct Stored: Codable {
        var version: Int
        var grants: [AgentGrant]
        var revoked: [Revoked]?
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder = JSONDecoder()
}

/// Whether the agent session a session grant belongs to still runs: its key names a process by pid and start time.
public enum AgentSessionLiveness {
    public static func isAlive(_ sessionKey: String, facts: ProcessFacts = LiveProcessFacts.shared) -> Bool {
        let parts = sessionKey.split(separator: ":")
        guard parts.count == 3, let pid = Int32(parts[1]), let start = UInt64(parts[2]) else { return false }
        return facts.info(pid)?.startTime == start
    }
}
