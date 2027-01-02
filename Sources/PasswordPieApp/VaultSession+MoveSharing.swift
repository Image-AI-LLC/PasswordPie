#if PP_DIRECT
import Foundation
import PasswordPieAgent
import PasswordPieCore

// The sharing and standing-permissions half of Move to Another Database… (VaultSession+Move.swift). Direct download only:
// the App Store app links no agent code, so its moves leave both files' sharing records as they are.
extension VaultSession {
    /// What the item's sharing is in the source and becomes in the destination. Shared in the source counts only while
    /// agents may use the source: ticks in a database whose switch is off do not become a share somewhere else.
    static func movedSharing(_ id: UUID, from source: Vault, into customData: [String: String]) -> (agents: MoveAgents, onItsOwn: Bool) {
        let entry = source.entries.first { $0.id == id && !$0.trashed }
        // Wallet visibility never follows a folder or a transfer from a database where it was not visible.
        if let entry, CryptoWallet.isWallet(entry) {
            let allowed = AgentDatabaseAccess(customData: customData).enabled
            guard allowed else { return (.notAllowed(folder: nil), false) }
            let wasVisible = AgentDatabaseAccess(customData: source.customData).enabled
                && AgentSharing(customData: source.customData).allowsWallet(entry)
            return wasVisible ? (.sharedThere, true) : (.notShared, false)
        }
        let wasShared = AgentDatabaseAccess(customData: source.customData).enabled
            && (entry.map(AgentSharing(customData: source.customData).covers) ?? false)
        let allowed = AgentDatabaseAccess(customData: customData).enabled
        let folder = AgentSharing(customData: customData).folderCovering(entry?.groupPath ?? [])
        if !allowed { return (.notAllowed(folder: folder), false) }
        if let folder { return (.sharedByFolder(folder), false) }
        return wasShared ? (.sharedThere, true) : (.notShared, false)
    }

    /// The destination's visibility for the arriving item: matches what `movedSharing` says. For a wallet arriving
    /// hidden (moved from a non-agent database or hidden in the source), records an explicit hide tombstone.
    /// Nothing is written when nothing changes, and a record this version cannot read is left alone.
    static func settleArrivingSharing(_ id: UUID, from source: Vault, into customData: inout [String: String], now: Date) {
        let entry = source.entries.first { $0.id == id && !$0.trashed }
        if let entry, CryptoWallet.isWallet(entry) {
            let decision = movedSharing(id, from: source, into: customData)
            var sharing = AgentSharing(customData: customData)
            guard !sharing.unreadable else { return }
            let shouldHide: Bool
            switch decision.agents {
            case .sharedThere: shouldHide = false
            case .notShared, .notAllowed, .sharedByFolder: shouldHide = true
            }
            guard sharing.isWalletHidden(id: id) != shouldHide else { return }
            sharing.setWalletHidden(id, hidden: shouldHide, at: now)
            sharing.write(into: &customData)
            return
        }
        let onItsOwn = movedSharing(id, from: source, into: customData).onItsOwn
        var sharing = AgentSharing(customData: customData)
        guard !sharing.unreadable, sharing.items.contains(id) != onItsOwn else { return }
        sharing.set(item: id, shared: onItsOwn, at: now)
        sharing.write(into: &customData)
    }

    /// The source's own sharing record for the item marked unshared, and every standing permission of the file that names
    /// it removed, recorded as revoked, as unsharing does. Another item's grants stay.
    static func settleLeavingSharing(_ id: UUID, in customData: inout [String: String], now: Date) {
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
}
#endif
