import Foundation

// Answering a request recorded on another Mac, and what an answer is worth on the Mac that recorded it
// (docs/WAITING_REQUESTS.md, "On the owner's Mac" and "Back on the worker").

/// Why an approval was not written. Each says so in plain words in the dialog.
public enum AgentApprovalRefusal: Error, Equatable, Sendable {
    /// The record is no longer waiting in this Mac's copy: answered, expired, or gone.
    case notWaiting
    /// It was last asked 48 hours ago or more, by this Mac's clock.
    case tooOld
    /// An item it names is not in this Mac's copy, or is no longer shared with agents.
    case itemMissing
    /// 7 or 30 days without Premium on this Mac.
    case needsPremium
    /// A length the record's caller may not hold.
    case notOffered
    /// The database could not be written.
    case notWritten

    public var sentence: String {
        switch self {
        case .notWaiting: return "This request is no longer waiting: it was answered, or it expired."
        case .tooOld: return "This request was asked more than 48 hours ago. The job asks again the next time it runs."
        case .itemMissing: return "A secret it asks for is not in this Mac's copy of the database, or is no longer shared with agents."
        case .needsPremium: return "Allowing for 7 or 30 days needs PasswordPie Premium on this Mac."
        case .notOffered: return "This caller can be allowed once only."
        case .notWritten: return "PasswordPie could not save the database. Nothing was approved."
        }
    }
}

/// What the Mac that recorded a request learns when the owner's answer first reaches it, once per record.
public struct AgentRequestArrival: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case approved
        case rejected
        /// Approved, but first seen here 49 hours or more after it was last asked: it does not count.
        case tooLate
    }

    public var kind: Kind
    public var record: AgentWaitingRequest
}

public extension WaitingRequests {
    // MARK: The owner's list, on every Mac

    /// The records waiting less than 48 hours by this Mac's clock, in every database open to agents, newest first. This
    /// Mac's own included.
    var listed: [(database: String, record: AgentWaitingRequest)] {
        let now = clock()
        return all.filter { AgentRequestLimits.isListed($0.record, now: now) }.sorted { $0.record.asked > $1.record.asked }
    }

    /// One-use approvals that may still be used: approved once, not used, not ended. For Preferences, where they can be
    /// taken back.
    var oneUseApprovals: [(database: String, record: AgentWaitingRequest)] {
        let now = clock().timeIntervalSince1970
        return all.filter { entry in
            let record = entry.record
            return record.state == .approved && record.answer?.length == .once && now < (record.answer?.ends ?? 0)
        }
    }

    /// The lengths the dialog offers for `record`: once for every request; 7 and 30 days only for a caller that may hold
    /// a permission longer than its session.
    nonisolated static func lengths(for record: AgentWaitingRequest) -> [AgentRequestLength] {
        record.ask.longGrants ? [.once, .days7, .days30] : [.once]
    }

    /// Approves `id` in `database` for `length`, in one write of that database: the record says approved, and for 7 or
    /// 30 days a grant for the recording Mac is added beside it. `itemsHere` says whether this Mac's copy holds and shares
    /// every item the record names; `labels` are the grant's names for them. Checked again inside the write.
    func approve(
        _ id: String, in database: String, length: AgentRequestLength, labels: [String], itemsHere: @escaping ([AgentGrantSecret]) -> Bool
    ) async -> Result<AgentWaitingRequest, AgentApprovalRefusal> {
        if length.needsPremium, !hasPremium() { return .failure(.needsPremium) }
        let now = clock()
        let mac = mac
        let name = macName()
        var refusal: AgentApprovalRefusal = .notWaiting
        var approved: AgentWaitingRequest?
        let written = await change(in: database) { customData in
            var records = AgentWaitingRequests(customData: customData)
            guard let index = records.all.firstIndex(where: { $0.id == id.lowercased() }), records.all[index].state == .waiting else {
                refusal = .notWaiting
                return false
            }
            var record = records.all[index]
            guard AgentRequestLimits.isListed(record, now: now) else {
                refusal = .tooOld
                return false
            }
            guard Self.lengths(for: record).contains(length) else {
                refusal = .notOffered
                return false
            }
            guard itemsHere(record.ask.secrets) else {
                refusal = .itemMissing
                return false
            }
            let at = now.timeIntervalSince1970.rounded()
            var answer = AgentRequestAnswer(at: at, mac: mac, macName: name, length: length, ends: at + length.seconds)
            if let grantLength = length.grantLength {
                var grants = AgentGrants(customData: customData)
                let grant = AgentGrant(
                    mac: record.ask.mac, created: now, length: grantLength, session: nil, kind: .use, agent: record.ask.agent,
                    agentName: record.ask.agentName, project: record.ask.project, program: record.ask.program, secrets: record.ask.secrets,
                    labels: labels, request: record.id, approvedOn: mac
                )
                grants.add(grant)
                grants.write(into: &customData)
                answer.id = grant.id.uuidString.lowercased()
                answer.ends = grant.ends.timeIntervalSince1970
            } else {
                answer.id = AgentWaitingRequest.newID()
            }
            record.state = .approved
            record.answer = answer
            record.texts = nil
            record.withoutText = nil
            records.all[index] = record
            records.write(into: &customData)
            approved = record
            return true
        }
        guard let approved else { return .failure(refusal) }
        return written ? .success(approved) : .failure(.notWritten)
    }

    /// Rejects every record named, as the owner's rejection: one write of each database. Returns those rejected.
    @discardableResult
    func reject(_ ids: [(database: String, id: String)]) async -> [AgentWaitingRequest] {
        let now = clock()
        let mac = mac
        let name = macName()
        var rejected: [AgentWaitingRequest] = []
        for (database, entries) in Dictionary(grouping: ids, by: \.database) {
            let wanted = Set(entries.map { $0.id.lowercased() })
            var changed: [AgentWaitingRequest] = []
            let written = await change(in: database) { customData in
                var records = AgentWaitingRequests(customData: customData)
                for index in records.all.indices where wanted.contains(records.all[index].id) && records.all[index].state == .waiting {
                    records.all[index].state = .rejected
                    records.all[index].answer = AgentRequestAnswer(at: now.timeIntervalSince1970.rounded(), mac: mac, macName: name)
                    records.all[index].texts = nil
                    records.all[index].withoutText = nil
                    changed.append(records.all[index])
                }
                guard !changed.isEmpty else { return false }
                records.write(into: &customData)
                return true
            }
            if written { rejected += changed }
        }
        return rejected
    }

    /// Takes back one-use approvals not used yet: each is rejected, as the owner's rejection, in one write of each
    /// database. A used one stays used. Revoke All, unsharing and the switch use `revokingOneUse` instead, inside the
    /// write they already make.
    @discardableResult
    func revokeOneUse(where matches: @escaping (AgentWaitingRequest) -> Bool, in databases: [String]) async -> [AgentWaitingRequest] {
        let now = clock()
        let mac = mac
        let name = macName()
        var revoked: [AgentWaitingRequest] = []
        for database in databases {
            var changed: [AgentWaitingRequest] = []
            let written = await change(in: database) { customData in
                var records = AgentWaitingRequests(customData: customData)
                changed = Self.revokingOneUse(&records, where: matches, mac: mac, name: name, now: now)
                guard !changed.isEmpty else { return false }
                records.write(into: &customData)
                return true
            }
            if written { revoked += changed }
        }
        return revoked
    }

    /// The edit `revokeOneUse` makes, for a write that is made anyway.
    nonisolated static func revokingOneUse(
        _ records: inout AgentWaitingRequests, where matches: (AgentWaitingRequest) -> Bool, mac: String, name: String, now: Date
    ) -> [AgentWaitingRequest] {
        var changed: [AgentWaitingRequest] = []
        for index in records.all.indices {
            let record = records.all[index]
            guard record.state == .approved, record.answer?.length == .once, matches(record) else { continue }
            records.all[index].state = .rejected
            records.all[index].answer = AgentRequestAnswer(at: now.timeIntervalSince1970.rounded(), mac: mac, macName: name)
            changed.append(records.all[index])
        }
        return changed
    }

    // MARK: Back on the Mac that recorded it

    /// Notes when this Mac first sees the answer to each of its records, and says what arrived, once per record. An
    /// approval first seen 49 hours or more after it was last asked does not count.
    func noticeAnswers() -> [AgentRequestArrival] {
        let now = clock()
        let fresh = all.map(\.record).filter { record in
            record.ask.mac == mac && local.state.logged?[record.id] == nil
                && (record.state == .approved || record.isOwnersRejection || record.state == .used)
        }
        guard !fresh.isEmpty else { return [] }
        // Checking a grant made from a request may have seen the answer first: its time is kept, and judged.
        var firstSeen: [String: Double] = [:]
        guard local.change({ state in
            for record in fresh {
                let seen = state.seen[record.id] ?? now.timeIntervalSince1970
                state.seen[record.id] = seen
                firstSeen[record.id] = seen
                state.logged = (state.logged ?? [:]).merging([record.id: now.timeIntervalSince1970]) { first, _ in first }
            }
        }) else { return [] }
        return fresh.compactMap { record in
            // An answer made here (Deny in this Mac's window, or the owner answering on the Mac that asked) did not
            // arrive from anywhere: it was logged when it was made.
            guard record.answer?.mac != mac else { return nil }
            switch record.state {
            case .approved:
                let seen = firstSeen[record.id].map { Date(timeIntervalSince1970: $0) } ?? now
                let inTime = AgentRequestLimits.arrivedInTime(record, seen: seen)
                return AgentRequestArrival(kind: inTime ? .approved : .tooLate, record: record)
            case .rejected: return AgentRequestArrival(kind: .rejected, record: record)
            default: return nil
            }
        }
    }

    /// When this Mac first saw `record`'s answer; now when it sees it now (noted in local state).
    private func firstSeen(_ record: AgentWaitingRequest) -> Date? {
        if let seen = local.state.seen[record.id] { return Date(timeIntervalSince1970: seen) }
        let now = clock()
        guard local.change({ $0.seen[record.id] = now.timeIntervalSince1970 }) else { return nil }
        return now
    }

    /// For a grant made from a request: when it ends on this Mac, and the name of the Mac that approved it; nil when it
    /// counts for nothing. Its record, in the same database, must say approved and name it, and must be this Mac's and
    /// first seen here within 49 hours of when it was last asked; the grant must hold what the record holds. It ends no
    /// later than its length after it was first seen here, whatever the approving Mac's clock said.
    func lastingEnd(of grant: AgentGrant, in database: String) -> (ends: Date, approvedOn: String)? {
        guard let id = grant.request?.lowercased(), let customData = read(database),
              let record = AgentWaitingRequests(customData: customData)[id] else { return nil }
        guard record.state == .approved, let answer = record.answer, answer.id == grant.id.uuidString.lowercased(),
              let length = answer.length, let grantLength = length.grantLength, grant.length == grantLength,
              record.ask.mac == mac, grant.mac == mac, grant.kind == .use, grant.agent == record.ask.agent,
              grant.project == record.ask.project, grant.program == record.ask.program,
              Set(grant.secrets) == Set(record.ask.secrets), grant.secrets.count == record.ask.secrets.count,
              let seen = firstSeen(record), AgentRequestLimits.arrivedInTime(record, seen: seen) else { return nil }
        return (min(grant.ends, seen.addingTimeInterval(grantLength.seconds)), answer.macName ?? "another Mac")
    }

    /// The one-use approval that covers `query`, bound to `binding`, used up: marked in local state (before anything
    /// else: if that cannot be written, nothing is used and the request asks), in memory, then in the database. Nil when
    /// none covers it. A run covered must ask for exactly the record's secrets, as this agent, in this project, with the
    /// same program binding key, within 7 days of the approval and of its first sight here.
    func useOneUse(_ query: AgentGrantQuery, binding: AgentProgramBinding) async -> AgentWaitingRequest? {
        guard !query.raw, query.kind == .use, !query.secrets.isEmpty else { return nil }
        let databases = Set(query.secrets.map(\.item.database))
        guard databases.count == 1, let database = databases.first, let customData = read(database) else { return nil }
        let asked = query.secrets.map(AgentGrantSecret.init)
        let now = clock()
        let candidates = AgentWaitingRequests(customData: customData).all.filter { record in
            guard record.state == .approved, let answer = record.answer, answer.length == .once, let ends = answer.ends,
                  now.timeIntervalSince1970 < ends, record.ask.mac == mac, record.ask.agent == query.caller.grantIdentity,
                  record.ask.project == query.caller.project, record.ask.program.key == binding.key,
                  Set(record.ask.secrets) == Set(asked), record.ask.secrets.count == asked.count else { return false }
            // Used here already, in this run or before; or asked before this Mac's local state was made, which then may
            // have lost that it was used.
            return !usedInThisRun.contains(record.id) && local.state.used[record.id] == nil && record.asked >= local.state.since.rounded()
        }
        for record in candidates.sorted(by: { $0.asked < $1.asked }) {
            guard let seen = firstSeen(record), AgentRequestLimits.arrivedInTime(record, seen: seen),
                  now < seen.addingTimeInterval(AgentRequestLimits.oneUseLasts) else { continue }
            let ends = record.answer?.ends ?? now.timeIntervalSince1970
            guard local.change({ $0.used[record.id] = ends }) else { return nil }
            usedInThisRun.insert(record.id)
            let at = now.timeIntervalSince1970.rounded()
            _ = await change(in: database) { customData in
                var records = AgentWaitingRequests(customData: customData)
                guard let index = records.all.firstIndex(where: { $0.id == record.id }) else { return false }
                records.all[index].state = .used
                records.all[index].used = at
                records.all[index].texts = nil
                records.all[index].withoutText = nil
                records.write(into: &customData)
                return true
            }
            return record
        }
        return nil
    }
}
