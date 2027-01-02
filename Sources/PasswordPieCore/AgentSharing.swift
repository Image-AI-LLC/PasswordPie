import Foundation

#if PP_DIRECT
/// What agents may see and ask for in one database: items and folders (with what is in them now, later, and in their
/// subfolders). Ordinary items are hidden by default; crypto wallets are visible by default unless explicitly hidden.
/// Kept in the database's own custom data, under the master key and moving with the file, never in the app's
/// preferences, so an agent that writes preferences (`defaults write`) cannot widen it. See docs/AGENTS.md.
public struct AgentSharing: Equatable, Sendable {
    public static let customDataKey = AgentSharingRecord.customDataKey

    /// Items explicitly marked visible by their KeePass UUID.
    public private(set) var items: Set<UUID> = []
    /// Folders marked visible by their group path below the root group.
    public private(set) var folders: [[String]] = []
    /// True when `customData` contains a record this version cannot decode; fails closed for every item and wallet.
    public private(set) var unreadable = false
    /// When each item and folder was made visible or hidden. Hidden tombstones stay here so that merging an older
    /// copy of the file from another Mac cannot expose an item or wallet again (`AgentSharingRecord.merged`).
    private var states: [AgentSharingRecord.Key: AgentSharingRecord.State] = [:]

    public init() {}

    /// What `customData` says; fails closed when a present record cannot be decoded.
    public init(customData: [String: String]) {
        guard let raw = customData[Self.customDataKey] else { return }
        guard let stored = AgentSharingRecord(text: raw) else {
            unreadable = true
            return
        }
        states = stored.states
        for (key, state) in states where state.shared {
            switch key {
            case .item(let id): items.insert(id)
            case .folder(let path): folders.append(path)
            }
        }
        folders.sort { $0.lexicographicallyPrecedes($1) }
    }

    /// True when no ordinary item or folder is marked visible.
    public var isEmpty: Bool { items.isEmpty && folders.isEmpty }

    /// Writes this into `customData`, or removes the key when no decisions exist. Never overwrites an unreadable record.
    public func write(into customData: inout [String: String]) {
        guard !unreadable else { return }
        guard !states.isEmpty else {
            customData[Self.customDataKey] = nil
            return
        }
        customData[Self.customDataKey] = AgentSharingRecord(states: states).text
    }

    /// True for an ordinary item visible to agents. The Recycle Bin and wallets never count here.
    public func covers(_ entry: VaultEntry) -> Bool {
        guard !unreadable, !entry.trashed, !CryptoWallet.isWallet(entry) else { return false }
        return items.contains(entry.id) || folderCovering(entry.groupPath) != nil
    }

    /// True when a wallet is explicitly hidden from agents (or the record is unreadable).
    public func isWalletHidden(id: UUID) -> Bool {
        unreadable || states[.item(id)]?.shared == false
    }

    /// True when a wallet entry is hidden from agents, trashed, or the record is unreadable.
    public func isWalletHidden(_ entry: VaultEntry) -> Bool {
        guard !entry.trashed, CryptoWallet.isWallet(entry) else { return true }
        return isWalletHidden(id: entry.id)
    }

    /// Wallets in an agent-enabled database are visible to agents by default unless hidden (or the record is unreadable).
    /// Folder visibility never applies to wallets, and wallets are only accessed via the wallet protocol.
    public func allowsWallet(_ entry: VaultEntry) -> Bool {
        !unreadable && !entry.trashed && CryptoWallet.isWallet(entry) && states[.item(entry.id)]?.shared != false
    }

    /// The visible folder that `path` is in, or is.
    public func folderCovering(_ path: [String]) -> [String]? {
        guard !unreadable else { return nil }
        return folders.first { path.count >= $0.count && Array(path.prefix($0.count)) == $0 }
    }

    public func isShared(folder path: [String]) -> Bool { !unreadable && folders.contains(path) }

    public mutating func set(item id: UUID, shared: Bool, at now: Date = Date()) {
        guard !unreadable, items.contains(id) != shared else { return }
        if shared { items.insert(id) } else { items.remove(id) }
        note(.item(id), shared: shared, at: now)
    }

    /// Hides or shows a wallet for agents. Hiding always records a tombstone (`shared: false`), even when the wallet
    /// has never been listed before, so multi-Mac merges keep it hidden.
    public mutating func setWalletHidden(_ id: UUID, hidden: Bool, at now: Date = Date()) {
        guard !unreadable else { return }
        if hidden {
            guard states[.item(id)]?.shared != false else { return }
            items.remove(id)
            note(.item(id), shared: false, at: now)
        } else {
            guard states[.item(id)]?.shared == false else { return }
            items.insert(id)
            note(.item(id), shared: true, at: now)
        }
    }

    public mutating func set(folder path: [String], shared: Bool, at now: Date = Date()) {
        guard !unreadable, !path.isEmpty, folders.contains(path) != shared else { return }
        folders.removeAll { $0 == path }
        if shared {
            folders.append(path)
            folders.sort { $0.lexicographicallyPrecedes($1) }
        }
        note(.folder(path), shared: shared, at: now)
    }

    /// Later than what was said before about the same item, also when the clock says otherwise: this is the newer
    /// decision.
    private mutating func note(_ key: AgentSharingRecord.Key, shared: Bool, at now: Date) {
        let seconds = max(now.timeIntervalSince1970.rounded(), (states[key]?.at ?? 0) + 1)
        states[key] = AgentSharingRecord.State(shared: shared, at: seconds)
    }
}
#endif
