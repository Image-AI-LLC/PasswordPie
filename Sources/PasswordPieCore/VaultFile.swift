import CryptoKit
import Foundation

public struct VaultWriteError: Error, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// Replaces a KDBX file only after a copy of the previous file is kept and the new bytes open.
public enum VaultFile {
    /// Folder where snapshots, merge backups, damaged copies, and staging files live for `url`.
    /// When `backupDirectory == nil` (macOS default), returns `url.deletingLastPathComponent()`.
    /// When `backupDirectory != nil` (iOS / restricted File Providers), returns a per-path namespaced subdirectory
    /// inside `backupDirectory` so two vaults with the same file name never collide.
    static func backupFolder(for url: URL, in backupDirectory: URL?) -> URL {
        guard let backupDirectory else {
            return url.deletingLastPathComponent()
        }
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
        let tag = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return backupDirectory.appendingPathComponent(tag, isDirectory: true)
    }

    static func ensureBackupFolder(_ folder: URL) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    /// `Passwords.kdbx` becomes `Passwords.kdbx.snapshot`, beside the database (or inside `backupDirectory` when given).
    public static func snapshotURL(for url: URL, backupDirectory: URL? = nil) -> URL {
        guard let backupDirectory else {
            return url.appendingPathExtension("snapshot")
        }
        return backupFolder(for: url, in: backupDirectory)
            .appendingPathComponent(url.lastPathComponent)
            .appendingPathExtension("snapshot")
    }

    /// `keyFile` is the key file's contents, or nil. The new bytes must open with exactly this password and key file.
    public static func replace(
        _ url: URL,
        with data: Data,
        password: String,
        keyFile: Data?,
        expecting vault: Vault,
        backupDirectory: URL? = nil
    ) throws {
        try replace(url, with: data, password: password, keyFile: keyFile, expecting: vault, backupDirectory: backupDirectory, beforeReplace: {})
    }

    /// For a write nobody asked for at that moment: nothing happens unless the file still holds `baseline`, the bytes this
    /// session last read or wrote. The previous file is kept as the snapshot only once that holds.
    public static func replace(
        _ url: URL,
        with data: Data,
        password: String,
        keyFile: Data?,
        expecting vault: Vault,
        baseline: Data,
        backupDirectory: URL? = nil
    ) throws {
        try replace(
            url,
            with: data,
            password: password,
            keyFile: keyFile,
            expecting: vault,
            baseline: baseline,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {}
        )
    }

    static func replace(_ url: URL, with data: Data, password: String, expecting vault: Vault, backupDirectory: URL? = nil) throws {
        try replace(url, with: data, password: password, keyFile: nil, expecting: vault, backupDirectory: backupDirectory)
    }

    static func replace(_ url: URL, with data: Data, password: String, expecting vault: Vault, baseline: Data, backupDirectory: URL? = nil) throws {
        try replace(url, with: data, password: password, keyFile: nil, expecting: vault, baseline: baseline, backupDirectory: backupDirectory)
    }

    /// A non-colliding `Name (KDBX 4).kdbx` path beside a legacy KDBX 3.1 file. Never returns `source` and never
    /// names a file that already exists.
    public static func upgradedKDBX4URL(
        beside source: URL,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        let directory = source.deletingLastPathComponent()
        let stem = source.deletingPathExtension().lastPathComponent
        let base = stem.isEmpty ? "PasswordPie" : stem
        var candidates = ["\(base) (KDBX 4).kdbx"]
        for number in 2..<100 {
            candidates.append("\(base) (KDBX 4) \(number).kdbx")
        }
        for name in candidates {
            let candidate = directory.appendingPathComponent(name)
            if candidate.standardizedFileURL != source.standardizedFileURL && !exists(candidate.path) {
                return candidate
            }
        }
        return directory.appendingPathComponent("\(base) (KDBX 4) \(UUID().uuidString).kdbx")
    }

    /// Creates a new lossless KDBX 4 copy of `vault` at `destinationURL`, verifies read-back, and leaves any original
    /// KDBX 3.1 file untouched. Refuses to overwrite an existing file at `destinationURL`.
    @discardableResult
    public static func createKDBX4Copy(
        from vault: Vault,
        to destinationURL: URL,
        password: String,
        keyFile: Data?,
        kdf: KDFParameters = .default,
        cipher: KDBXOuterCipher? = nil,
        backupDirectory: URL? = nil
    ) throws -> Vault {
        guard writesKDBXFile(destinationURL) else {
            throw VaultWriteError("The upgraded copy must have a .kdbx file extension.")
        }
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            throw VaultWriteError("\(destinationURL.lastPathComponent) already exists, so nothing was overwritten.")
        }
        let data = try KDBX.upgradeToKDBX4(vault: vault, password: password, keyFile: keyFile, kdf: kdf, cipher: cipher)
        var upgraded = try KDBX.load(data: data, password: password, keyFile: keyFile)
        try replace(
            destinationURL,
            with: data,
            password: password,
            keyFile: keyFile,
            expecting: upgraded,
            backupDirectory: backupDirectory
        )
        upgraded.noteFileContents(data)
        return upgraded
    }

    /// Changes a database's keys: a new password, a key file added, replaced or removed. The file is written with the new
    /// keys, opened with them, and only then swapped in, and only while it still holds `baseline`. A failure leaves the file
    /// as it was. Afterwards the snapshot beside it is replaced by the new bytes too: it held the same accounts under the
    /// old keys, and a copy in the same (often synced) folder that opens with the password alone would undo a new key file.
    /// For the same reason the copies kept from before a merge (`keepMergeBackup`) are removed.
    /// Returns the bytes written; `vault` is updated to match them.
    @discardableResult
    public static func rekey(
        _ url: URL,
        vault: inout Vault,
        password: String,
        keyFile: Data?,
        baseline: Data,
        backupDirectory: URL? = nil
    ) throws -> Rekeyed {
        try rekey(url, vault: &vault, password: password, keyFile: keyFile, baseline: baseline, backupDirectory: backupDirectory, beforeReplace: {})
    }

    @discardableResult
    static func rekey(
        _ url: URL,
        vault: inout Vault,
        password: String,
        keyFile: Data?,
        baseline: Data,
        backupDirectory: URL? = nil,
        beforeReplace: () throws -> Void
    ) throws -> Rekeyed {
        guard writesKDBXFile(url) else { throw VaultWriteError("Only a KeePass .kdbx database can change its keys.") }
        var updated = vault
        let data = try KDBX.save(vault: &updated, password: password, keyFile: keyFile)
        try replace(
            url,
            with: data,
            password: password,
            keyFile: keyFile,
            expecting: updated,
            baseline: baseline,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: beforeReplace
        )
        updated.noteFileContents(data)
        vault = updated
        let stale = removeMergeBackups(of: url, backupDirectory: backupDirectory)
        do {
            try refreshSnapshot(of: url, with: data, backupDirectory: backupDirectory)
            return Rekeyed(data: data, snapshotRefreshed: true, staleCopies: stale)
        } catch {
            return Rekeyed(data: data, snapshotRefreshed: false, staleCopies: stale)
        }
    }

    /// What a key change wrote. `snapshotRefreshed` is false when the `.snapshot` beside the database still holds the
    /// old keys; the database itself was changed either way.
    public struct Rekeyed: Equatable, Sendable {
        public let data: Data
        public let snapshotRefreshed: Bool
        /// The copies from before a merge that could not be removed, by name: they still open with the old keys. When the
        /// folder could not be listed, the one name is the prefix of those copies followed by `*`.
        public let staleCopies: [String]
    }

    private static func writesKDBXFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "kdbx"
    }

    /// Writes the snapshot through a staging file, so a failure leaves the previous snapshot whole.
    private static func refreshSnapshot(of url: URL, with data: Data, backupDirectory: URL? = nil) throws {
        if let backupDirectory {
            try ensureBackupFolder(backupFolder(for: url, in: backupDirectory))
        }
        let snapshot = snapshotURL(for: url, backupDirectory: backupDirectory)
        let staging = snapshot.appendingPathExtension("incoming")
        try data.write(to: staging, options: .atomic)
        try restrict(staging)
        if FileManager.default.fileExists(atPath: snapshot.path) {
            _ = try FileManager.default.replaceItemAt(snapshot, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: snapshot)
        }
        try restrict(snapshot)
    }

    /// Opens any vault. A `.kdbx` file with damaged XML opens from repaired text and is then rewritten, with the exact
    /// bytes that were decoded kept in a backup no later save touches. The rewrite happens only if the file still
    /// holds those bytes, so a newer version that sync delivered meanwhile stays. `.snapshot` is left as it was: it may
    /// be the last copy from before the damage. Any other file name (or a legacy KDBX 3.1 file) is never rewritten.
    public static func openRecovering(url: URL, password: String, keyFile: Data?, backupDirectory: URL? = nil) throws -> Vault {
        try openRecovering(url: url, password: password, keyFile: keyFile, backupDirectory: backupDirectory, beforeReplace: {})
    }

    static func openRecovering(url: URL, password: String, backupDirectory: URL? = nil) throws -> Vault {
        try openRecovering(url: url, password: password, keyFile: nil, backupDirectory: backupDirectory)
    }

    static func openRecovering(
        url: URL,
        password: String,
        keyFile: Data? = nil,
        backupDirectory: URL? = nil,
        beforeReplace: () throws -> Void
    ) throws -> Vault {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return try VaultFormat.load(url: url, password: password, keyFile: keyFile)
        }
        let decoded = try readVaultBytes(at: url, coordinated: backupDirectory != nil)
        var vault = try VaultFormat.load(data: decoded, password: password, keyFile: keyFile, fileName: url.lastPathComponent)
        vault.noteFileContents(decoded)
        guard let recovery = vault.recovery else { return vault }
        let name = url.lastPathComponent
        guard VaultFormat.writesKDBX(url), !vault.isLegacyKDBX3 else {
            vault.recoveryNotice = "\(name) has damaged XML and was opened from a repaired copy in memory. The file was not changed.\n\n\(recovery.summary)"
            return vault
        }
        #if !os(macOS)
        // Legacy Foundation.XMLDocument replay is macOS-only; keep unverified repairs in memory on iOS.
        vault.recoveryNotice = "\(name) has damaged XML and was opened from a repaired copy in memory. The file was not changed.\n\n\(recovery.summary)"
        return vault
        #else
        do {
            let backup = try keepDamagedCopy(decoded, of: url, backupDirectory: backupDirectory)
            var healed = vault
            healed.recovery = nil
            let data = try KDBX.save(vault: &healed, password: password, keyFile: keyFile)
            try replace(
                url,
                with: data,
                password: password,
                keyFile: keyFile,
                expecting: healed,
                baseline: decoded,
                backupDirectory: backupDirectory,
                beforeReplace: beforeReplace
            )
            vault = healed
            vault.noteFileContents(data)
            vault.recoveryNotice = "Repaired \(name). The damaged file was kept as \(backup.lastPathComponent).\n\n\(recovery.summary)"
        } catch {
            let reason = (error as? VaultWriteError)?.description ?? error.localizedDescription
            vault.recoveryNotice = "\(name) has damaged XML and was opened from a repaired copy in memory. The file was not changed: \(reason)\n\n\(recovery.summary)"
        }
        return vault
        #endif
    }

    static func replace(
        _ url: URL,
        with data: Data,
        password: String,
        keyFile: Data? = nil,
        expecting expected: Vault,
        baseline: Data? = nil,
        keepingSnapshot: Bool = false,
        backupDirectory: URL? = nil,
        forMerging: Bool = false,
        beforeSnapshotCommit: () throws -> Void = {},
        beforeReplace: () throws -> Void,
        afterCommit: () throws -> Void = {},
        exchange: (URL, URL) -> Int32 = { renamex_np($0.path, $1.path, UInt32(RENAME_SWAP)) }
    ) throws {
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: url.path)
        if baseline != nil, !exists {
            throw VaultWriteError("The database is no longer on disk.")
        }
        if let baseline, keepingSnapshot, try readVaultBytes(at: url, coordinated: backupDirectory != nil) != baseline {
            throw changedOnDisk
        }
        let storageFolder = backupFolder(for: url, in: backupDirectory)
        if backupDirectory != nil {
            try ensureBackupFolder(storageFolder)
        }
        if exists, baseline == nil || keepingSnapshot {
            try copySnapshot(of: url, backupDirectory: backupDirectory, beforeCommit: beforeSnapshotCommit)
            if backupDirectory == nil {
                try restrict(url)
            }
        }
        let temp = storageFolder
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).passwordpie-write")
        var consumed = false
        defer {
            if !consumed, manager.fileExists(atPath: temp.path) {
                try? manager.removeItem(at: temp)
            }
        }
        try data.write(to: temp, options: .atomic)
        try restrict(temp)
        let loaded: Vault
        do {
            loaded = try KDBX.load(data: Data(contentsOf: temp), password: password, keyFile: keyFile)
        } catch {
            throw refused(error, existed: exists)
        }
        // A save moves an entry the model dropped into the recycle bin, so the file may hold more trashed entries.
        let expectedIDs = Set(expected.entries.map(\.id))
        var found = loaded
        found.entries.removeAll { $0.trashed && !expectedIDs.contains($0.id) }
        guard contentKeys(found) == contentKeys(expected) else {
            throw VaultWriteError("The saved database did not contain the same accounts, so the original file was kept.")
        }
        if let wanted = expected.preserve, let actual = loaded.preserve {
            guard wanted.binaryPayloads == actual.binaryPayloads,
                  let wantedRoot = wanted.document.rootElement(), let actualRoot = actual.document.rootElement(),
                  canonicalTree(wantedRoot) == canonicalTree(actualRoot) else {
                throw VaultWriteError("The saved database read back differently from what was saved, so the original file was kept.")
            }
        }
        try beforeReplace()
        if backupDirectory != nil {
            let reference: Data?
            if exists {
                reference = try baseline ?? Data(contentsOf: snapshotURL(for: url, backupDirectory: backupDirectory))
            } else {
                reference = nil
            }
            try commitCoordinatedInPlace(
                stagedTemp: temp,
                to: url,
                exists: exists,
                reference: reference,
                forMerging: forMerging
            )
            // `temp` stays in `backupDirectory` and is removed by defer.
        } else if exists {
            let reference = try baseline ?? Data(contentsOf: snapshotURL(for: url))
            if try commitBySwap(temp: temp, url: url, reference: reference, keepTemp: &consumed, exchange: exchange) {
                // `temp` now holds the old file, and the defer removes it.
            } else {
                guard try Data(contentsOf: url) == reference else { throw changedOnDisk }
                _ = try manager.replaceItemAt(url, withItemAt: temp)
                consumed = true
            }
        } else {
            try manager.moveItem(at: temp, to: url)
            consumed = true
        }
        // The new file is in place. Nothing after this line can be a failed save. It was written 0600 before the commit,
        // so a failure here cannot leave it looser than that.
        do {
            try afterCommit()
            try restrict(url)
        } catch {
            return
        }
    }

    static func readVaultBytes(at url: URL, coordinated: Bool) throws -> Data {
        guard coordinated else {
            return try Data(contentsOf: url)
        }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            readResult = Result { try Data(contentsOf: coordinatedURL) }
        }
        if let coordinationError {
            throw coordinationError
        }
        guard let readResult else {
            throw VaultWriteError("The database could not be read through file coordination.")
        }
        return try readResult.get()
    }

    /// Commits already-verified bytes from `stagedTemp` directly to `url` through `NSFileCoordinator`, without creating
    /// sibling files in `url.deletingLastPathComponent()` and without cross-device `renamex_np`.
    private static func commitCoordinatedInPlace(
        stagedTemp: URL,
        to url: URL,
        exists: Bool,
        reference: Data?,
        forMerging: Bool
    ) throws {
        let verifiedBytes = try Data(contentsOf: stagedTemp)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?
        let options: NSFileCoordinator.WritingOptions = forMerging ? .forMerging : .forReplacing
        coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError) { coordinatedURL in
            do {
                if exists {
                    if let reference {
                        let currentOnDisk = try Data(contentsOf: coordinatedURL)
                        guard currentOnDisk == reference else {
                            throw changedOnDisk
                        }
                    }
                } else if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                    throw changedOnDisk
                }
                try verifiedBytes.write(to: coordinatedURL, options: [])
            } catch {
                writeError = error
            }
        }
        if let writeError {
            throw writeError
        }
        if let coordinationError {
            throw coordinationError
        }
    }

    static let changedOnDisk = VaultWriteError("The database changed on disk during the save. The original file was kept.")

    /// Exchanges the two files in one step, so a writer cannot land between the comparison and the replace. What came out
    /// is compared afterwards, and put back if it was not what this session expected. False where the volume cannot swap.
    private static func commitBySwap(
        temp: URL,
        url: URL,
        reference: Data,
        keepTemp: inout Bool,
        exchange: (URL, URL) -> Int32
    ) throws -> Bool {
        guard exchange(temp, url) == 0 else {
            if errno == ENOTSUP || errno == EINVAL { return false }
            throw VaultWriteError("The database could not be replaced (\(errno)).")
        }
        if (try? Data(contentsOf: temp)) == reference { return true }
        guard exchange(temp, url) == 0 else {
            // `temp` is now the only copy of the other writer's version, so it must outlive this call.
            keepTemp = true
            throw VaultWriteError("The database changed on disk during the save, and the other version is at \(temp.lastPathComponent).")
        }
        throw changedOnDisk
    }

    // MARK: Read-back

    /// One line per account, sorted, covering everything the model can change.
    private static func contentKeys(_ vault: Vault) -> [[String]] {
        vault.entries.map { entry in
            // A trashed entry stays wherever the bin is, and the reader drops these same path segments.
            let path = entry.trashed ? [] : entry.groupPath.filter {
                !$0.isEmpty && $0.caseInsensitiveCompare("Recycle Bin") != .orderedSame
            }
            let fields = entry.fields.filter { !$0.key.isEmpty }.map { "\($0.protected)\u{1F}\($0.key)\u{1F}\($0.value)" }.sorted()
            return [entry.id.uuidString, String(entry.trashed), entry.tags, path.joined(separator: "\u{1F}")] + fields
        }.sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// The whole decrypted document, history and metadata included. Whitespace between elements does not count.
    private static func canonicalTree(_ element: XMLTreeElement) -> [String] {
        let attributes = (element.attributes ?? []).map { "\($0.name ?? "")=\($0.stringValue ?? "")" }.sorted()
        var lines = ["<\(element.name ?? "") \(attributes.joined(separator: " "))"]
        let children = element.children ?? []
        let hasElements = children.contains { $0.kind == .element }
        var pendingText = ""
        func flushText() {
            guard !pendingText.isEmpty else { return }
            if !hasElements || !pendingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("=\(pendingText)")
            }
            pendingText = ""
        }
        for child in children {
            if child.kind == .text {
                pendingText += child.stringValue ?? ""
                continue
            }
            flushText()
            if let nested = child as? XMLTreeElement {
                lines += canonicalTree(nested)
            } else if child.kind == .comment {
                lines.append("!\(child.stringValue ?? "")")
            }
        }
        flushText()
        lines.append(">")
        return lines
    }

    // MARK: Damaged files

    /// Written from the decoded bytes, not by copying the path, so it holds what was repaired even if the file just
    /// changed, and a symlink cannot make the backup point back at the live file. A repeat open reuses an equal backup.
    private static func keepDamagedCopy(_ bytes: Data, of url: URL, backupDirectory: URL? = nil) throws -> URL {
        let manager = FileManager.default
        let folder = backupFolder(for: url, in: backupDirectory)
        if backupDirectory != nil {
            try ensureBackupFolder(folder)
        }
        let prefix = "\(url.lastPathComponent).damaged-"
        for name in try manager.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(prefix) {
            let existing = folder.appendingPathComponent(name)
            if (try? Data(contentsOf: existing)) == bytes { return existing }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var backup = folder.appendingPathComponent(prefix + formatter.string(from: Date()))
        if manager.fileExists(atPath: backup.path) {
            backup = folder.appendingPathComponent(prefix + UUID().uuidString)
        }
        try bytes.write(to: backup, options: .withoutOverwriting)
        try restrict(backup)
        guard try Data(contentsOf: backup) == bytes else {
            throw VaultWriteError("The backup of the damaged file did not match it.")
        }
        return backup
    }

    private static func copySnapshot(of url: URL, backupDirectory: URL? = nil, beforeCommit: () throws -> Void) throws {
        let manager = FileManager.default
        if let backupDirectory {
            try ensureBackupFolder(backupFolder(for: url, in: backupDirectory))
        }
        let snapshot = snapshotURL(for: url, backupDirectory: backupDirectory)
        let staging = snapshot.appendingPathExtension("incoming")
        if manager.fileExists(atPath: staging.path) {
            try manager.removeItem(at: staging)
        }
        var consumed = false
        defer {
            if !consumed, manager.fileExists(atPath: staging.path) { try? manager.removeItem(at: staging) }
        }
        if backupDirectory != nil {
            let bytes = try readVaultBytes(at: url, coordinated: true)
            try bytes.write(to: staging, options: .atomic)
        } else {
            try manager.copyItem(at: url, to: staging)
        }
        try restrict(staging)
        try beforeCommit()
        if manager.fileExists(atPath: snapshot.path) {
            _ = try manager.replaceItemAt(snapshot, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: snapshot)
        }
        consumed = true
        try restrict(snapshot)
    }

    static func restrict(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func refused(_ error: Error, existed: Bool) -> VaultWriteError {
        let reason = (error as? KDBXError)?.description ?? "The new database could not be read."
        if existed {
            return VaultWriteError("The new database could not be read back, so the original file was kept. \(reason)")
        }
        return VaultWriteError("The new database could not be read back, so it was not saved. \(reason)")
    }
}
