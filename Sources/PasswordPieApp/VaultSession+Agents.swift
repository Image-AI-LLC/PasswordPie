#if PP_DIRECT
import Combine
import Foundation
import PasswordPieAgent
import PasswordPieCore

/// The open database as agents see it (docs/AGENTS.md): only what the owner shared, from the agents database while its
/// switch "Agents may use this database" is on, and never anything in the Recycle Bin. Sharing and the switch are kept in
/// that database's own custom data, so they move with the file, are under the master key, and cannot be widened by
/// writing the app's preferences.
extension VaultSession: AgentVault {
    static let agentDatabaseKey = "agentDatabasePath"
    static let agentKeepUnlockedKey = "agentKeepUnlocked"
    /// Set once this Mac has decided which switches the version with the switch turns on (docs/ONE_COPY.md, "Default
    /// and migration").
    static let agentSwitchMigratedKey = "agentSwitchMigrated"

    /// Whether the switch of the database at `path` was on when this Mac last had it open. Written on every open and
    /// every turn, removed with the database; never read to serve anything.
    /// One preference, path to whether its switch was on when last open; only paths in the database list are kept.
    static let agentHintsKey = "agentEnabledHints"

    /// What the hint preference holds for `path`. Never read to serve agents.
    func agentHint(_ path: String) -> Bool? { Self.storedAgentHints[path] }

    static var storedAgentHints: [String: Bool] {
        (UserDefaults.standard.dictionary(forKey: agentHintsKey) ?? [:]).compactMapValues { $0 as? Bool }
    }

    /// Drops the hint of a database that leaves the list.
    func forgetAgentHint(_ path: String) {
        var hints = Self.storedAgentHints
        guard hints.removeValue(forKey: path) != nil else { return }
        Self.storeAgentHints(hints)
    }

    private static func storeAgentHints(_ hints: [String: Bool]) {
        if hints.isEmpty {
            UserDefaults.standard.removeObject(forKey: agentHintsKey)
        } else {
            UserDefaults.standard.set(hints, forKey: agentHintsKey)
        }
    }

    // MARK: The agents database

    /// The database that serves agents (Preferences > Agents > Agents database): the one chosen on this Mac while it is in
    /// the list, else the current database. See "Two databases at once, and a Mac nobody sits at" in docs/UX.md.
    var agentDatabasePath: String {
        if let chosen = agentDatabaseChoice, databasePaths.contains(chosen) { return chosen }
        return databaseURL.path
    }

    /// Chooses the agents database. The current database is kept as no choice, so it follows a switch as it always did.
    func chooseAgentDatabase(_ path: String) {
        let choice: String? = path == databaseURL.path || !databasePaths.contains(path) ? nil : path
        agentDatabaseChoice = choice
        if let choice {
            UserDefaults.standard.set(choice, forKey: Self.agentDatabaseKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.agentDatabaseKey)
        }
    }

    func setKeepAgentDatabaseUnlocked(_ on: Bool) {
        agentKeepUnlocked = on
        UserDefaults.standard.set(on, forKey: Self.agentKeepUnlockedKey)
    }

    /// "Keep unlocked while this Mac is awake" is in force: the setting is on, agent access is on, the agents database
    /// is the only thing open (no other database, no Chrome passwords) and agents may use it. Read by auto-lock at each
    /// event, so with a personal database open too the usual locking applies to both.
    var keepsAgentDatabaseUnlocked: Bool {
        agentKeepUnlocked && agentAccessOn && !locked && !unlocking
            && openedFiles.count == 1 && openedFiles[0].url.path == agentDatabasePath && liveEntries.isEmpty
            && agentsMayUse(agentDatabasePath)
    }

    /// PasswordPie is unlocked, but the agents database is not open: another database of the list that did not open
    /// with this unlock. Preferences > Agents offers its password field.
    var agentDatabaseNeedsUnlock: Bool {
        !locked && !unlocking && !openingOthers && openAgentFile == nil
    }

    /// Fires when anything `agentVaultLocked`, `agentDatabasePath`, `agentDatabaseNeedsUnlock` or a database's switch
    /// depends on is about to change. `AgentAccess.agentStateChanged()` reads them after it.
    var agentStateChanges: AnyPublisher<Void, Never> {
        Publishers.Merge(
            Publishers.Merge6(
                $locked.map { _ in () }, $unlocking.map { _ in () }, $openDatabasePaths.map { _ in () },
                $openingOthers.map { _ in () }, $agentDatabaseChoice.map { _ in () }, $databasePaths.map { _ in () }
            ),
            $agentSwitches.map { _ in () }
        ).eraseToAnyPublisher()
    }

    /// The agents database, open, whether or not agents may use it.
    private var openAgentFile: OpenedFile? {
        let path = agentDatabasePath
        return openedFiles.first { $0.url.path == path }
    }

    /// The agents database, while it is open and its switch is on. No other open database is offered to agents.
    private var agentFile: OpenedFile? {
        guard let file = openAgentFile, agentsMayUse(file.url.path) else { return nil }
        return file
    }

    /// About being open, not about the switch: an open agents database whose switch is off is not locked, so nothing waits
    /// for it and no lock screen is raised for it; agents simply find nothing there.
    var agentVaultLocked: Bool { locked || unlocking || openAgentFile == nil }

    // MARK: Agents may use this database

    /// The database at `path` is open and its switch "Agents may use this database" is on (docs/ONE_COPY.md, "The
    /// switch"). Only the file says so: no preference does.
    func agentsMayUse(_ path: String) -> Bool {
        guard !locked, !agentSwitchesTurningOff.contains(path),
              let file = openedFiles.first(where: { $0.url.path == path }) else { return false }
        return AgentDatabaseAccess(customData: file.vault.customData).enabled
    }

    /// The switch of `path` holds a record this version cannot read: it counts as off and is not turned here.
    func agentSwitchUnreadable(_ path: String) -> Bool {
        openedFiles.first { $0.url.path == path }.map { AgentDatabaseAccess(customData: $0.vault.customData).unreadable } ?? false
    }

    /// Turns the switch of the open database at `path`, in one write of that file. Turning it off also removes every
    /// standing permission the file holds, of every Mac, in the same write, recorded as revoked: nothing in it is reachable
    /// any more, so nothing is let through when it is turned on again without the owner being asked. Off counts for
    /// agents at once, before the write lands. `done` gets true when the file holds the setting.
    func setAgentsMayUse(_ path: String, _ on: Bool, then done: @escaping (Bool) -> Void = { _ in }) {
        guard !locked, openedFiles.contains(where: { $0.url.path == path }), !agentSwitchUnreadable(path) else { return done(false) }
        let now = Date()
        if !on {
            agentSwitchesTurningOff.insert(path)
            publishAgentSwitches()
        }
        var already = false
        changeDatabase(at: path, { vault in
            var access = AgentDatabaseAccess(customData: vault.customData)
            guard !access.unreadable else { return false }
            var grants = AgentGrants(customData: vault.customData)
            if access.hasRecord, access.enabled == on, on || grants.isEmpty {
                already = true
                return false
            }
            let wasOn = access.enabled
            access.set(on, at: now)
            access.write(into: &vault.customData)
            // Off ends every grant; turning on from off also drops any that arrived while it was off (a copy merged in).
            if !on || !wasOn {
                grants.removeAll { _ in true }
                grants.write(into: &vault.customData)
            }
            return true
        }, then: { [weak self] written in
            self?.agentSwitchesTurningOff.remove(path)
            self?.publishAgentSwitches()
            done(written || already)
        })
    }

    /// Publishes each open database's switch and writes the hints: each open database's entry set, the entry of every
    /// path that is no longer in the list dropped, a listed database that is not open keeping its own. Written only when
    /// it changes. Called wherever the open set is published.
    func publishAgentSwitches() {
        var switches: [String: Bool] = [:]
        let listed = Set(databasePaths)
        let stored = UserDefaults.standard.dictionary(forKey: Self.agentHintsKey)
        var hints = Self.storedAgentHints.filter { listed.contains($0.key) }
        for file in openedFiles {
            let path = file.url.path
            let on = AgentDatabaseAccess(customData: file.vault.customData).enabled
            if listed.contains(path) { hints[path] = on }
            switches[path] = on && !agentSwitchesTurningOff.contains(path)
        }
        if stored.map({ NSDictionary(dictionary: $0) != NSDictionary(dictionary: hints) }) ?? !hints.isEmpty {
            Self.storeAgentHints(hints)
        }
        if switches != agentSwitches { agentSwitches = switches }
        scheduleAgentSwitchWork()
    }

    // MARK: The migration, once per Mac

    /// The databases that served agents before the switch keep doing so (docs/ONE_COPY.md, "Default and migration"). Runs
    /// once per Mac, the first time today's agents database is open. After it, an open database with no record that holds
    /// agent data of its own gets an explicit off record, so a rewritten preference cannot have the migration turn it on
    /// later. Decided after the current change is published (an unlock counts as one only once it has finished), so it
    /// never writes from inside another write; one failed attempt per unlock.
    private func scheduleAgentSwitchWork() {
        guard !agentSwitchMigrating, agentSwitchMigrationFailed != catalogGeneration else { return }
        if UserDefaults.standard.bool(forKey: Self.agentSwitchMigratedKey) {
            let now = Date()
            guard openedFiles.contains(where: { Self.needsOffRecord($0.vault.customData, now: now) }) else { return }
        } else {
            guard openAgentFile != nil else { return }
        }
        agentSwitchMigrating = true
        Task { @MainActor [weak self] in self?.migrateAgentSwitches() }
    }

    /// No record, and agent data of its own: sharing, a standing permission or a waiting save.
    private static func needsOffRecord(_ customData: [String: String], now: Date) -> Bool {
        !AgentDatabaseAccess(customData: customData).hasRecord && holdsAgentData(customData, saves: true, now: now)
    }

    /// Something of agents' own in this file: anything shared now, or a standing permission; and for the agents database
    /// a waiting save too.
    private static func holdsAgentData(_ customData: [String: String], saves: Bool, now: Date) -> Bool {
        !AgentSharing(customData: customData).isEmpty || !AgentGrants(customData: customData).isEmpty
            || (saves && !AgentProposals(customData: customData).pending(now: now).isEmpty)
    }

    private func migrateAgentSwitches() {
        let generation = catalogGeneration
        let now = Date()
        let migrated = UserDefaults.standard.bool(forKey: Self.agentSwitchMigratedKey)
        if migrated {
            // After this Mac's migration: only explicit off records, never on.
            let decisions: [(path: String, on: Bool)] = locked ? [] : openedFiles
                .filter { Self.needsOffRecord($0.vault.customData, now: now) }
                .map { ($0.url.path, false) }
            return writeAgentSwitchDecisions(decisions, now: now) { [weak self] decided in
                self?.agentSwitchMigrating = false
                if !decided { self?.agentSwitchMigrationFailed = generation }
            }
        }
        guard !locked, let agents = openAgentFile else {
            agentSwitchMigrating = false
            return
        }
        var decisions: [(path: String, on: Bool)] = []
        // Today's agents database: on only where agents were in use. A Mac where they never were turns nothing on.
        if !AgentDatabaseAccess(customData: agents.vault.customData).hasRecord,
           agentAccessOn || Self.holdsAgentData(agents.vault.customData, saves: true, now: now) {
            decisions.append((agents.url.path, true))
        }
        // Every other open database that holds agent data of its own: explicitly off, so its old ticks never come back
        // because a preference was rewritten.
        for file in openedFiles where file.url.path != agents.url.path {
            if !AgentDatabaseAccess(customData: file.vault.customData).hasRecord, Self.holdsAgentData(file.vault.customData, saves: false, now: now) {
                decisions.append((file.url.path, false))
            }
        }
        writeAgentSwitchDecisions(decisions, now: now) { [weak self] decided in
            guard let self else { return }
            self.agentSwitchMigrating = false
            if decided {
                UserDefaults.standard.set(true, forKey: Self.agentSwitchMigratedKey)
            } else {
                self.agentSwitchMigrationFailed = generation
            }
        }
    }

    /// Writes each decision into a database that still has no record; `finish` gets true once every file holds a record
    /// (this one, or one that arrived meanwhile), at once when there is nothing to write.
    private func writeAgentSwitchDecisions(_ decisions: [(path: String, on: Bool)], now: Date, finish: @escaping (Bool) -> Void) {
        guard !decisions.isEmpty else { return finish(true) }
        var left = decisions.count
        var decided = true
        for decision in decisions {
            changeDatabase(at: decision.path, { vault in
                var access = AgentDatabaseAccess(customData: vault.customData)
                // A record that came meanwhile (a copy merged in) is the owner's decision: left as it is.
                guard !access.hasRecord else { return false }
                access.set(decision.on, at: now)
                access.write(into: &vault.customData)
                return true
            }, then: { [weak self] written in
                guard let self else { return }
                let holds = self.openedFiles.first { $0.url.path == decision.path }.map {
                    AgentDatabaseAccess(customData: $0.vault.customData).hasRecord
                } ?? false
                if !written, !holds { decided = false }
                left -= 1
                if left == 0 { finish(decided) }
            })
        }
    }

    func agentSharedItems() -> [AgentItem] {
        guard !agentVaultLocked, let file = agentFile else { return [] }
        let sharing = AgentSharing(customData: file.vault.customData)
        guard !sharing.isEmpty else { return [] }
        let shared = file.vault.entries.filter(sharing.covers)
        let attachments = file.vault.attachmentNames(of: Set(shared.map(\.id)))
        return shared.map { entry in
            AgentItem(
                id: entry.id,
                database: file.url.path,
                folder: entry.groupPath,
                title: entry.title,
                fields: Self.agentFieldNames(entry),
                attachments: attachments[entry.id] ?? []
            )
        }
    }

    func agentSecret(_ item: AgentItem, field: AgentField) -> Data? {
        // Shared still, and in this database still: sharing may have changed since the request was resolved.
        guard !agentVaultLocked, let file = agentFile, file.url.path == item.database,
              let entry = file.vault.entries.first(where: { $0.id == item.id }),
              AgentSharing(customData: file.vault.customData).covers(entry) else { return nil }
        switch field {
        case .attachment(let name):
            return file.vault.attachment(named: name, of: entry.id)
        case .otp:
            return nil
        default:
            guard let key = field.keePassKey else { return nil }
            if case .custom = field, !Self.agentFieldNames(entry).contains(key) { return nil }
            return Data(entry.value(for: key).utf8)
        }
    }

    /// A shared item's entry in the agents database, for a login. Nil when it is no longer there or no
    /// longer shared.
    func agentEntry(_ item: AgentItem) -> VaultEntry? {
        guard !agentVaultLocked, let file = agentFile, file.url.path == item.database,
              let entry = file.vault.entries.first(where: { $0.id == item.id && !$0.trashed }),
              AgentSharing(customData: file.vault.customData).covers(entry) else { return nil }
        return entry
    }

    /// The id the list (and the browser bridge) knows a shared item by. It differs from the stored one only when two open
    /// files share a UUID.
    func agentListID(_ item: AgentItem) -> UUID? {
        guard agentEntry(item) != nil else { return nil }
        return listOrigins.first { $0.value == item.id && listPaths[$0.key] == item.database }?.key
            ?? (listPaths[item.id] == item.database ? item.id : nil)
    }

    /// The custom fields an agent may name: what the details view shows as fields, without PasswordPie's own bookkeeping.
    static func agentFieldNames(_ entry: VaultEntry) -> [String] {
        // The two-step secret, in any of the ways KeePass apps keep it, is not a field agents get.
        let standard: Set<String> = ["title", "username", "password", "url", "notes", "otp", "totp seed", "totp settings"]
        return entry.fields.filter { field in
            !standard.contains(field.key.lowercased()) && !field.key.lowercased().hasPrefix("timeotp")
                && !EntryMerge.isReservedKey(field.key) && !field.value.isEmpty
        }.map(\.key)
    }

    // MARK: Sharing, for the owner's UI

    /// What is shared in the agents database.
    var agentSharing: AgentSharing {
        AgentSharing(customData: agentFile?.vault.customData ?? [:])
    }

    /// The stored entry behind a row of the list, when it is in the agents database and agents may use it.
    private func agentStoredID(_ listID: UUID) -> UUID? {
        guard let path = listPaths[listID], path == agentDatabasePath, agentFile != nil, storedEntry(listID) != nil else { return nil }
        return listOrigins[listID] ?? listID
    }

    /// Only items saved in the agents database can be shared, while its switch is on (not a Chrome login, not another
    /// database's).
    func canShareWithAgents(_ listID: UUID) -> Bool { agentStoredID(listID) != nil }

    /// Shared on its own or through its folder.
    func isSharedWithAgents(_ listID: UUID) -> Bool {
        guard let id = agentStoredID(listID), let entry = agentFile?.vault.entries.first(where: { $0.id == id }) else { return false }
        return agentSharing.covers(entry)
    }

    /// The shared folder an item is in, when that is why it is shared.
    func agentSharedFolder(of listID: UUID) -> [String]? {
        guard let id = agentStoredID(listID), let entry = agentFile?.vault.entries.first(where: { $0.id == id }) else { return nil }
        return agentSharing.folderCovering(entry.groupPath)
    }

    func setSharedWithAgents(_ listID: UUID, _ shared: Bool, then done: @escaping (Bool) -> Void = { _ in }) {
        guard let id = agentStoredID(listID) else { return done(false) }
        changeAgentSharing({ $0.set(item: id, shared: shared) }, then: done)
    }

    func setFolderSharedWithAgents(_ path: [String], _ shared: Bool, then done: @escaping (Bool) -> Void = { _ in }) {
        changeAgentSharing({ $0.set(folder: path, shared: shared) }, then: done)
    }

    /// Every folder of the agents database, outside the Recycle Bin, parents before children.
    var agentFolders: [[String]] {
        var folders = Set<[String]>()
        for entry in agentFile?.vault.entries ?? [] where !entry.trashed {
            for depth in stride(from: 1, through: entry.groupPath.count, by: 1) { folders.insert(Array(entry.groupPath.prefix(depth))) }
        }
        return folders.sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// The items shared one by one, by their list id, for the Agents pane.
    var agentSharedEntries: [VaultEntry] {
        let sharing = agentSharing
        return entries.filter { entry in
            guard let id = agentStoredID(entry.id) else { return false }
            return sharing.items.contains(id)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Unsharing an item or a folder also ends every standing permission that names an item no longer shared, in the
    /// same write.
    private func changeAgentSharing(_ change: @escaping (inout AgentSharing) -> Void, then done: @escaping (Bool) -> Void) {
        guard agentFile != nil else { return done(false) }
        changeDatabase(at: agentDatabasePath, { vault in
            guard AgentDatabaseAccess(customData: vault.customData).enabled else { return false }
            var sharing = AgentSharing(customData: vault.customData)
            let before = sharing
            change(&sharing)
            guard sharing != before else { return false }
            sharing.write(into: &vault.customData)
            let shared = Set(vault.entries.filter(sharing.covers).map(\.id))
            var grants = AgentGrants(customData: vault.customData)
            grants.removeAll { grant in grant.secrets.contains { !shared.contains($0.item) } }
            grants.write(into: &vault.customData)
            return true
        }, then: done)
    }

    // MARK: Saves agents proposed

    /// The agents database's custom data, where the proposals are kept, or nil while it is not open or its switch is off.
    var agentCustomData: [String: String]? {
        guard !agentVaultLocked, let file = agentFile else { return nil }
        return file.vault.customData
    }

    /// What saving `proposal` would do now in the agents database, for the Agents pane.
    func agentSavePreview(_ proposal: AgentProposal) -> Result<AgentSaveChange, AgentSaveApply.Problem>? {
        guard !agentVaultLocked, let file = agentFile else { return nil }
        return AgentSaveApply.preview(proposal, in: file.vault)
    }

    /// `proposal` with the place its item has now, for the Agents pane: where Save would write.
    func agentSavePlaced(_ proposal: AgentProposal) -> AgentProposal {
        guard !agentVaultLocked, let file = agentFile else { return proposal }
        return AgentSaveApply.placed(proposal, in: file.vault)
    }

    // MARK: Standing permissions

    /// The standing permissions kept in the agents database, or nil while it is not open or its switch is off. See "Standing
    /// permissions" in docs/AGENTS.md: kept in its custom data, so writing the app's preferences cannot add one.
    var agentGrants: AgentGrants? {
        guard !agentVaultLocked, let file = agentFile else { return nil }
        return AgentGrants(customData: file.vault.customData)
    }

    /// Changes the standing permissions in the agents database and writes the file.
    func changeAgentGrants(_ edit: @escaping (inout AgentGrants) -> Void, then done: @escaping (Bool) -> Void = { _ in }) {
        changeDatabase(at: agentDatabasePath, { vault in
            let before = AgentGrants(customData: vault.customData)
            var grants = before
            edit(&grants)
            guard grants != before else { return false }
            grants.write(into: &vault.customData)
            return true
        }, then: done)
    }
}
#endif
