import Foundation
import PasswordPieCore

// Move to Another Database… (docs/ONE_COPY.md, sections 7 and 8; docs/UX.md, "Move an item to another database"): one
// item leaves one open KeePass database for another, never as a copy. Two writes through the session's one queue, in
// this order: the destination gets the item (`VaultMove.place`), and only once its file holds it does the source lose it
// (`VaultMove.remove`). The sharing of each file is settled in that file's own write (VaultSession+MoveSharing.swift).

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
    /// The name the window gives the database at `path`: the one Preferences and the approval window give it, the file
    /// name with a parent folder added when two files of the list share a name.
    func moveDatabaseName(_ path: String) -> String {
        databasePaths.firstIndex(of: path).map { databaseMenuTitles[$0] } ?? URL(fileURLWithPath: path).lastPathComponent
    }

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
            title: row.title, sourceName: moveDatabaseName(source), destinationName: moveDatabaseName(destination),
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
        if editing?.id == listID || walletWindows?.editingID == listID { return .editing }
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
        #if PP_DIRECT
        var revokeBinding: (() -> Void)?
        let finish: (MoveOutcome) -> Void
        if let entry = storedEntry(listID), CryptoWallet.isWallet(entry), let service = walletService {
            let address = entry.value(for: CryptoWallet.addressKey)
            guard service.beginChange(address) else { return done(.refused(.editing)) }
            revokeBinding = { service.store?.revoke(entry) }
            finish = { outcome in
                service.endChange(address)
                done(outcome)
            }
        } else {
            finish = done
        }
        #else
        let finish = done
        #endif
        let now = Date()
        var refused: MoveRefusal?
        // The destination already held this version and its sharing was already settled: nothing to write there.
        var alreadySettled = false
        // Set by the destination's write; the source's write, queued right behind it, does nothing unless it is true.
        var destinationHoldsIt = false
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
        }, then: { written in
            if let refused { return finish(.refused(refused)) }
            guard written || alreadySettled else { return finish(.destinationNotWritten) }
            #if PP_DIRECT
            revokeBinding?()
            #endif
            destinationHoldsIt = true
        })
        // Queued back to back with the destination's write, so no other write to the source runs between the two.
        removeMoved(id, from: source, to: destination, now: now, destinationHoldsIt: { destinationHoldsIt }, then: finish)
    }

    /// The second half: the source without the item.
    private func removeMoved(_ id: UUID, from source: String, to destination: String, now: Date, destinationHoldsIt: @escaping () -> Bool, then done: @escaping (MoveOutcome) -> Void) {
        // Gone from the source by the time this write's turn came (a merge removed it): the move is done all the same.
        var alreadyGone = false
        changeDatabase(at: source, { vault in
            guard destinationHoldsIt() else { return false }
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
            guard let self, destinationHoldsIt() else { return }
            guard written || alreadyGone else { return done(.sourceNotWritten) }
            let row = self.listOrigins.first { $0.value == id && self.listPaths[$0.key] == destination }?.key
            done(.moved(listID: row ?? id))
        })
    }
}
