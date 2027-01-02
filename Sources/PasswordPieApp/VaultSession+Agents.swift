#if PP_DIRECT
import Combine
import Foundation
import PasswordPieAgent
import PasswordPieCore

/// The open databases as agents see them (docs/AGENTS.md, "Databases agents use, and a Mac nobody sits at"): only what the
/// owner shared, from every open database whose switch "Agents may use this database" is on, and never anything in the
/// Recycle Bin. Sharing and the switch are kept in each database's own custom data, so they move with the file, are under
/// the master key, and cannot be widened by writing the app's preferences.
extension VaultSession: AgentVault {
    /// Where the agent preferences below are kept: the app's own preferences. A test process keeps them in a suite of its
    /// own checkout instead, as every test process on a Mac shares one preferences domain and the hint is one preference
    /// each session rewrites.
    static let agentDefaults: UserDefaults = {
        #if DEBUG
        if ChromeSnapshotSource.inTestProcess {
            // FNV-1a over this file's path: stable across runs, different for each checkout.
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in #filePath.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
            if let suite = UserDefaults(suiteName: "PasswordPieTests.agents." + String(hash, radix: 16)) { return suite }
        }
        #endif
        return .standard
    }()

    static let agentDatabaseKey = "agentDatabasePath"
    static let agentKeepUnlockedKey = "agentKeepUnlocked"
    /// Set once this Mac has decided which switches the version with the switch turns on (docs/ONE_COPY.md, "Default
    /// and migration").
    static let agentSwitchMigratedKey = "agentSwitchMigrated"

    /// Whether the switch of the database at `path` was on when this Mac last had it open. Written on every open and
    /// every turn, removed with the database; read only to know whether a closed database is worth waiting for.
    /// One preference, path to whether its switch was on when last open; only paths in the database list are kept.
    static let agentHintsKey = "agentEnabledHints"

    /// What the hint preference holds for `path`. Read only by `agentLockedDatabasePaths`, never to serve agents.
    func agentHint(_ path: String) -> Bool? { Self.storedAgentHints[path] }

    static var storedAgentHints: [String: Bool] {
        (VaultSession.agentDefaults.dictionary(forKey: agentHintsKey) ?? [:]).compactMapValues { $0 as? Bool }
    }

    /// Drops the hint of a database that leaves the list.
    func forgetAgentHint(_ path: String) {
        var hints = Self.storedAgentHints
        guard hints.removeValue(forKey: path) != nil else { return }
        Self.storeAgentHints(hints)
    }

    private static func storeAgentHints(_ hints: [String: Bool]) {
        if hints.isEmpty {
            VaultSession.agentDefaults.removeObject(forKey: agentHintsKey)
        } else {
            VaultSession.agentDefaults.set(hints, forKey: agentHintsKey)
        }
    }

    // MARK: The default database for agent saves

    /// The default database for agent saves (Preferences > Agents > New items agents save go to): the one chosen on this
    /// Mac while it is in the list, else the current database. It decides only where a new item an agent saves is put.
    /// Before this Mac's migration, it is also the database the migration turns on. See "Two databases at once, and a Mac nobody sits at" in docs/UX.md.
    var agentDatabasePath: String {
        if let chosen = agentDatabaseChoice, databasePaths.contains(chosen) { return chosen }
        return databaseURL.path
    }

    /// Chooses the default database for agent saves. The current database is kept as no choice, so it follows a switch.
    func chooseAgentDatabase(_ path: String) {
        let choice: String? = path == databaseURL.path || !databasePaths.contains(path) ? nil : path
        agentDatabaseChoice = choice
        if let choice {
            VaultSession.agentDefaults.set(choice, forKey: Self.agentDatabaseKey)
        } else {
            VaultSession.agentDefaults.removeObject(forKey: Self.agentDatabaseKey)
        }
    }

    func setKeepAgentDatabaseUnlocked(_ on: Bool) {
        agentKeepUnlocked = on
        VaultSession.agentDefaults.set(on, forKey: Self.agentKeepUnlockedKey)
    }

    /// "Keep unlocked while this Mac is awake" is in force: the setting is on, agent access is on, exactly one database is
    /// open (no Chrome passwords either) and agents may use it. Read by auto-lock at each event, so with a second database
    /// open the usual locking applies to both.
    var keepsAgentDatabaseUnlocked: Bool {
        agentKeepUnlocked && agentAccessOn && !locked && !unlocking
            && openedFiles.count == 1 && liveEntries.isEmpty && agentsMayUse(openedFiles[0].url.path)
    }

    /// PasswordPie is unlocked, but a database that may serve agents (hinted) did not open with this unlock. Preferences >
    /// Agents offers the password field of each (`agentLockedDatabasePaths`).
    var agentDatabaseNeedsUnlock: Bool {
        !locked && !unlocking && !openingOthers && agentLockedDatabases > 0
    }

    /// Fires when anything `agentVaultLocked`, `agentOpenDatabases`, `agentLockedDatabases`, `agentDatabasePath`,
    /// `agentDatabaseNeedsUnlock` or a database's switch depends on is about to change. `AgentAccess.agentStateChanged()`
    /// reads them after it.
    var agentStateChanges: AnyPublisher<Void, Never> {
        Publishers.Merge(
            Publishers.Merge6(
                $locked.map { _ in () }, $unlocking.map { _ in () }, $openDatabasePaths.map { _ in () },
                $openingOthers.map { _ in () }, $agentDatabaseChoice.map { _ in () }, $databasePaths.map { _ in () }
            ),
            Publishers.Merge($agentSwitches.map { _ in () }, $entries.map { _ in () })
        ).eraseToAnyPublisher()
    }

    /// The default database for agent saves, open, whether or not agents may use it.
    private var openAgentFile: OpenedFile? {
        let path = agentDatabasePath
        return openedFiles.first { $0.url.path == path }
    }

    /// The default database for agent saves, while it is open and its switch is on: where a new item an agent saves goes.
    private var agentFile: OpenedFile? {
        guard let file = openAgentFile, agentsMayUse(file.url.path) else { return nil }
        return file
    }

    /// The open database at `path`, while agents may use it.
    private func agentFile(_ path: String) -> OpenedFile? {
        guard agentsMayUse(path) else { return nil }
        return openedFiles.first { $0.url.path == path }
    }

    /// Every open database whose switch is on, the current one first: what serves agents.
    private var agentFiles: [OpenedFile] {
        locked ? [] : openedFiles.filter { agentsMayUse($0.url.path) }
    }

    var agentOpenDatabases: [String] { agentFiles.map(\.url.path) }

    /// The databases of the list that may serve agents and are closed: hinted (their switch was on when this Mac last had
    /// them open) and not open now; while PasswordPie is locked, every hinted one. Until this Mac's migration has run, the
    /// default database for agent saves counts as hinted, as the one agents waited for before. A reason to wait and to
    /// offer a password field, never to serve.
    var agentLockedDatabasePaths: [String] {
        let open = Set(locked ? [] : openedFiles.map(\.url.path))
        let hints = Self.storedAgentHints
        let migrated = VaultSession.agentDefaults.bool(forKey: Self.agentSwitchMigratedKey)
        let fallback = migrated ? nil : agentDatabasePath
        return databasePaths.filter { path in (hints[path] == true || path == fallback) && !open.contains(path) }
    }

    var agentLockedDatabases: Int { agentLockedDatabasePaths.count }

    func agentDatabaseIsOpen(_ path: String) -> Bool {
        !locked && openedFiles.contains { $0.url.path == path }
    }

    /// Nothing is open to agents, and PasswordPie is locked (or unlocking) or a database that may serve agents is closed.
    /// PasswordPie unlocked with every switch off and nothing hinted is not locked: nothing waits and no lock screen shows.
    var agentVaultLocked: Bool {
        agentOpenDatabases.isEmpty && (locked || unlocking || agentLockedDatabases > 0)
    }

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
            // One-use approvals of requests from other Macs not used yet end with them.
            if !on || !wasOn {
                grants.removeAll { _ in true }
                grants.write(into: &vault.customData)
                Self.endOneUseApprovals(in: &vault.customData, now: now) { _ in true }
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
        let stored = VaultSession.agentDefaults.dictionary(forKey: Self.agentHintsKey)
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
        if VaultSession.agentDefaults.bool(forKey: Self.agentSwitchMigratedKey) {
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
        let migrated = VaultSession.agentDefaults.bool(forKey: Self.agentSwitchMigratedKey)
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
           (agentAccessExplicitlyEnabled ?? agentAccessOn) || Self.holdsAgentData(agents.vault.customData, saves: true, now: now) {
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
                VaultSession.agentDefaults.set(true, forKey: Self.agentSwitchMigratedKey)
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

    /// One crypto wallet in an open database, for Preferences > Agents > Crypto payments.
    struct AgentWalletItem: Identifiable {
        let id: UUID
        let database: String
        let entry: VaultEntry
        let wallet: CryptoWallet
        let databaseEnabled: Bool
        /// True when the wallet is explicitly hidden from agents (or its database's sharing record is unreadable).
        let hidden: Bool
        /// True when agents can see this wallet (database enabled and not hidden).
        var visible: Bool { databaseEnabled && !hidden }
        let quickSignReady: Bool
    }

    /// Every non-trashed crypto wallet across open databases, visible-and-active first.
    func agentWallets() -> [AgentWalletItem] {
        guard !locked else { return [] }
        var items: [AgentWalletItem] = []
        for entry in entries where !entry.trashed && CryptoWallet.isWallet(entry) {
            guard let wallet = try? CryptoWallet(entry: entry),
                  let path = listPaths[entry.id] else { continue }
            let dbEnabled = agentsMayUse(path)
            let hidden = isWalletHiddenFromAgents(entry.id)
            let quickSignReady = wallet.quickSign && !wallet.paused && (walletService?.quickSign?.available(
                address: wallet.address,
                keystore: entry.value(for: CryptoWallet.keystoreKey)
            ) == true)
            items.append(AgentWalletItem(
                id: entry.id,
                database: path,
                entry: entry,
                wallet: wallet,
                databaseEnabled: dbEnabled,
                hidden: hidden,
                quickSignReady: quickSignReady
            ))
        }
        return items.sorted { lhs, rhs in
            func rank(_ item: AgentWalletItem) -> Int {
                if item.visible && !item.wallet.paused { return 0 }
                if item.visible { return 1 }
                if item.databaseEnabled { return 2 }
                return 3
            }
            let lr = rank(lhs), rr = rank(rhs)
            if lr != rr { return lr < rr }
            return lhs.entry.title.localizedCaseInsensitiveCompare(rhs.entry.title) == .orderedAscending
        }
    }

    /// Deliberately separate from agentSharedItems: a wallet has no login, attachments or deliverable fields.
    /// Wallets in open agent-enabled databases are visible by default unless explicitly hidden.
    func sharedWalletItems() -> [AgentItem] {
        agentFiles.flatMap { file in
            let sharing = AgentSharing(customData: file.vault.customData)
            return file.vault.entries.filter(sharing.allowsWallet).map {
                AgentItem(id: $0.id, database: file.url.path, folder: $0.groupPath, title: $0.title, fields: [], attachments: [], isWallet: true)
            }
        }
    }

    func sharedWalletEntry(_ item: AgentItem) -> VaultEntry? {
        guard !locked, let file = agentFile(item.database) else { return nil }
        let live = file.vault.entries.filter { $0.id == item.id && !$0.trashed }
        guard live.count == 1, let entry = live.first, entry.title == item.title, entry.groupPath == item.folder,
              AgentSharing(customData: file.vault.customData).allowsWallet(entry) else { return nil }
        return entry
    }

    func agentSharedItems() -> [AgentItem] {
        agentFiles.flatMap { file -> [AgentItem] in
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
    }

    /// Non-trashed, non-wallet entries matching `site` across open agent-enabled databases (including items not
    /// explicitly marked Visible to Agents). Never includes wallets, the Recycle Bin, or databases whose switch is off.
    func agentItems(matchingSite site: String) -> [AgentItem] {
        guard BrowserSite(url: site) != nil else { return [] }
        return agentFiles.flatMap { file -> [AgentItem] in
            let matched = SiteSuggestions.entries(
                file.vault.entries.filter { !$0.trashed && !CryptoWallet.isWallet($0) },
                pageURL: site
            )
            guard !matched.isEmpty else { return [] }
            let attachments = file.vault.attachmentNames(of: Set(matched.map(\.id)))
            return matched.map { entry in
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
    }

    /// An entry in an open agent-enabled database, outside the Recycle Bin and not a wallet (whether or not it is
    /// explicitly listed). Used only after on-demand website domain lookup and owner approval.
    private func agentOpenEntry(_ item: AgentItem) -> (file: OpenedFile, entry: VaultEntry)? {
        guard !locked, !item.isWallet, let file = agentFile(item.database),
              let entry = file.vault.entries.first(where: { $0.id == item.id && !$0.trashed }),
              !CryptoWallet.isWallet(entry) else { return nil }
        return (file, entry)
    }

    func agentSiteSecret(_ item: AgentItem, field: AgentField) -> Data? {
        guard !field.isWalletMaterial, let found = agentOpenEntry(item) else { return nil }
        let (file, entry) = (found.file, found.entry)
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

    func agentUsername(_ item: AgentItem) -> String? {
        guard let username = agentOpenEntry(item)?.entry.username, !username.isEmpty else { return nil }
        return username
    }

    /// Entry in an open agent-enabled database for browser login (covers both listed items and on-demand domain matches).
    func agentSiteEntry(_ item: AgentItem) -> VaultEntry? {
        agentOpenEntry(item)?.entry
    }

    /// List ID for browser login (covers both listed items and on-demand domain matches).
    func agentSiteListID(_ item: AgentItem) -> UUID? {
        guard agentSiteEntry(item) != nil else { return nil }
        return listOrigins.first { $0.value == item.id && listPaths[$0.key] == item.database }?.key
            ?? (listPaths[item.id] == item.database ? item.id : nil)
    }

    /// The entry behind a shared item, read now from its own database: open, its switch on, the item still there, outside
    /// the Recycle Bin and still shared. The request may have been resolved minutes ago.
    private func agentSharedEntry(_ item: AgentItem) -> (file: OpenedFile, entry: VaultEntry)? {
        guard !locked, !item.isWallet, let file = agentFile(item.database),
              let entry = file.vault.entries.first(where: { $0.id == item.id && !$0.trashed }),
              AgentSharing(customData: file.vault.customData).covers(entry) else { return nil }
        return (file, entry)
    }

    func agentSecret(_ item: AgentItem, field: AgentField) -> Data? {
        guard !field.isWalletMaterial, let found = agentSharedEntry(item) else { return nil }
        let (file, entry) = (found.file, found.entry)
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

    /// A shared item's entry in its own database, for a login. Nil when it is no longer there, no longer shared, or its
    /// database is closed or switched off.
    func agentEntry(_ item: AgentItem) -> VaultEntry? {
        agentSharedEntry(item)?.entry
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
        guard !CryptoWallet.isWallet(entry) else { return [] }
        // The two-step secret, in any of the ways KeePass apps keep it, is not a field agents get.
        let standard: Set<String> = ["title", "username", "password", "url", "notes", "otp", "totp seed", "totp settings"]
        return entry.fields.filter { field in
            !standard.contains(field.key.lowercased()) && !field.key.lowercased().hasPrefix("timeotp")
                && !EntryMerge.isReservedKey(field.key) && !AgentField.isWalletField(field.key) && !field.value.isEmpty
        }.map(\.key)
    }

    // MARK: Sharing, for the owner's UI

    /// What is shared in the database at `path`, while agents may use it; nothing otherwise.
    func agentSharing(in path: String) -> AgentSharing {
        AgentSharing(customData: agentFile(path)?.vault.customData ?? [:])
    }

    /// The stored entry behind a row of the list and the database that holds it, when agents may use that database.
    private func agentStoredID(_ listID: UUID) -> (path: String, id: UUID)? {
        guard let path = listPaths[listID], agentFile(path) != nil, storedEntry(listID) != nil else { return nil }
        return (path, listOrigins[listID] ?? listID)
    }

    /// The stored entry behind a row of the list, in its own database.
    private func agentStoredEntry(_ listID: UUID) -> (path: String, entry: VaultEntry)? {
        guard let stored = agentStoredID(listID),
              let entry = agentFile(stored.path)?.vault.entries.first(where: { $0.id == stored.id }) else { return nil }
        return (stored.path, entry)
    }

    /// An item stored in a database whose switch is on can be shared (not a Chrome login, not an item of a database whose
    /// switch is off).
    func canShareWithAgents(_ listID: UUID) -> Bool { agentStoredID(listID) != nil }

    /// Visible to agents on its own or through its folder (for wallets: visible unless hidden), in the database that holds it.
    func isSharedWithAgents(_ listID: UUID) -> Bool {
        guard let stored = agentStoredEntry(listID) else { return false }
        let sharing = agentSharing(in: stored.path)
        return sharing.covers(stored.entry) || sharing.allowsWallet(stored.entry)
    }

    /// True when this wallet is explicitly hidden from agents (or its database's sharing record is unreadable).
    func isWalletHiddenFromAgents(_ listID: UUID) -> Bool {
        guard let path = listPaths[listID],
              let file = openedFiles.first(where: { $0.url.path == path }) else { return true }
        let storedID = listOrigins[listID] ?? listID
        guard let entry = file.vault.entries.first(where: { $0.id == storedID }),
              CryptoWallet.isWallet(entry) else { return true }
        return AgentSharing(customData: file.vault.customData).isWalletHidden(entry)
    }

    /// Enrolls a wallet's address in this Mac's local signing ledger (e.g. for a wallet synced from another Mac).
    @discardableResult
    func enrollWallet(_ listID: UUID) -> Bool {
        guard !locked, let entry = storedEntry(listID), CryptoWallet.isWallet(entry),
              let wallet = try? CryptoWallet(entry: entry),
              let service = walletService else { return false }
        do {
            try service.enroll(wallet.address)
            return true
        } catch {
            return false
        }
    }

    /// Hides or shows a wallet for agents in the database that holds it.
    func setWalletHiddenFromAgents(_ listID: UUID, _ hidden: Bool, then done: @escaping (Bool) -> Void = { _ in }) {
        setSharedWithAgents(listID, !hidden, then: done)
    }

    /// The visible folder an item is in, when that is why it is visible to agents.
    func agentSharedFolder(of listID: UUID) -> [String]? {
        guard let stored = agentStoredEntry(listID) else { return nil }
        guard !CryptoWallet.isWallet(stored.entry) else { return nil }
        return agentSharing(in: stored.path).folderCovering(stored.entry.groupPath)
    }

    /// Marks an item visible or hidden for agents in the database that holds it: one write of that file, and of no other.
    func setSharedWithAgents(_ listID: UUID, _ shared: Bool, then done: @escaping (Bool) -> Void = { _ in }) {
        guard let stored = agentStoredID(listID) else { return done(false) }
        if let entry = storedEntry(listID), CryptoWallet.isWallet(entry) {
            var expectedWalletAddress: String?
            if shared {
                let liveCount = agentFile(stored.path)?.vault.entries.filter { $0.id == stored.id && !$0.trashed }.count ?? 0
                guard liveCount == 1, !agentSharing(in: stored.path).unreadable,
                      let wallet = try? CryptoWallet(entry: entry),
                      let service = walletService else { return done(false) }
                do { try service.enroll(wallet.address) }
                catch { return done(false) }
                expectedWalletAddress = wallet.address
            }
            changeAgentSharing(in: stored.path, succeedWhenUnchanged: shared, guardVault: { vault in
                let live = vault.entries.filter { $0.id == stored.id && !$0.trashed }
                guard live.count == 1, let entry = live.first, CryptoWallet.isWallet(entry) else { return false }
                if let expectedWalletAddress {
                    return (try? CryptoWallet(entry: entry).address) == expectedWalletAddress
                }
                return true
            }, { $0.setWalletHidden(stored.id, hidden: !shared) }, then: done)
            return
        }
        changeAgentSharing(in: stored.path, guardVault: { vault in
            guard shared else { return true }
            let live = vault.entries.filter { $0.id == stored.id && !$0.trashed }
            guard live.count == 1, let entry = live.first else { return false }
            return !CryptoWallet.isWallet(entry)
        }, { $0.set(item: stored.id, shared: shared) }, then: done)
    }

    /// Shares or unshares a folder of the database at `database` (nil: the default database for agent saves).
    func setFolderSharedWithAgents(_ path: [String], _ shared: Bool, in database: String? = nil, then done: @escaping (Bool) -> Void = { _ in }) {
        changeAgentSharing(in: database ?? agentDatabasePath, { $0.set(folder: path, shared: shared) }, then: done)
    }

    /// Every folder of the database at `path`, outside the Recycle Bin, parents before children; none while agents may not
    /// use it.
    func agentFolders(in path: String) -> [[String]] {
        var folders = Set<[String]>()
        for entry in agentFile(path)?.vault.entries ?? [] where !entry.trashed {
            for depth in stride(from: 1, through: entry.groupPath.count, by: 1) { folders.insert(Array(entry.groupPath.prefix(depth))) }
        }
        return folders.sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// The items of the database at `path` shared one by one, by their list id, for the Agents pane (valid wallets appear
    /// under Crypto payments instead; malformed shared wallet entries stay listed here so they can still be unshared).
    func agentSharedEntries(in path: String) -> [VaultEntry] {
        let sharing = agentSharing(in: path)
        return entries.filter { entry in
            if CryptoWallet.isWallet(entry), (try? CryptoWallet(entry: entry)) != nil { return false }
            guard let stored = agentStoredID(entry.id), stored.path == path else { return false }
            return sharing.items.contains(stored.id)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Unsharing an item or a folder also ends every standing permission of that file that names an item no longer
    /// shared, in the same write. Only while agents may use the database.
    private func changeAgentSharing(in path: String, succeedWhenUnchanged: Bool = false, guardVault: ((Vault) -> Bool)? = nil, _ change: @escaping (inout AgentSharing) -> Void, then done: @escaping (Bool) -> Void) {
        guard agentFile(path) != nil else { return done(false) }
        var already = false
        changeDatabase(at: path, { vault in
            guard AgentDatabaseAccess(customData: vault.customData).enabled else { return false }
            if let guardVault, !guardVault(vault) { return false }
            var sharing = AgentSharing(customData: vault.customData)
            guard !sharing.unreadable else { return false }
            let before = sharing
            change(&sharing)
            guard sharing != before else {
                already = succeedWhenUnchanged
                return false
            }
            sharing.write(into: &vault.customData)
            let shared = Set(vault.entries.filter(sharing.covers).map(\.id))
            var grants = AgentGrants(customData: vault.customData)
            grants.removeAll { grant in grant.secrets.contains { !shared.contains($0.item) } }
            grants.write(into: &vault.customData)
            Self.endOneUseApprovals(in: &vault.customData, now: Date()) { record in record.ask.secrets.contains { !shared.contains($0.item) } }
            return true
        }, then: { written in done(written || already) })
    }

    /// Rejects the one-use approvals of requests from other Macs, not used yet, that `matches`, as the owner's
    /// rejection, inside a write that is made anyway.
    static func endOneUseApprovals(in customData: inout [String: String], now: Date, where matches: (AgentWaitingRequest) -> Bool) {
        var records = AgentWaitingRequests(customData: customData)
        let ended = WaitingRequests.revokingOneUse(
            &records, where: matches, mac: AgentMacIdentity.current, name: Host.current().localizedName ?? "this Mac", now: now
        )
        if !ended.isEmpty { records.write(into: &customData) }
    }

    // MARK: Saves agents proposed

    /// The custom data of the default database for agent saves, where a new item's proposal is kept, or nil while it is
    /// not open or its switch is off.
    var agentCustomData: [String: String]? { agentFile?.vault.customData }

    /// The custom data of the database at `path`, where its proposals are kept, or nil while agents may not use it.
    func agentCustomData(in path: String) -> [String: String]? { agentFile(path)?.vault.customData }

    /// Changes the custom data of the database at `path` and writes that file, while agents may use it; `edit` returns
    /// false to write nothing. `done` gets true when the file holds the change.
    func changeAgentCustomData(in path: String, _ edit: @escaping (inout [String: String]) -> Bool, then done: @escaping (Bool) -> Void) {
        guard agentCustomData(in: path) != nil else { return done(false) }
        changeDatabase(at: path, { vault in
            AgentDatabaseAccess(customData: vault.customData).enabled && edit(&vault.customData)
        }, then: done)
    }

    /// What saving `proposal`, kept in the database at `path`, would do now, for the Agents pane.
    func agentSavePreview(_ proposal: AgentProposal, in path: String) -> Result<AgentSaveChange, AgentSaveApply.Problem>? {
        guard let file = agentFile(path) else { return nil }
        return AgentSaveApply.preview(proposal, in: file.vault)
    }

    /// `proposal` with the place its item has now in the database at `path`, for the Agents pane: where Save would write.
    func agentSavePlaced(_ proposal: AgentProposal, in path: String) -> AgentProposal {
        guard let file = agentFile(path) else { return proposal }
        return AgentSaveApply.placed(proposal, in: file.vault)
    }

    // MARK: Standing permissions

    /// The name Preferences gives the database at `path`, for the approval window's rows.
    func agentDatabaseName(_ path: String) -> String {
        databasePaths.firstIndex(of: path).map { databaseMenuTitles[$0] } ?? URL(fileURLWithPath: path).lastPathComponent
    }

    /// Every open database, whatever its switch: where Revoke All and the end of session grants are written.
    var agentGrantDatabases: [String] { locked ? [] : openedFiles.map(\.url.path) }

    /// The standing permissions kept in the database at `path`, or nil while it is not open or its switch is off: it then
    /// has none in force. See "Standing permissions" in docs/AGENTS.md: kept in the custom data of the database that holds
    /// the items they name, so writing the app's preferences cannot add one.
    func agentGrants(in path: String) -> AgentGrants? {
        agentFile(path).map { AgentGrants(customData: $0.vault.customData) }
    }

    /// The open database at `path` holds a standing permission, of any Mac, whatever its switch: Revoke All has something
    /// to remove there.
    func agentHoldsGrants(in path: String) -> Bool {
        guard !locked, let file = openedFiles.first(where: { $0.url.path == path }) else { return false }
        return !AgentGrants(customData: file.vault.customData).isEmpty
    }

    /// Changes the standing permissions of the database at `path` and writes that file, and no other. A change that adds a
    /// grant is refused when that database's switch is off at the moment of the write; one that only removes is not.
    /// `done` gets true when the file holds the change, also when there was nothing to change.
    func changeAgentGrants(in path: String, _ edit: @escaping (inout AgentGrants) -> Void, then done: @escaping (Bool) -> Void = { _ in }) {
        var unchanged = false
        changeDatabase(at: path, { vault in
            let before = AgentGrants(customData: vault.customData)
            var grants = before
            edit(&grants)
            guard grants != before else {
                unchanged = true
                return false
            }
            let held = Set(before.all.map(\.id))
            if grants.all.contains(where: { !held.contains($0.id) }), !AgentDatabaseAccess(customData: vault.customData).enabled { return false }
            grants.write(into: &vault.customData)
            return true
        }, then: { written in done(written || unchanged) })
    }
}
#endif
