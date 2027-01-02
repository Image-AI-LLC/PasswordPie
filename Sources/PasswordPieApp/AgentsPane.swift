#if PP_DIRECT
import AppKit
import PasswordPieAgent
import PasswordPieCore
import SwiftUI

/// Preferences > Agents: the switch, the command-line tool, what is shared, standing permissions, and Activity. See
/// "Agents use a secret without seeing it" in docs/UX.md.
struct AgentsPane: View {
    @ObservedObject var access: AgentAccess
    @ObservedObject var session: VaultSession
    @State private var filter = ""
    @State private var confirmingRejectAll = false
    @State private var confirmingRevokeAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            group("Agent access") { accessSection }
            group("Notifications") { notificationsSection }
            group("Databases") { databaseSection }
            group("Saves waiting for you") { savesSection }
            group("Requests from other Macs") { requestsSection }
            group("Command-line tool") { toolSection }
            group("MCP server") { mcpSection }
            group("Shared with agents") { sharingSection }
            group("Standing permissions") { standingSection }
            group("Activity") { activitySection }
        }
        .onAppear {
            access.refreshStanding()
            // Opening the list announces what it shows: the dot and the panel's row go.
            access.refreshRequests(force: true)
            access.announceRequests()
            Task { await access.inbox.refreshNotificationAuthorization() }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneGroupLabel(title).padding(.bottom, 6)
            PaneRule().padding(.bottom, 12)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var note: Font { .system(size: 11) }

    // MARK: Switch

    private var accessSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Allow agents to ask for secrets", isOn: Binding(get: { access.enabled }, set: { access.setEnabled($0) }))
                .accessibilityIdentifier("agents.enabled")
            Text("AI agents on this Mac (Claude Code, Codex, Cursor) can run a command with a secret you share with them, after you approve it with Touch ID. The value goes to the command, not into the agent's conversation.")
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem = access.problem {
                Text(problem).font(note).foregroundStyle(.red)
            }
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        AgentNotificationSettingsRow(access: access, inbox: access.inbox)
    }

    // MARK: Databases

    /// Each database of the list with its switch "Agents may use", where new items agents save go, and "Keep unlocked
    /// while this Mac is awake". See "Two databases at once, and a Mac nobody sits at" in docs/UX.md.
    private var databaseSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(session.databasePaths, id: \.self) { path in
                databaseRow(path)
            }
            if session.agentDatabaseNeedsUnlock, let waiting = session.agentWaitingLine {
                Text(waiting).font(note).fixedSize(horizontal: false, vertical: true)
            }
            Text(Self.mayUseNote)
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            saveDatabasePicker.padding(.top, 4)
            Toggle("Keep unlocked while this Mac is awake", isOn: Binding(
                get: { session.agentKeepUnlocked },
                set: { session.setKeepAgentDatabaseUnlocked($0) }
            ))
            .padding(.top, 4)
            .accessibilityIdentifier("agents.keepUnlocked")
            Text(Self.keepUnlockedNote)
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // About the whole Mac, not this database: in the text's own colour, shown whether the switch is on or off.
            Text(Self.keepUnlockedWarning)
                .font(note).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agents.keepUnlocked.warning")
            if session.agentKeepUnlocked, !session.locked, !session.keepsAgentDatabaseUnlocked {
                Text("Not in force now: it applies only while agent access is on and one database is the only one open, agents may use it, and no Chrome passwords are shown.")
                    .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Ask on my other Macs when nobody answers here", isOn: Binding(
                get: { access.askOtherMacs },
                set: { access.setAskOtherMacs($0) }
            ))
            .padding(.top, 4)
            .accessibilityIdentifier("agents.askOtherMacs")
            Text(Self.askOtherMacsNote)
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One database: its switch, whether it is open, and, for one agents may use that did not open, its password field.
    @ViewBuilder
    private func databaseRow(_ path: String) -> some View {
        let name = URL(fileURLWithPath: path).lastPathComponent
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Toggle("Agents may use “\(title(path))”", isOn: Binding(
                    get: { session.agentsMayUse(path) },
                    set: { session.setAgentsMayUse(path, $0) }
                ))
                .disabled(!session.openDatabasePaths.contains(path) || session.agentSwitchUnreadable(path))
                .accessibilityIdentifier("agents.mayUse.\(name)")
                Text(databaseState(path)).font(note).foregroundStyle(.secondary)
            }
            if session.agentSwitchUnreadable(path) {
                Text("A newer version of PasswordPie set this. This version counts it as off and leaves it as it is.")
                    .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if session.agentDatabaseNeedsUnlock, session.agentLockedDatabasePaths.contains(path) {
                // A new field per database: a password typed for one never goes to another.
                DatabaseUnlockField(session: session, path: path, startOpen: true).id(path)
            }
        }
    }

    /// Where a new item an agent saves goes, among the databases whose switch is on.
    @ViewBuilder
    private var saveDatabasePicker: some View {
        let open = session.agentOpenDatabases
        let chosen = session.agentDatabasePath
        HStack(spacing: 10) {
            if open.count > 1 || (open.count == 1 && open[0] != chosen) {
                PaneMenu(title: "New items agents save go to", value: title(chosen)) {
                    Picker("New items agents save go to", selection: Binding(get: { session.agentDatabasePath }, set: { session.chooseAgentDatabase($0) })) {
                        ForEach(open, id: \.self) { option in
                            Text(title(option) + (option == session.databaseURL.path ? " (current)" : "")).tag(option)
                        }
                    }
                    .labelsHidden().pickerStyle(.inline)
                }
                .accessibilityIdentifier("agents.saveDatabase")
            } else {
                Text("New items agents save go to").font(.system(size: 12))
                Text(title(chosen)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("agents.saveDatabase")
            }
        }
        if !open.contains(chosen) {
            Text("Agents cannot save a new item while “\(title(chosen))” is not open or agents may not use it.")
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The database's name as the list shows it.
    private func title(_ path: String) -> String {
        session.databasePaths.firstIndex(of: path).map { session.databaseMenuTitles[$0] } ?? URL(fileURLWithPath: path).lastPathComponent
    }

    /// What "Ask on my other Macs when nobody answers here" is for, and what it does not do (docs/WAITING_REQUESTS.md,
    /// "What it is for").
    static let askOtherMacsNote = "For a job that runs again from the same project folder on a Mac nobody sits at. When nobody answers an agent's window here in 2 minutes, the request is written into the database, and you can allow it in Preferences > Agents on another Mac: the job's next run passes. A job that has exited is not started again, and one that starts in a new folder (a fresh git worktree) asks again. The approval arrives only after the database file has travelled to that Mac and back through your sync tool. A setting of this Mac."

    static let mayUseNote = "Agents reach only what is shared in a database whose switch is on. Off, agents reach nothing in it, whatever is shared there, and turning it off also ends the standing permissions kept in it. The setting is kept in the database, so it is the same on every Mac that uses the file. A switch can be turned only while its database is open."

    /// Nothing is open to agents: the sections below say so instead of offering controls that would do nothing.
    private var noneOpen: Bool { session.agentOpenDatabases.isEmpty }

    private var noneOpenText: some View {
        Text(session.locked
             ? "Unlock PasswordPie to see this. It is kept in the databases."
             : "No open database may be used by agents. Turn on Agents may use under Databases first.")
            .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    static let keepUnlockedNote = "On this Mac the lock no longer protects the open database: what you share and the standing permissions you give are the whole protection. Being idle does not lock it; the Mac sleeping, logging out or restarting, the screen locking, switching users and Lock still do. A setting of this Mac, not of the file."

    /// What the setting needs from the Mac, and what that costs beyond the open database.
    static let keepUnlockedWarning = "For agents to work with nobody there, this Mac has to stay logged in, with no screen lock. Anyone who reaches this Mac then reaches everything on it, not only the open database: its files, its keychain, its browsers and its keys. Turn it on only on a Mac that holds nothing but what agents need."

    private func databaseState(_ path: String) -> String {
        if session.locked { return "Locked" }
        if session.openDatabasePaths.contains(path) { return "Open" }
        return session.openingOthers ? "Opening…" : "Not open"
    }

    // MARK: Saves waiting

    /// The saves agents made that wait for the owner. See "Agents save a new secret" in docs/UX.md.
    @ViewBuilder
    private var savesSection: some View {
        if noneOpen {
            noneOpenText
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.savesExplained)
                    .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if access.waitingSaves.isEmpty {
                    Text("None.").font(note).foregroundStyle(.secondary)
                }
                ForEach(access.waitingSaves) { proposal in
                    let database = access.database(of: proposal)
                    WaitingSaveRow(
                        proposal: database.map { session.agentSavePlaced(proposal, in: $0) } ?? proposal,
                        preview: database.flatMap { session.agentSavePreview(proposal, in: $0) },
                        mac: access.macText(proposal),
                        database: session.agentOpenDatabases.count > 1 ? database.map(title) : nil,
                        problem: access.saveProblems[proposal.id],
                        save: { Task { await access.saveProposal(proposal) } },
                        reject: { Task { await access.rejectProposal(proposal) } }
                    )
                    PaneRule()
                }
                if access.waitingSaves.count >= 2 {
                    Button("Reject All") { confirmingRejectAll = true }
                        .accessibilityIdentifier("agents.saves.rejectAll")
                        .confirmationDialog(
                            AgentAccess.rejectAllQuestion(access.waitingSaves.count), isPresented: $confirmingRejectAll, titleVisibility: .visible
                        ) {
                            Button("Reject All", role: .destructive) { Task { await access.rejectAllProposals() } }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(AgentAccess.rejectAllWarning)
                        }
                }
                if let problem = access.rejectAllProblem {
                    Text(problem).font(note).foregroundStyle(.secondary)
                }
            }
        }
    }

    static let savesExplained = "An agent that makes a key can hand it to PasswordPie with passwordpie save, and you answer in its window. A save waits here when you chose Decide Later, when nobody answered its window, or when it was made while this Mac keeps its database unlocked. Each shows where it would go; you never see the value. Save asks for Touch ID."

    // MARK: Requests from other Macs

    @ViewBuilder
    private var requestsSection: some View {
        if noneOpen {
            noneOpenText
        } else {
            OtherMacRequestsSection(access: access, session: session)
        }
    }

    // MARK: Command-line tool

    private var toolSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let tool = access.toolURL {
                Text(tool.path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(2)
            }
            HStack(spacing: 10) {
                Button(access.linkIsCurrent ? "Link Again" : "Create Link in \(AgentAccess.tilde(access.linkFolder.path))") { access.createLink() }
                    .disabled(access.toolURL == nil)
                if access.linkIsCurrent {
                    Text("passwordpie is linked.").font(note).foregroundStyle(.secondary)
                }
            }
            Text("Runs: \(access.linkCommand)")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let status = access.linkStatus {
                Text(status).font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Agents use it like this: passwordpie run --env TOKEN=pp://Agents/Cloudflare -- npm run deploy")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: MCP server

    private var mcpSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("For agents that use MCP tools: passwordpie_run, passwordpie_list, passwordpie_read, passwordpie_status, passwordpie_login and passwordpie_save. Same approvals as the command-line tool. Paste the line for your agent; PasswordPie does not change other apps' settings.")
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(access.mcpHosts) { host in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(host.name).font(.system(size: 12, weight: .medium))
                        Text(host.place).font(note).foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy") { AgentsPane.copy(host.text) }
                            .controlSize(.small)
                            .accessibilityIdentifier("agents.mcp.copy.\(host.name)")
                    }
                    Text(host.text)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Sharing

    /// What is shared, per database open to agents; a heading per database only when there is more than one.
    @ViewBuilder
    private var sharingSection: some View {
        if noneOpen {
            noneOpenText
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Agents see nothing until you share it, and every use still asks you. Tip: keep the keys and tokens agents need in a folder such as Agents or Developer, and share the folder.")
                    .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let databases = session.agentOpenDatabases
                ForEach(databases, id: \.self) { path in
                    if databases.count > 1 {
                        Text(title(path)).font(.system(size: 13, weight: .semibold)).padding(.top, 4)
                    }
                    sharing(in: path)
                }
            }
        }
    }

    @ViewBuilder
    private func sharing(in path: String) -> some View {
        let folders = session.agentFolders(in: path)
        if folders.isEmpty {
            Text("This database has no folders. Share items one by one from their details.").font(note).foregroundStyle(.secondary)
        } else {
            Text("Folders").font(.system(size: 12, weight: .medium))
            ForEach(folders, id: \.self) { folder in
                Toggle(isOn: Binding(
                    get: { session.agentSharing(in: path).isShared(folder: folder) },
                    set: { session.setFolderSharedWithAgents(folder, $0, in: path) }
                )) {
                    Text(folder.last ?? "")
                        .padding(.leading, CGFloat(folder.count - 1) * 14)
                }
                .toggleStyle(.checkbox)
                .help(folder.joined(separator: " / "))
            }
        }
        let items = session.agentSharedEntries(in: path)
        if !items.isEmpty {
            Text("Items shared on their own").font(.system(size: 12, weight: .medium)).padding(.top, 4)
            ForEach(items) { entry in
                HStack {
                    Text(entry.title)
                    if !entry.groupPath.isEmpty {
                        Text(entry.groupPath.joined(separator: " / ")).font(note).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Stop Sharing") { session.setSharedWithAgents(entry.id, false) }
                        .controlSize(.small)
                }
            }
        }
    }

    // MARK: Standing permissions

    @ViewBuilder
    private var standingSection: some View {
        if session.locked {
            Text("Unlock PasswordPie to see standing permissions. They are kept in the databases that hold the items.").font(note).foregroundStyle(.secondary)
        } else if noneOpen, !access.anyGrants {
            noneOpenText
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.standingNote)
                    .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !access.enabled, !access.standing.isEmpty {
                    Text("Agent access is off: these do nothing until it is on again.").font(note).foregroundStyle(.secondary)
                }
                if access.standingWaitsForPremium {
                    Text(Self.premiumEndedNote).font(note).foregroundStyle(.secondary)
                }
                if access.standing.isEmpty {
                    Text(access.anyGrants ? "None in force on this Mac. The database still holds some (ended, or made on another Mac)." : "None. Every use asks.")
                        .font(note).foregroundStyle(.secondary)
                }
                let groups = access.standingByDatabase
                ForEach(groups) { group in
                    // A heading per database only when more than one holds any.
                    if groups.count > 1 {
                        Text(title(group.database)).font(.system(size: 13, weight: .semibold)).padding(.top, 4)
                    }
                    ForEach(group.grants) { grant in
                        StandingRow(grant: grant) { access.revoke(grant, in: group.database) }
                        PaneRule()
                    }
                }
                MadeFromRequestsList(access: access, session: session)
                if access.anyGrants {
                    Button("Revoke All") { confirmingRevokeAll = true }
                        .accessibilityIdentifier("agents.revokeAll")
                        .confirmationDialog("Revoke all standing permissions?", isPresented: $confirmingRevokeAll) {
                            Button("Revoke All", role: .destructive) { access.revokeAll() }
                        } message: {
                            Text(access.revokeAllQuestion)
                        }
                }
                if let result = access.revokeAllResult {
                    Text(result).font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    static let standingNote = "Choose Allow for 7 days ▾ in an agent's approval window to stop it asking every time, for the same items, agent, project and program (a login: the same item, site and agent, in any project). Each is kept in the database that holds its items. This agent session is free; 8 hours and longer need Premium."

    static let premiumEndedNote = "Premium has ended on this Mac: the ones for 8 hours or longer do nothing until it is back."

    // MARK: Activity

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Filter by agent, project or item", text: $filter)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
            let records = access.activity(matching: filter)
            if records.isEmpty {
                Text(access.activity.isEmpty ? "No agent has asked for anything yet." : "Nothing matches.")
                    .font(note).foregroundStyle(.secondary)
            } else {
                ForEach(Array(records.prefix(100).enumerated()), id: \.offset) { _, record in
                    ActivityRow(record: record)
                    PaneRule()
                }
            }
            Text("Kept for 90 days in ~/Library/Application Support/PasswordPie/agent-activity.jsonl. It never holds a value.")
                .font(note).foregroundStyle(.secondary)
        }
    }
}

private struct WaitingSaveRow: View {
    let proposal: AgentProposal
    let preview: Result<AgentSaveChange, AgentSaveApply.Problem>?
    let mac: String
    /// The database that keeps it, named only when more than one is open to agents.
    let database: String?
    let problem: String?
    let save: () -> Void
    let reject: () -> Void

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM, HH:mm")
        return formatter
    }()

    /// "a new item", "changes it: …", or why it cannot be saved now.
    private var what: (text: String, savable: Bool) {
        switch preview {
        case .success(let change)?: return (VaultBroker.changeText(change), true)
        case .failure(let problem)?: return (problem.message, false)
        case nil: return ("", false)
        }
    }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(proposal.agentName).font(.system(size: 12, weight: .medium))
                    Text("\(Self.time.string(from: proposal.created)), \(mac)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(proposal.title).font(.system(size: 12))
                    if !proposal.folder.isEmpty {
                        Text("(\(proposal.folder.joined(separator: "/")))").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Text(proposal.fieldValue.label).font(.system(size: 12))
                }
                if let database {
                    Text("in \(database)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(what.text).font(.system(size: 11)).foregroundStyle(what.savable ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                if let reason = proposal.reason {
                    Text("“\(reason)”").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(AgentAccess.tilde(proposal.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let problem {
                    Text(problem).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button("Reject", action: reject).controlSize(.small)
            Button(action: save) { Label("Save", systemImage: "touchid") }
                .controlSize(.small)
                .disabled(!what.savable)
                .help("Confirm with Touch ID or your login password")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.save.\(proposal.id)")
    }
}

private struct StandingRow: View {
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
                    Text(program.display).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if grant.kind == .login {
                    // A login grant counts in every project: its site is what it is bound to.
                    Text(AgentAccess.loginScope(grant)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(AgentAccess.tilde(grant.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Button("Revoke", action: revoke).controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct ActivityRow: View {
    let record: AgentActivityRecord

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(Self.time.string(from: record.time)).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(record.agent).font(.system(size: 12, weight: .medium))
                Text(record.outcomeText).font(.system(size: 11)).foregroundStyle(record.outcome == .argumentSeen ? .orange : .secondary)
                if let via = record.via {
                    Text("via \(via)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(record.kind).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !record.items.isEmpty {
                Text(record.items.joined(separator: ", ")).font(.system(size: 12)).lineLimit(2)
            }
            if let command = record.command {
                Text(command).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text(AgentAccess.tilde(record.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .help(record.chain.map { "\($0.path) (\($0.signature))" }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }
}
#endif
