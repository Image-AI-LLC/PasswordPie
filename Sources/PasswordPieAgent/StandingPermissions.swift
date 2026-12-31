import CryptoKit
import Foundation
import IOKit

/// The broker's grant store: standing permissions kept in the custom data of the database that holds the items they name.
/// The app hands it how to read and change each open database's grants, and its own Premium check; nothing in a request
/// says anything about Premium. "This agent session" is free; a grant that outlives the session is made and used only
/// with Premium. See docs/AGENTS.md, "Standing permissions", and docs/ONE_COPY.md, section 5.
@MainActor
public final class StandingPermissions: AgentGrantStore {
    /// This Mac's identifier. A grant made on another Mac does not count here.
    public let mac: String
    public var clock: () -> Date = Date.init
    /// The app's own `appHasPremium()`. Without it no grant longer than the agent session is made, and none is used.
    public var hasPremium: () -> Bool
    /// Whether the agent session a "this agent session" grant belongs to still runs.
    public var sessionAlive: (String) -> Bool = { AgentSessionLiveness.isAlive($0) }
    /// Agent access was turned off at this time: this Mac's "this agent session" grants made before it have ended.
    public var sessionsEndedAt: Date?
    /// The grants changed (made, revoked): the Agents pane reads them again.
    public var onChange: (() -> Void)?
    /// For a grant made from a request recorded for the owner's other Macs (`AgentGrant.request`): when it ends here and
    /// the name of the Mac that approved it, or nil when it counts for nothing (`WaitingRequests.lastingEnd`). Without
    /// it, such a grant counts for nothing.
    public var fromRequest: ((AgentGrant, String) -> (ends: Date, approvedOn: String)?)?

    /// The grants of the database at a path, or nil while that database is not open to agents (closed, or its switch
    /// off): it then has none in force.
    private let read: (String) -> AgentGrants?
    /// Changes the grants of the database at a path and writes that file, then says whether the file holds the change.
    /// The app's memory keeps what the file holds until then, so what this store did meanwhile is kept here.
    private let write: (String, @escaping (inout AgentGrants) -> Void, @escaping (Bool) -> Void) -> Void
    /// The paths of the open databases, whatever their switch: what Revoke All and the end of session grants reach.
    private let databases: () -> [String]
    /// Made and not written yet, with the database each is kept in. Everything kept in memory here belongs to one
    /// database and counts in no other.
    private var pending: [(database: String, grant: AgentGrant)] = []
    /// Revoked in this run of the app, by database: never used again, whether or not the file was written.
    private var revoked: [String: Set<UUID>] = [:]
    /// When Revoke All was chosen, for each database open then. A database that opens later is not revoked by it.
    private var revokedAllAt: [String: Date] = [:]
    /// What each request's command was bound to when its window opened, by `AgentGrantQuery.id`: a lasting choice
    /// records that, and only if the files are still the same.
    private var offered: [UUID: AgentProgramBinding] = [:]
    /// The databases whose files no longer hold the session grants ended at `sessionsEndedAt` (written, or being
    /// written). Every other database open to agents has them removed when it opens.
    private var sessionsEndedIn: Set<String> = []

    public init(
        mac: String = AgentMacIdentity.current, hasPremium: @escaping () -> Bool, read: @escaping (String) -> AgentGrants?,
        write: @escaping (String, @escaping (inout AgentGrants) -> Void, @escaping (Bool) -> Void) -> Void,
        databases: @escaping () -> [String]
    ) {
        self.mac = mac
        self.hasPremium = hasPremium
        self.read = read
        self.write = write
        self.databases = databases
    }

    /// The grants that count on this Mac now, Premium or not, in every database open to agents. Empty while locked.
    public var inForce: [AgentGrant] { databases().flatMap(inForce(in:)) }

    /// The grants of the database at `database` that count on this Mac now, Premium or not. None while it is not open to
    /// agents.
    public func inForce(in database: String) -> [AgentGrant] {
        guard var grants = read(database) else { return [] }
        for (owner, grant) in pending where owner == database && !grants.all.contains(where: { $0.id == grant.id }) { grants.add(grant) }
        let now = clock()
        return grants.inForce(mac: mac, now: now, sessionAlive: sessionAlive).compactMap { grant in
            if revoked[database]?.contains(grant.id) == true { return nil }
            if let revokedAllAt = revokedAllAt[database], grant.created <= revokedAllAt { return nil }
            if grant.session != nil, let ended = sessionsEndedAt, grant.created <= ended { return nil }
            guard grant.request != nil else { return grant }
            // Made on another Mac from a request: only while its record says approved and names it, and no longer than
            // its length from when this Mac first saw it.
            guard let made = fromRequest?(grant, database), now < made.ends else { return nil }
            var counted = grant
            counted.ends = made.ends
            return counted
        }
    }

    /// Grants made from requests recorded for the owner's other Macs, in every open database, whichever Mac they are for
    /// and whether or not they count: for the Agents pane, where they are listed under the Mac they are for, with Revoke.
    public var madeFromRequests: [(database: String, grant: AgentGrant)] {
        let now = clock()
        return databases().flatMap { database in
            (read(database)?.all ?? []).filter { grant in
                grant.request != nil && grant.isInForce(at: now) && revoked[database]?.contains(grant.id) != true
                    && !(revokedAllAt[database].map { grant.created <= $0 } ?? false)
            }.map { (database, $0) }
        }
    }

    /// The open databases with the grants in force in each, those with none left out, for the Agents pane.
    public var inForceByDatabase: [(database: String, grants: [AgentGrant])] {
        databases().map { ($0, inForce(in: $0)) }.filter { !$0.1.isEmpty }
    }

    /// The grants that may be used now, in every database open to agents.
    private var usable: [AgentGrant] { databases().flatMap(usable(in:)) }

    /// The grants of the database at `database` that may be used now: those in force that are free, and with Premium the
    /// rest.
    private func usable(in database: String) -> [AgentGrant] {
        let grants = inForce(in: database)
        guard !grants.isEmpty, !hasPremium() else { return grants }
        return grants.filter { !$0.needsPremium }
    }

    /// What a run's command is bound to, or why it asks every time.
    public func program(for query: AgentGrantQuery) -> AgentProgramVerdict {
        query.programVerdict
    }

    // MARK: AgentGrantStore

    /// The request's secrets by the database that holds each, in the order first asked: each part is matched against
    /// that database's grants only, so a grant kept in one file never covers an item of another, even one with the same
    /// UUID and field.
    static func byDatabase(_ query: AgentGrantQuery) -> [(database: String, query: AgentGrantQuery)] {
        var order: [String] = []
        var parts: [String: [AgentResolvedSecret]] = [:]
        for secret in query.secrets {
            if parts[secret.item.database] == nil { order.append(secret.item.database) }
            parts[secret.item.database, default: []].append(secret)
        }
        return order.map { database in
            var part = query
            part.secrets = parts[database] ?? []
            return (database, part)
        }
    }

    /// Covered when every secret is named by a grant in force in its own database, with every binding: one grant per
    /// database, each covering that database's part. The answer names the covering grant that ends soonest.
    public func grant(covering query: AgentGrantQuery) -> String? {
        guard query.canGrant, !query.raw, query.kind == .use || query.kind == .login, !query.secrets.isEmpty else { return nil }
        let parts = Self.byDatabase(query).map { (query: $0.query, grants: usable(in: $0.database)) }
        guard parts.allSatisfy({ !$0.grants.isEmpty }) else { return nil }
        var binding: AgentProgramBinding?
        if query.kind == .use {
            guard case .bound(let bound) = program(for: query) else { return nil }
            binding = bound
        }
        var covering: [(database: String, grant: AgentGrant)] = []
        for (database, part) in zip(Self.byDatabase(query).map(\.database), parts) {
            guard let grant = AgentGrants.covering(part.query, program: binding, in: part.grants) else { return nil }
            covering.append((database, grant))
        }
        guard let soonest = covering.min(by: { $0.grant.ends < $1.grant.ends }) else { return nil }
        // "7 days, approved on MacBook Pro" for one made from a request.
        if soonest.grant.request != nil, let made = fromRequest?(soonest.grant, soonest.database) {
            return "\(soonest.grant.length.label), approved on \(made.approvedOn)"
        }
        return soonest.grant.description
    }

    public func grants(for caller: AgentCaller) -> [String] {
        AgentGrants.applying(to: caller, in: usable).map { "\($0.description): \($0.program?.display ?? "login") (\($0.labels.joined(separator: ", ")))" }
    }

    public func covers(_ item: AgentItem, for caller: AgentCaller) -> Bool {
        guard !item.isWallet else { return false }
        // `list` says whether running with the item would ask; a login grant does not cover that. Only the grants of the
        // item's own database count.
        return AgentGrants.applying(to: caller, in: usable(in: item.database)).contains {
            $0.kind == .use && $0.secrets.contains { $0.item == item.id }
        }
    }

    /// Offered when it could be offered for each database's part: every secret's database is open to agents, and the
    /// program and the caller allow it, which are the same for every part.
    public func lastingChoice(for query: AgentGrantQuery) -> AgentLastingChoice {
        guard query.canGrant, !query.raw, query.secrets.allSatisfy({ read($0.item.database) != nil }) else { return .notOffered }
        if query.kind == .login, query.site != nil { return query.caller.holdsLongGrants ? .offered : .sessionOnly }
        guard query.kind == .use else { return .notOffered }
        switch program(for: query) {
        case .asksEveryTime(let why):
            return .unavailable(why)
        case .bound(let binding):
            if offered.count > 64 { offered.removeAll() }
            offered[query.id] = binding
            return query.caller.holdsLongGrants ? .offered : .sessionOnly
        }
    }

    /// What the binding the window offers covers and what it leaves out. After `lastingChoice(for:)`.
    public func lastingScope(for query: AgentGrantQuery) -> String? {
        offered[query.id]?.scope?.text
    }

    @discardableResult
    public func approved(_ query: AgentGrantQuery, decision: AgentApprovalDecision) -> String? {
        guard query.canGrant else { return nil }
        let shown = offered.removeValue(forKey: query.id)
        if query.kind == .login { return approvedLogin(query, decision: decision) }
        guard case .allowLasting(let selected, let length) = decision, !query.raw, query.kind == .use,
              !length.needsPremium || hasPremium(), length == .session || query.caller.holdsLongGrants,
              // What the owner saw when the window opened, and the files are still the same now.
              let shown, case .bound(let binding) = program(for: query), binding.key == shown.key else { return nil }
        let chosen = query.secrets.enumerated().filter { selected.contains($0.offset) }.map(\.element)
        guard !chosen.isEmpty else { return nil }
        return record(chosen, labels: chosen.map(\.logLabel), kind: .use, length: length, caller: query.caller, program: binding, site: nil)
    }

    /// One decision: a grant in each database that holds a chosen secret, each naming only that database's items, with
    /// the same agent, project, program or site, length, Mac, creation time and session. Each is written into its own
    /// file; one whose write fails does not exist, and is never written into another database instead.
    private func record(
        _ chosen: [AgentResolvedSecret], labels: [String], kind: AgentRequestKind, length: AgentGrantLength, caller: AgentCaller,
        program: AgentProgramBinding?, site: String?, submit: Bool? = nil
    ) -> String? {
        let created = clock()
        var order: [String] = []
        var parts: [String: [Int]] = [:]
        for (index, secret) in chosen.enumerated() {
            if parts[secret.item.database] == nil { order.append(secret.item.database) }
            parts[secret.item.database, default: []].append(index)
        }
        var made: [AgentGrant] = []
        for database in order where read(database) != nil {
            let indices = parts[database] ?? []
            let grant = AgentGrant(
                mac: mac, created: created, length: length, session: length == .session ? caller.sessionKey : nil, kind: kind,
                agent: caller.grantIdentity, agentName: caller.agentName, project: caller.project, program: program,
                secrets: indices.map { AgentGrantSecret(chosen[$0]) }, labels: indices.map { labels[$0] }, site: site,
                submit: submit
            )
            pending.append((database, grant))
            change(in: database, { $0.add(grant) }) { [weak self] _ in self?.pending.removeAll { $0.grant.id == grant.id } }
            made.append(grant)
        }
        return made.first?.description
    }

    /// A login grant: the item the owner picked, its site, this agent; no program and no project to bind.
    private func approvedLogin(_ query: AgentGrantQuery, decision: AgentApprovalDecision) -> String? {
        guard case .allowLasting(let selected, let length) = decision, !query.raw, let site = query.site,
              !length.needsPremium || hasPremium(), length == .session || query.caller.holdsLongGrants else { return nil }
        let chosen = query.secrets.enumerated().filter { selected.contains($0.offset) }.map(\.element)
        guard chosen.count == 1 else { return nil }
        let labels = chosen.map { "\($0.item.folder.isEmpty ? $0.item.title : $0.item.folderText + "/" + $0.item.title) › login" }
        return record(chosen, labels: labels, kind: .login, length: length, caller: query.caller, program: nil, site: site, submit: query.submit)
    }

    // MARK: Revoking

    /// Revokes the grant `id` kept in the database at `database`, in that file only. Counts at once, also before the file
    /// is written.
    public func revoke(_ id: UUID, in database: String) {
        revoked[database, default: []].insert(id)
        pending.removeAll { $0.database == database && $0.grant.id == id }
        change(in: database) { $0.remove(id) }
    }

    /// Every grant, this Mac's and other Macs', in every open database, each file in its own write. A database that is
    /// closed is not touched, and its grants count when it opens. `done` gets, once every write has landed, each database
    /// written and whether its file holds the change.
    public func revokeAll(then done: @escaping ([String: Bool]) -> Void = { _ in }) {
        let open = Array(Set(databases()))
        guard !open.isEmpty else { return done([:]) }
        let now = clock()
        var results: [String: Bool] = [:]
        for database in open {
            revokedAllAt[database] = now
            pending.removeAll { $0.database == database }
            change(in: database, { $0.removeAll { _ in true } }) { written in
                results[database] = written
                if results.count == open.count { done(results) }
            }
        }
    }

    /// Agent access was turned off: every "this agent session" grant of this Mac ends, in every database. The others stay
    /// and do nothing while it is off. Another Mac's session grants are that Mac's: its own switch and its own agents end
    /// them. Each open database's file is written now, every other one when it opens (`unlocked`).
    public func endSessions() {
        sessionsEndedAt = clock()
        sessionsEndedIn = []
        pending.removeAll { $0.grant.session != nil }
        endSessionGrants()
    }

    /// PasswordPie was unlocked, or a database joined those open to agents: what had to wait for it is written now.
    public func unlocked() {
        endSessionGrants()
    }

    /// Removes this Mac's session grants that ended at `sessionsEndedAt` from each database open to agents whose file
    /// has not had them removed yet. A write that fails is tried again at the next opening.
    private func endSessionGrants() {
        guard let ended = sessionsEndedAt else { return }
        let mac = mac
        let isEnded: (AgentGrant) -> Bool = { $0.mac == mac && $0.session != nil && $0.created <= ended }
        for database in Set(databases()) where !sessionsEndedIn.contains(database) {
            guard let grants = read(database) else { continue }
            sessionsEndedIn.insert(database)
            guard grants.all.contains(where: isEnded) else { continue }
            change(in: database, { $0.removeAll(where: isEnded) }) { [weak self] written in
                if !written { self?.sessionsEndedIn.remove(database) }
            }
        }
    }

    /// Applies `edit` to the grants of the database at `database`, after dropping what has ended there: grants past their
    /// time, and this Mac's session grants whose agent quit.
    private func change(
        in database: String, _ edit: @escaping (inout AgentGrants) -> Void, then done: @escaping (Bool) -> Void = { _ in }
    ) {
        let now = clock()
        let mac = mac
        let alive = sessionAlive
        write(database, { grants in
            grants.removeAll { grant in
                !grant.isInForce(at: now) || (grant.mac == mac && grant.session.map { !alive($0) } ?? false)
            }
            edit(&grants)
            grants.forgetEnded(now: now)
        }, { [weak self] written in
            done(written)
            self?.onChange?()
        })
        onChange?()
    }
}

/// This Mac's identifier for grants: a hash of the hardware UUID with PasswordPie's own label, so the database holds no
/// hardware identifier that means anything elsewhere.
public enum AgentMacIdentity {
    public static let current: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let uuid = (IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String) ?? ""
        return identifier(hardwareUUID: uuid)
    }()

    public static func identifier(hardwareUUID: String) -> String {
        let digest = SHA256.hash(data: Data("PasswordPie agent grants \(hardwareUUID)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
