import Foundation
import PasswordPieCore
#if PP_DIRECT
import PasswordPieAgent
#endif

// Move to Another Database… (docs/ONE_COPY.md, sections 7 and 8; docs/UX.md, "Move an item to another database"): one
// item leaves one open KeePass database for another, never as a copy. Two writes through the session's one queue, in
// this order: the destination gets the item (`VaultMove.place`), and only once its file holds it does the source lose it
// (`VaultMove.remove`). The sharing of each file is settled in that file's own write.

/// Why an item cannot be moved, before anything is written. `MoveWording.refusal` says it in words.
enum MoveRefusal: Equatable {
    /// PasswordPie locked first.
    case locked
    /// Not an item stored in an open database: a Chrome login, an item not saved yet.
    case notStored
    /// The source or the destination is not a KeePass database saved in place (an import not yet saved as a .kdbx).
    case notKeePass
    /// The destination is not another open database.
    case noOtherDatabase
    case inRecycleBin
    /// The item is open in the editor.
    case editing
    /// What the core found on a dry run, or on the real one.
    case problem(VaultMove.Problem)
    /// Something else went wrong reading the files; the text says what.
    case unreadable(String)
}

/// How a move ended.
enum MoveOutcome: Equatable {
    /// Both files written: the item is in the destination only. `listID` is its row now.
    case moved(listID: UUID)
    /// Nothing was written.
    case refused(MoveRefusal)
    /// The destination could not be written: nothing changed anywhere.
    case destinationNotWritten
    /// The destination holds the item, the source could not be written and still holds it too. Move again finishes it.
    case sourceNotWritten
}

/// What the item's sharing becomes in the destination: the three cases of docs/ONE_COPY.md section 7, step 2, and an
/// item that was not shared and is not in a shared folder there.
enum MoveAgents: Equatable {
    /// Shared on its own in the destination.
    case sharedThere
    /// The folder it lands in is shared there: shared by that folder, with no record of its own.
    case sharedByFolder([String])
    /// Agents may not use the destination: it arrives unshared. `folder` is the shared folder it lands in, which would
    /// share it once the switch is turned on.
    case notAllowed(folder: [String]?)
    case notShared
}

/// What the window needs to say, read from the open files.
struct MoveFacts: Equatable {
    var title: String
    var sourceName: String
    var destinationName: String
    /// The folder path it keeps, below the root group.
    var folder: [String]
    /// Nil in the App Store app, which has no agents.
    var agents: MoveAgents?
}

extension VaultSession {
    /// Called as the source's write starts, with the source's path. Tests look at the destination's file then.
    static var moveSourceWriteStarts: ((String) -> Void)?

    // MARK: What the details and the window offer

    /// The open KeePass databases the row could move to: every open database but its own, each saved in place.
    func moveDestinations(for listID: UUID) -> [String] {
        guard !locked, let source = listPaths[listID] else { return [] }
        return openedFiles.filter { $0.url.path != source && Self.follows($0) }.map(\.url.path)
    }

    /// The details offer Move to Another Database… for an item stored in a KeePass database, outside the Recycle Bin,
    /// while another KeePass database is open.
    func canMoveToAnotherDatabase(_ listID: UUID) -> Bool {
        guard let source = listPaths[listID], let row = entries.first(where: { $0.id == listID }), !row.trashed,
              let file = openedFiles.first(where: { $0.url.path == source }), Self.follows(file) else { return false }
        return !moveDestinations(for: listID).isEmpty
    }

    /// The window starts with The current version only when the item goes to the default database for agent saves and
    /// agents may use it: earlier versions hold old passwords, and that database may be on a Mac nobody sits at.
    func moveKeepsHistoryAtFirst(to destination: String) -> Bool {
        #if PP_DIRECT
        return !(destination == agentDatabasePath && agentsMayUse(destination))
        #else
        return true
        #endif
    }

    /// What the window says about moving the row to `destination`.
    func moveFacts(_ listID: UUID, to destination: String) -> MoveFacts? {
        guard let source = listPaths[listID], let row = entries.first(where: { $0.id == listID }),
              let from = openedFiles.first(where: { $0.url.path == source }),
              let into = openedFiles.first(where: { $0.url.path == destination }) else { return nil }
        let id = listOrigins[listID] ?? listID
        var agents: MoveAgents?
        #if PP_DIRECT
        agents = Self.movedSharing(id, from: from.vault, into: into.vault.customData).agents
        #else
        _ = (from, into, id)
        #endif
        return MoveFacts(
            title: row.title, sourceName: from.url.lastPathComponent, destinationName: into.url.lastPathComponent,
            folder: row.groupPath, agents: agents
        )
    }

    /// Everything that stops the move, found before any file is written: the row, the two databases, the editor, and a
    /// dry run of the first half on the vaults as they are now. Nil when it can go ahead.
    func moveRefusal(_ listID: UUID, to destination: String, keepingHistory: Bool) -> MoveRefusal? {
        guard !locked else { return .locked }
        guard let source = listPaths[listID], let row = entries.first(where: { $0.id == listID }) else { return .notStored }
        if row.trashed { return .inRecycleBin }
        guard destination != source, let from = openedFiles.first(where: { $0.url.path == source }),
              let into = openedFiles.first(where: { $0.url.path == destination }) else { return .noOtherDatabase }
        guard Self.follows(from), Self.follows(into) else { return .notKeePass }
        if editing?.id == listID { return .editing }
        let id = listOrigins[listID] ?? listID
        guard MovedAway(customData: from.vault.customData).isReadable else { return .problem(.unreadableRecord) }
        do {
            _ = try VaultMove.place(id, from: from.vault, into: into.vault, keepingHistory: keepingHistory, now: Date())
        } catch {
            return Self.moveRefusal(error)
        }
        return nil
    }

    private static func moveRefusal(_ error: Error) -> MoveRefusal {
        if let problem = error as? VaultMove.Problem { return .problem(problem) }
        return .unreadable((error as? KDBXError)?.description ?? (error as? VaultMergeError)?.description ?? saveFailedText)
    }

    // MARK: Moving

    /// Moves the row's item to the open database at `destination`. The destination is written first, from the vault
    /// the queue holds when its turn comes, with its sharing settled in the same write. Only when that file holds the
    /// item is the source written: the item deleted for good, recorded as moved away, its own sharing record marked
    /// unshared and every standing permission of that file naming it removed. A failed second write is never undone in
    /// the destination: both files hold the item until Move is chosen again.
    func moveEntry(_ listID: UUID, to destination: String, keepingHistory: Bool, then done: @escaping (MoveOutcome) -> Void) {
        if let refusal = moveRefusal(listID, to: destination, keepingHistory: keepingHistory) { return done(.refused(refusal)) }
        guard let source = listPaths[listID] else { return done(.refused(.notStored)) }
        let id = listOrigins[listID] ?? listID
        let now = Date()
        var refused: MoveRefusal?
        // The destination already held this version and its sharing was already settled: nothing to write there.
        var alreadySettled = false
        changeDatabase(at: destination, { [weak self] vault in
            guard let self, let from = self.openedFiles.first(where: { $0.url.path == source })?.vault else {
                refused = .notStored
                return false
            }
            guard MovedAway(customData: from.customData).isReadable else {
                refused = .problem(.unreadableRecord)
                return false
            }
            do {
                let placed = try VaultMove.place(id, from: from, into: vault, keepingHistory: keepingHistory, now: now)
                var arrived = placed.vault
                #if PP_DIRECT
                Self.settleArrivingSharing(id, from: from, into: &arrived.customData, now: now)
                #endif
                if placed.alreadyThere, arrived.customData == vault.customData {
                    alreadySettled = true
                    return false
                }
                vault = arrived
                return true
            } catch {
                refused = Self.moveRefusal(error)
                return false
            }
        }, then: { [weak self] written in
            guard let self else { return }
            if let refused { return done(.refused(refused)) }
            guard written || alreadySettled else { return done(.destinationNotWritten) }
            self.removeMoved(id, from: source, to: destination, now: now, then: done)
        })
    }

    /// The second half: the source without the item.
    private func removeMoved(_ id: UUID, from source: String, to destination: String, now: Date, then done: @escaping (MoveOutcome) -> Void) {
        // Gone from the source by the time this write's turn came (a merge removed it): the move is done all the same.
        var alreadyGone = false
        changeDatabase(at: source, { vault in
            Self.moveSourceWriteStarts?(source)
            do {
                var removed = try VaultMove.remove(id, from: vault, now: now)
                #if PP_DIRECT
                Self.settleLeavingSharing(id, in: &removed.customData, now: now)
                #endif
                vault = removed
                return true
            } catch VaultMove.Problem.notFound {
                alreadyGone = true
                return false
            } catch {
                return false
            }
        }, then: { [weak self] written in
            guard let self else { return }
            guard written || alreadyGone else { return done(.sourceNotWritten) }
            let row = self.listOrigins.first { $0.value == id && self.listPaths[$0.key] == destination }?.key
            done(.moved(listID: row ?? id))
        })
    }

    #if PP_DIRECT
    // MARK: Sharing and standing permissions

    /// What the item's sharing is in the source and becomes in the destination. Shared in the source counts only while
    /// agents may use the source: ticks in a database whose switch is off do not become a share somewhere else.
    private static func movedSharing(_ id: UUID, from source: Vault, into customData: [String: String]) -> (agents: MoveAgents, onItsOwn: Bool) {
        let entry = source.entries.first { $0.id == id && !$0.trashed }
        let wasShared = AgentDatabaseAccess(customData: source.customData).enabled
            && (entry.map(AgentSharing(customData: source.customData).covers) ?? false)
        let allowed = AgentDatabaseAccess(customData: customData).enabled
        let folder = AgentSharing(customData: customData).folderCovering(entry?.groupPath ?? [])
        if !allowed { return (.notAllowed(folder: folder), false) }
        if let folder { return (.sharedByFolder(folder), false) }
        return wasShared ? (.sharedThere, true) : (.notShared, false)
    }

    /// The destination's sharing for the arriving item: shared on its own exactly when `movedSharing` says so. A record of
    /// its own that says otherwise (left from before) is changed, so it arrives as the window said. Nothing is written
    /// when nothing changes, and a sharing record this version cannot read is left alone.
    private static func settleArrivingSharing(_ id: UUID, from source: Vault, into customData: inout [String: String], now: Date) {
        let onItsOwn = movedSharing(id, from: source, into: customData).onItsOwn
        var sharing = AgentSharing(customData: customData)
        guard sharing.items.contains(id) != onItsOwn else { return }
        sharing.set(item: id, shared: onItsOwn, at: now)
        sharing.write(into: &customData)
    }

    /// The source's own sharing record for the item marked unshared, and every standing permission of the file that names
    /// it removed, recorded as revoked, as unsharing does. Another item's grants stay.
    private static func settleLeavingSharing(_ id: UUID, in customData: inout [String: String], now: Date) {
        var sharing = AgentSharing(customData: customData)
        if sharing.items.contains(id) {
            sharing.set(item: id, shared: false, at: now)
            sharing.write(into: &customData)
        }
        var grants = AgentGrants(customData: customData)
        let names: (AgentGrant) -> Bool = { grant in grant.secrets.contains { $0.item == id } }
        if grants.all.contains(where: names) {
            grants.removeAll(where: names)
            grants.write(into: &customData)
        }
    }
    #endif
}
