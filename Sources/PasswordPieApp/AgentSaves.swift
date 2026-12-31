#if PP_DIRECT
import Foundation
import PasswordPieAgent
import PasswordPieCore

/// The broker's save store: proposals kept in a database's custom data (a change in the database of the item it changes,
/// a new item in the default database for agent saves), and the owner's Save, which writes the value into an item in the
/// same write of that file. See docs/AGENTS.md, "Saving a secret".
@MainActor
final class AgentSaves: AgentSaveStore {
    private weak var session: VaultSession?
    var clock: () -> Date = Date.init
    /// A proposal was kept, saved or rejected: the Agents pane reads them again.
    var onChange: (() -> Void)?

    init(session: VaultSession) {
        self.session = session
    }

    var proposals: [AgentProposal]? {
        guard let session, !session.agentOpenDatabases.isEmpty else { return nil }
        let now = clock()
        let all = session.agentOpenDatabases.flatMap { path in
            session.agentCustomData(in: path).map { AgentProposals(customData: $0).current(now: now) } ?? []
        }
        // Two copies of one file keep the same proposals: each is listed once, waiting if it waits in either copy.
        var seen = Set<String>()
        let once = (all.filter { $0.state == .pending } + all.filter { $0.state != .pending }).filter { seen.insert($0.id).inserted }
        return once.sorted { $0.created < $1.created }
    }

    func proposals(in database: String?) -> [AgentProposal]? {
        guard let path = place(database), let custom = session?.agentCustomData(in: path) else { return nil }
        return AgentProposals(customData: custom).current(now: clock())
    }

    /// The databases open to agents that keep `id` waiting. More than one only for two copies of one file.
    func databases(holding id: String) -> [String] {
        guard let session else { return [] }
        let now = clock()
        return session.agentOpenDatabases.filter { path in
            session.agentCustomData(in: path).map {
                AgentProposals(customData: $0).current(now: now).contains { $0.id == id && $0.state == .pending }
            } ?? false
        }
    }

    static let duplicateText = "Another database agents may use holds the same item, so it is unclear which copy to change. Remove one of them from the list first. Nothing was saved."

    /// Whether more than one database open to agents holds `item`: which copy a save changes is then unclear.
    private func duplicated(_ item: UUID) -> Bool {
        Set((session?.agentSharedItems() ?? []).filter { $0.id == item }.map(\.database)).count > 1
    }

    /// `database`, or for nil the default database for agent saves.
    private func place(_ database: String?) -> String? {
        database ?? session?.agentDatabasePath
    }

    func propose(_ proposal: AgentProposal, in database: String?) async -> AgentProposeResult {
        guard let path = place(database) else { return .notWritten }
        let now = clock()
        // The limits count the proposals of every database open to agents: the other files' as they are now, and this
        // one's in the write, which sees every proposal kept in it before this one, not what the file held when asked.
        let others = proposals(besides: path)
        var refusal: AgentProposeResult?
        let written = await change(in: path) { vault in
            var all = AgentProposals(customData: vault.customData)
            all.forgetEnded(now: now)
            // Two copies of one file keep the same proposals: each is counted once.
            let here = Set(all.all.map(\.id))
            refusal = AgentProposals(all.all + others.filter { !here.contains($0.id) }).refusal(keeping: proposal, now: now)
            guard refusal == nil else { return false }
            all.add(proposal)
            all.write(into: &vault.customData)
            return true
        }
        return written ? .kept : (refusal ?? .notWritten)
    }

    func save(_ id: String) async -> AgentSaveResult {
        let holders = databases(holding: id)
        // Two copies of one file both hold it: which copy to write is unclear.
        guard holders.count == 1, let path = holders.first else {
            return .failed(holders.isEmpty ? "It is no longer waiting." : "It waits in two databases that hold the same items. Remove one of them from the list first.")
        }
        // A copy of the item it changes may have opened since it was proposed: which copy is meant is then unclear.
        if let item = proposals(in: path)?.first(where: { $0.id == id })?.item, duplicated(item) { return .failed(Self.duplicateText) }
        let now = clock()
        var result = AgentSaveResult.failed("It is no longer waiting.")
        let written = await change(in: path) { vault in
            result = AgentSaveApply.apply(id, to: &vault, now: now)
            if case .saved = result { return true }
            return false
        }
        if case .saved = result, !written { return .failed("PasswordPie could not write the database. Nothing was saved.") }
        return result
    }

    func saveNow(_ proposal: AgentProposal, in database: String?) async -> AgentSaveResult {
        let notWritten = AgentSaveResult.failed("PasswordPie could not write the database. Nothing was saved.")
        guard let path = place(database) else { return notWritten }
        // A copy of the item opened while the window was up: it waits in the list, which says why.
        if let item = proposal.item, duplicated(item) { return .failed(Self.duplicateText) }
        let now = clock()
        var result = notWritten
        let written = await change(in: path) { vault in
            result = AgentSaveApply.saveNow(proposal, to: &vault, now: now)
            if case .saved = result { return true }
            return false
        }
        if case .saved = result, !written { return notWritten }
        return result
    }

    /// Rejected in every file that keeps it waiting.
    func reject(_ id: String) async -> Bool {
        let holders = databases(holding: id)
        guard !holders.isEmpty else { return false }
        let now = clock()
        var all = true
        for path in holders {
            let written = await change(in: path) { vault in
                var kept = AgentProposals(customData: vault.customData)
                guard let proposal = kept.current(now: now).first(where: { $0.id == id && $0.state == .pending }) else { return false }
                kept.replace(proposal.answered(.rejected, at: now))
                kept.forgetEnded(now: now)
                kept.write(into: &vault.customData)
                return true
            }
            all = all && written
        }
        return all
    }

    /// One write of each database open to agents that keeps a waiting proposal. A proposal two copies of one file keep is
    /// rejected in both and listed once.
    func rejectAll() async -> [AgentProposal]? {
        guard let session, let waiting = proposals?.filter({ $0.state == .pending }) else { return nil }
        guard !waiting.isEmpty else { return [] }
        let now = clock()
        var rejected: [AgentProposal] = []
        var failed = false
        for path in session.agentOpenDatabases {
            // Whatever waits when the write is made, a proposal kept since the list was read too.
            var here: [AgentProposal] = []
            let written = await change(in: path) { vault in
                var all = AgentProposals(customData: vault.customData)
                here = all.pending(now: now)
                guard !here.isEmpty else { return false }
                for proposal in here { all.replace(proposal.answered(.rejected, at: now)) }
                all.forgetEnded(now: now)
                all.write(into: &vault.customData)
                return true
            }
            if written {
                let listed = Set(rejected.map(\.id))
                rejected += here.filter { !listed.contains($0.id) }
            } else if !here.isEmpty {
                failed = true
            }
        }
        return rejected.isEmpty && failed ? nil : rejected
    }

    /// The proposals of the databases open to agents other than `path`, for the limits.
    private func proposals(besides path: String) -> [AgentProposal] {
        guard let session else { return [] }
        let now = clock()
        return session.agentOpenDatabases.filter { $0 != path }.flatMap { other in
            session.agentCustomData(in: other).map { AgentProposals(customData: $0).current(now: now) } ?? []
        }
    }

    /// One write of the database at `path`, while agents may use it; true once it is on disk.
    private func change(in path: String, _ edit: @escaping (inout Vault) -> Bool) async -> Bool {
        guard let session, session.agentCustomData(in: path) != nil else { return false }
        let written = await withCheckedContinuation { continuation in
            session.changeDatabase(at: path, { vault in
                AgentDatabaseAccess(customData: vault.customData).enabled && edit(&vault)
            }) { continuation.resume(returning: $0) }
        }
        onChange?()
        return written
    }
}

/// Writes a saved proposal into the database: the item made or changed, the proposal marked saved without its value.
/// Pure, on a `Vault`, so it is tested with real database files. The previous version of a changed item goes into its
/// history when the file is written (`KDBXPreserve`), as for any edit.
enum AgentSaveApply {
    static func apply(_ id: String, to vault: inout Vault, now: Date) -> AgentSaveResult {
        var proposals = AgentProposals(customData: vault.customData)
        guard let proposal = proposals.current(now: now).first(where: { $0.id == id && $0.state == .pending }),
              let bytes = proposal.bytes, !bytes.isEmpty else { return .failed("It is no longer waiting.") }
        let field = proposal.fieldValue
        if let key = field.keePassKey, case .custom = field, EntryMerge.isReservedKey(key) || VaultBroker.unsavable(field) != nil {
            return .failed("PasswordPie keeps the field \(key) itself.")
        }
        if field.isWalletMaterial { return .failed("Wallet material cannot be saved by agents.") }
        if case .otp = field { return .failed("A save cannot set a two-step code.") }
        var sharing = AgentSharing(customData: vault.customData)
        let index: Int?
        switch target(of: proposal, in: vault, sharing: sharing) {
        case .success(let found): index = found
        case .failure(let problem): return .failed(problem.message)
        }

        let change: AgentSaveChange
        let item: UUID
        if let index {
            var entry = vault.entries[index]
            let had = set(field, to: bytes, on: &entry, held: vault.attachment(named: attachmentName(field) ?? "", of: entry.id), now: now)
            change = had ? .changed : .newField
            item = entry.id
            vault.entries[index] = entry
        } else {
            var entry = VaultEntry(groupPath: proposal.folder)
            entry.title = proposal.title
            _ = set(field, to: bytes, on: &entry, held: nil, now: now)
            change = .newItem
            item = entry.id
            vault.entries.append(entry)
            // Made for agents: shared, so the agent can use it with the usual approval. Its folder may already be.
            if !sharing.covers(entry) {
                sharing.set(item: entry.id, shared: true, at: now)
                sharing.write(into: &vault.customData)
            }
        }
        proposals.replace(proposal.answered(.saved, at: now, item: item))
        proposals.forgetEnded(now: now)
        proposals.write(into: &vault.customData)
        return .saved(item: item, change: change)
    }

    /// Saved in its window: the proposal goes into the file already saved, with the item made or changed, in one write.
    /// Works on a copy, so a failure leaves `vault` as it was. No limit applies: the owner saved it.
    static func saveNow(_ proposal: AgentProposal, to vault: inout Vault, now: Date) -> AgentSaveResult {
        var copy = vault
        var all = AgentProposals(customData: copy.customData)
        all.add(proposal)
        all.write(into: &copy.customData)
        let result = apply(proposal.id, to: &copy, now: now)
        guard case .saved = result else { return result }
        var saved = AgentProposals(customData: copy.customData)
        guard var record = saved.all.first(where: { $0.id == proposal.id }) else { return .failed("It is no longer waiting.") }
        record.savedInWindow = true
        saved.replace(record)
        saved.write(into: &copy.customData)
        vault = copy
        return result
    }

    struct Problem: Error, Equatable {
        var message: String
    }

    /// The index of the item the proposal changes, or nil for a new one. An item it named must still be there and shared.
    /// A new one whose place a shared item holds by now (an earlier proposal for it was saved) changes that item.
    static func target(of proposal: AgentProposal, in vault: Vault, sharing: AgentSharing) -> Result<Int?, Problem> {
        if let id = proposal.item {
            guard let index = vault.entries.firstIndex(where: { $0.id == id && !$0.trashed }), sharing.covers(vault.entries[index]) else {
                return .failure(Problem(message: "The item is no longer in this database, or no longer shared with agents."))
            }
            return .success(index)
        }
        if vault.entries.contains(where: { !$0.trashed && $0.groupPath == proposal.folder && $0.title == proposal.title && CryptoWallet.isWallet($0) }) {
            return .failure(Problem(message: "A save cannot replace a wallet."))
        }
        let places = vault.entries.indices.filter { index in
            let entry = vault.entries[index]
            return entry.groupPath == proposal.folder && entry.title == proposal.title && sharing.covers(entry)
        }
        if places.count > 1 { return .failure(Problem(message: "Two items shared with agents are at this place now.")) }
        return .success(places.first)
    }

    /// `proposal` with the folder and title its item has now, which is where a save writes; as proposed when the item is not found.
    static func placed(_ proposal: AgentProposal, in vault: Vault) -> AgentProposal {
        guard proposal.item != nil, case .success(let index?) = target(of: proposal, in: vault, sharing: AgentSharing(customData: vault.customData)) else {
            return proposal
        }
        var copy = proposal
        copy.folder = vault.entries[index].groupPath
        copy.title = vault.entries[index].title
        return copy
    }

    /// What saving it would do now, for the Agents pane: a new item, a new field or a change; or why it cannot be saved.
    static func preview(_ proposal: AgentProposal, in vault: Vault) -> Result<AgentSaveChange, Problem> {
        let sharing = AgentSharing(customData: vault.customData)
        switch target(of: proposal, in: vault, sharing: sharing) {
        case .failure(let problem):
            return .failure(problem)
        case .success(nil):
            return .success(.newItem)
        case .success(let index?):
            let entry = vault.entries[index]
            let field = proposal.fieldValue
            if let name = attachmentName(field) { return .success(vault.attachment(named: name, of: entry.id) == nil ? .newField : .changed) }
            return .success(entry.value(for: field.keePassKey ?? "").isEmpty ? .newField : .changed)
        }
    }

    private static func attachmentName(_ field: AgentField) -> String? {
        if case .attachment(let name) = field { return name }
        return nil
    }

    /// Sets one field or attached file. True when it held something before.
    private static func set(_ field: AgentField, to bytes: Data, on entry: inout VaultEntry, held attachment: Data?, now: Date) -> Bool {
        if let name = attachmentName(field) {
            entry.attachments.removeAll { $0.name == name }
            entry.attachments.append(VaultAttachment(name: name, data: bytes))
            return attachment != nil
        }
        guard let key = field.keePassKey else { return false }
        let text = String(decoding: bytes, as: UTF8.self)
        let old = entry.value(for: key)
        switch field {
        case .password:
            entry.password = text
            if !old.isEmpty { PreviousPasswords.recordChange(from: old, on: &entry, previousDate: nil, now: now) }
        case .custom:
            // A custom field an agent saves is a secret: protected, as the import of a dotenv file makes them.
            entry.setValue(text, for: key, protected: true)
        default:
            entry.setValue(text, for: key)
        }
        return !old.isEmpty
    }
}
#endif
