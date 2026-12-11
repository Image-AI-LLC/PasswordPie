#if PP_DIRECT
import AppKit
import PasswordPieAgent
import SwiftUI

/// Preferences > Agents > Requests from other Macs (docs/WAITING_REQUESTS.md, "On the owner's Mac"): every request
/// nobody answered on the Mac that asked, less than 48 hours old, in every database open to agents, with Review… and
/// Reject.
struct OtherMacRequestsSection: View {
    @ObservedObject var access: AgentAccess
    @ObservedObject var session: VaultSession
    @State private var confirmingRejectAll = false

    private var note: Font { .system(size: 11) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Self.explained)
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if access.otherMacRequests.isEmpty {
                Text("None.").font(note).foregroundStyle(.secondary)
            }
            let databases = session.agentOpenDatabases.count
            ForEach(access.otherMacRequests) { row in
                OtherMacRequestRow(
                    row: row,
                    mac: row.record.ask.mac == access.broker.mac ? "this Mac" : row.record.ask.macName,
                    database: databases > 1 ? session.agentDatabaseName(row.database) : nil,
                    review: { AgentRequestDialogs.shared.show(row, access: access) },
                    reject: { Task { await access.rejectRequest(row) } }
                )
                PaneRule()
            }
            if access.otherMacRequests.count >= 2 {
                Button("Reject All") { confirmingRejectAll = true }
                    .accessibilityIdentifier("agents.requests.rejectAll")
                    .confirmationDialog(
                        AgentAccess.rejectAllRequestsQuestion(access.otherMacRequests.count), isPresented: $confirmingRejectAll,
                        titleVisibility: .visible
                    ) {
                        Button("Reject All", role: .destructive) { Task { await access.rejectAllRequests() } }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The jobs that asked will ask again the next time they run.")
                    }
            }
            if let problem = access.requestsProblem {
                Text(problem).font(note).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static let explained = "A request nobody answered in 2 minutes on a Mac with Ask on my other Macs turned on waits here for 48 hours. Review it, then allow it or reject it; the job's next run on that Mac passes once the database file has travelled back."

    /// "today 02:14, 7 hours ago", "yesterday 23:40, 9 hours ago", "on 9 Dec 23:40, 2 days ago": when a request was
    /// asked, by this Mac's clock.
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "today \(time.string(from: date))"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            day = "yesterday \(time.string(from: date))"
        } else {
            let full = DateFormatter()
            full.dateFormat = "d MMM HH:mm"
            day = "on \(full.string(from: date))"
        }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        let ago = minutes < 60
            ? "\(minutes) minute\(minutes == 1 ? "" : "s") ago"
            : minutes < 48 * 60 ? "\(minutes / 60) hour\(minutes / 60 == 1 ? "" : "s") ago" : "\(minutes / 1440) days ago"
        return "\(day), \(ago)"
    }
}

private struct OtherMacRequestRow: View {
    let row: AgentAccess.RequestRow
    let mac: String
    /// The database that keeps it, named only when more than one is open to agents.
    let database: String?
    let review: () -> Void
    let reject: () -> Void

    var body: some View {
        let ask = row.record.ask
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ask.agentName).font(.system(size: 12, weight: .medium))
                    Text("\(mac) · \(OtherMacRequestsSection.when(row.record.askedDate))").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let command = ask.command {
                    Text(command).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle).help(command)
                }
                Text(AgentAccess.tilde(ask.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(ask.secrets.count == 1 ? "1 secret" : "\(ask.secrets.count) secrets").font(.system(size: 11)).foregroundStyle(.secondary)
                    if let database {
                        Text("in \(database)").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button("Reject", action: reject).controlSize(.small)
            Button("Review…", action: review).controlSize(.small)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.request.\(row.record.shortID)")
    }
}

/// Under the standing permissions: the permissions made from requests, under the Mac they are for, each with Revoke. A
/// one-use approval not used yet is rejected; a grant is revoked as any grant.
struct MadeFromRequestsList: View {
    @ObservedObject var access: AgentAccess
    @ObservedObject var session: VaultSession

    /// What one Mac was allowed.
    struct Group: Identifiable {
        let mac: String
        let name: String
        var once: [AgentAccess.RequestRow] = []
        var grants: [(database: String, grant: AgentGrant)] = []
        var id: String { mac }
    }

    var body: some View {
        let groups = Self.groups(once: access.oneUseApprovals, grants: access.grantsFromRequests, names: macNames, thisMac: access.broker.mac)
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Allowed from requests").font(.system(size: 13, weight: .semibold)).padding(.top, 6)
                ForEach(groups) { group in
                    Text("For \(group.name)").font(.system(size: 12, weight: .medium)).padding(.top, 2)
                    ForEach(group.once) { row in
                        OneUseRow(row: row) { Task { await access.revokeOneUse(row) } }
                        PaneRule()
                    }
                    ForEach(group.grants, id: \.grant.id) { entry in
                        GrantFromRequestRow(grant: entry.grant) { access.revoke(entry.grant, in: entry.database) }
                        PaneRule()
                    }
                }
            }
        }
    }

    /// Each Mac's name, by its identifier, from the records in the open databases. A Mac no record names is "another Mac".
    private var macNames: [String: String] {
        var names: [String: String] = [:]
        for path in session.agentOpenDatabases {
            for record in AgentWaitingRequests(customData: session.agentCustomData(in: path) ?? [:]).all {
                names[record.ask.mac] = record.ask.macName
            }
        }
        return names
    }

    static func groups(
        once: [AgentAccess.RequestRow], grants: [AgentAccess.StandingGroup], names: [String: String], thisMac: String
    ) -> [Group] {
        func name(_ mac: String) -> String { mac == thisMac ? "this Mac" : names[mac] ?? "another Mac" }
        var byMac: [String: Group] = [:]
        var order: [String] = []
        func add(_ mac: String, _ change: (inout Group) -> Void) {
            if byMac[mac] == nil {
                byMac[mac] = Group(mac: mac, name: name(mac))
                order.append(mac)
            }
            change(&byMac[mac]!)
        }
        for row in once { add(row.record.ask.mac) { $0.once.append(row) } }
        for group in grants {
            for grant in group.grants { add(grant.mac) { $0.grants.append((group.database, grant)) } }
        }
        return order.compactMap { byMac[$0] }
    }
}

private struct OneUseRow: View {
    let row: AgentAccess.RequestRow
    let revoke: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.record.ask.agentName).font(.system(size: 12, weight: .medium))
                    Text(AgentAccess.oneUseText(row.record)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(row.record.ask.program.display).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(AgentAccess.tilde(row.record.ask.project)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Revoke", action: revoke).controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct GrantFromRequestRow: View {
    let grant: AgentGrant
    let revoke: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(grant.agentName).font(.system(size: 12, weight: .medium))
                    Text(AgentAccess.endText(grant)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(grant.labels.joined(separator: ", ")).font(.system(size: 12)).lineLimit(2)
                if let program = grant.program {
                    Text(program.display).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(AgentAccess.tilde(grant.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Revoke", action: revoke).controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
