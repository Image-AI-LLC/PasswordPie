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
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        let digest = SHA256.hash(data: Data(resolved.utf8))
        let tag = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return backupDirectory.appendingPathComponent(tag, isDirectory: true)
    }

    static func ensureBackupFolder(_ folder: URL) throws {
        let manager = FileManager.default
        var info = stat()
        if lstat(folder.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                throw VaultWriteError("The backup folder is not a regular directory.")
            }
            guard chmod(folder.path, 0o700) == 0 else {
                throw VaultWriteError("The backup folder permissions could not be restricted (\(errno)).")
            }
            return
        }
        guard errno == ENOENT else {
            throw VaultWriteError("The backup folder could not be inspected (\(errno)).")
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw VaultWriteError("The backup folder is not a regular directory.")
        }
        guard chmod(folder.path, 0o700) == 0 else {
            throw VaultWriteError("The backup folder permissions could not be restricted (\(errno)).")
        }
    }

    static func pathExistsOrSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    static func isSymlink(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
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

    static func replace(_ url: URL, with data: Data, password: String, expecting vault: Vault) throws {
        try replace(url, with: data, password: password, keyFile: nil, expecting: vault)
    }

    static func replace(_ url: URL, with data: Data, password: String, expecting vault: Vault, baseline: Data) throws {
        try replace(url, with: data, password: password, keyFile: nil, expecting: vault, baseline: baseline)
    }

    /// A non-colliding `Name (KDBX 4).kdbx` path beside a legacy KDBX 3.1 file. Never returns `source` and never
    /// names a file that already exists.
    public static func upgradedKDBX4URL(
        beside source: URL,
        exists: (String) -> Bool = { var info = stat(); return lstat($0, &info) == 0 }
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

    /// Creates a new lossless KDBX 4 copy of a KDBX 3.1 `vault` at `destinationURL`, verifies read-back, and leaves any
    /// original KDBX 3.1 file untouched. Refuses to overwrite an existing file or symbolic link at `destinationURL`.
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
        try createKDBX4Copy(
            from: vault,
            to: destinationURL,
            password: password,
            keyFile: keyFile,
            kdf: kdf,
            cipher: cipher,
            backupDirectory: backupDirectory,
            beforeReplace: {}
        )
    }

    @discardableResult
    static func createKDBX4Copy(
        from vault: Vault,
        to destinationURL: URL,
        password: String,
        keyFile: Data?,
        kdf: KDFParameters = .default,
        cipher: KDBXOuterCipher? = nil,
        backupDirectory: URL? = nil,
        beforeReplace: () throws -> Void
    ) throws -> Vault {
        guard writesKDBXFile(destinationURL) else {
            throw VaultWriteError("The upgraded copy must have a .kdbx file extension.")
        }
        guard !pathExistsOrSymlink(destinationURL) else {
            throw VaultWriteError("\(destinationURL.lastPathComponent) already exists, so nothing was overwritten.")
        }
        let data = try KDBX.upgradeToKDBX4(vault: vault, password: password, keyFile: keyFile, kdf: kdf, cipher: cipher)
        var upgraded = try KDBX.load(data: data, password: password, keyFile: keyFile)
        do {
            try replace(
                destinationURL,
                with: data,
                password: password,
                keyFile: keyFile,
                expecting: upgraded,
                backupDirectory: backupDirectory,
                createOnly: true,
                beforeReplace: beforeReplace
            )
        } catch let error as VaultWriteError where error == changedOnDisk {
            throw VaultWriteError("\(destinationURL.lastPathComponent) already exists, so nothing was overwritten.")
        }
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
        var stale = removeMergeBackups(of: url, backupDirectory: backupDirectory)
        if backupDirectory != nil {
            stale.append(contentsOf: siblingStaleCopies(of: url))
        }
        do {
            try refreshSnapshot(of: url, with: data, backupDirectory: backupDirectory)
            return Rekeyed(data: data, snapshotRefreshed: true, staleCopies: stale)
        } catch {
            return Rekeyed(data: data, snapshotRefreshed: false, staleCopies: stale)
        }
    }

    /// Read-only check for pre-existing sibling backups in `url`'s own directory when `rekey` uses `backupDirectory`.
    private static func siblingStaleCopies(of url: URL) -> [String] {
        let parent = url.deletingLastPathComponent()
        let snapshotName = "\(url.lastPathComponent).snapshot"
        let prefix = mergeBackupPrefix(for: url)
        if let listed = try? FileManager.default.contentsOfDirectory(atPath: parent.path) {
            return listed.filter { $0 == snapshotName || $0.hasPrefix(prefix) }.sorted()
        }
        var found: [String] = []
        if pathExistsOrSymlink(parent.appendingPathComponent(snapshotName)) {
            found.append(snapshotName)
        }
        found.append("\(prefix)*")
        return found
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

    static func openRecovering(url: URL, password: String) throws -> Vault {
        try openRecovering(url: url, password: password, keyFile: nil)
    }

    static func openRecovering(
        url: URL,
        password: String,
        keyFile: Data? = nil,
        backupDirectory: URL? = nil,
        beforeReplace: () throws -> Void,
        coordinatedWriter: (Int32, Data) throws -> Void = { try writeAll(fd: $0, bytes: $1) }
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
                recoveryCopyPath: backup.path,
                beforeReplace: beforeReplace,
                coordinatedWriter: coordinatedWriter
            )
            vault = healed
            vault.noteFileContents(data)
            vault.recoveryNotice = "Repaired \(name). The damaged file was kept as \(backup.lastPathComponent).\n\n\(recovery.summary)"
        } catch {
            let reason = (error as? VaultWriteError)?.description ?? error.localizedDescription
            if reason.hasPrefix(rollbackFailedPrefix) || reason.hasPrefix(concurrentInPlaceWritePrefix) {
                vault.recoveryNotice = "\(name) has damaged XML and was opened from a repaired copy in memory. The file may have been partially overwritten: \(reason)\n\n\(recovery.summary)"
            } else {
                vault.recoveryNotice = "\(name) has damaged XML and was opened from a repaired copy in memory. The file was not changed: \(reason)\n\n\(recovery.summary)"
            }
        }
        return vault
        #endif
    }

    static func isLegacyKDBX3Header(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        var bytes = [UInt8](repeating: 0, count: 12)
        data.copyBytes(to: &bytes, count: 12)
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }
        return u32(0) == 0x9AA2D903 && u32(4) == 0xB54BFB67 && (u32(8) & 0xFFFF0000) == 0x00030000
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
        recoveryCopyPath: String? = nil,
        createOnly: Bool = false,
        forMerging: Bool = false,
        beforeSnapshotCommit: () throws -> Void = {},
        beforeReplace: () throws -> Void,
        afterCommit: () throws -> Void = {},
        exchange: (URL, URL) -> Int32 = { renamex_np($0.path, $1.path, UInt32(RENAME_SWAP)) },
        exclusiveRename: (URL, URL) -> Int32 = { renamex_np($0.path, $1.path, UInt32(RENAME_EXCL)) },
        coordinatedWriter: (Int32, Data) throws -> Void = { try writeAll(fd: $0, bytes: $1) },
        coordinatedReader: (Int32) throws -> Data = { try readAll(fd: $0) }
    ) throws {
        let manager = FileManager.default
        if isSymlink(url) {
            if createOnly {
                throw changedOnDisk
            }
            throw VaultWriteError("The database path is a symbolic link, so nothing was changed.")
        }
        let exists = pathExistsOrSymlink(url)
        if createOnly, exists {
            throw changedOnDisk
        }
        if baseline != nil, !exists {
            throw VaultWriteError("The database is no longer on disk.")
        }
        let legacyReadOnly = KDBXError.unsupported("KDBX 3.1 databases are read-only. Create a KDBX 4 copy to save changes.")
        if isLegacyKDBX3Header(data) || expected.isLegacyKDBX3 {
            throw legacyReadOnly
        }
        if let baseline, isLegacyKDBX3Header(baseline) {
            throw legacyReadOnly
        }
        if exists {
            let existingHeader = try readVaultBytes(at: url, coordinated: backupDirectory != nil, noFollow: true, maxBytes: 12)
            if isLegacyKDBX3Header(existingHeader) {
                throw legacyReadOnly
            }
        }
        if let baseline, keepingSnapshot, try readVaultBytes(at: url, coordinated: backupDirectory != nil, noFollow: true) != baseline {
            throw changedOnDisk
        }
        let storageFolder = backupFolder(for: url, in: backupDirectory)
        if backupDirectory != nil {
            try ensureBackupFolder(storageFolder)
        }
        let wroteSnapshot = exists && (baseline == nil || keepingSnapshot)
        var snapshotBytes: Data?
        if wroteSnapshot {
            snapshotBytes = try copySnapshot(of: url, backupDirectory: backupDirectory, beforeCommit: beforeSnapshotCommit)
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
        let stagedBytes = try Data(contentsOf: temp)
        let loaded: Vault
        do {
            loaded = try KDBX.load(data: stagedBytes, password: password, keyFile: keyFile)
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
            let reference: Data? = exists ? (baseline ?? snapshotBytes) : nil
            let recoveryPath = recoveryCopyPath ?? (wroteSnapshot ? snapshotURL(for: url, backupDirectory: backupDirectory).path : nil)
            try commitCoordinatedInPlace(
                bytes: stagedBytes,
                to: url,
                exists: exists,
                createOnly: createOnly,
                reference: reference,
                forMerging: forMerging,
                recoveryPath: recoveryPath,
                writer: coordinatedWriter,
                reader: coordinatedReader
            )
            // `temp` stays in `backupDirectory` and is removed by defer.
        } else if createOnly {
            try commitCreateOnly(temp: temp, url: url, keepTemp: &consumed, exclusiveRename: exclusiveRename)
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

    static func readVaultBytes(at url: URL, coordinated: Bool, noFollow: Bool = false, maxBytes: Int? = nil) throws -> Data {
        func readFile(at target: URL) throws -> Data {
            guard noFollow || maxBytes != nil else {
                return try Data(contentsOf: target)
            }
            let fd = open(target.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else {
                if errno == ELOOP {
                    throw VaultWriteError("The database path is a symbolic link, so nothing was changed.")
                }
                throw VaultWriteError("The database could not be read (\(errno)).")
            }
            defer { _ = close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                throw VaultWriteError("The database path is not a regular file, so nothing was changed.")
            }
            return try readAll(fd: fd, maxBytes: maxBytes)
        }
        guard coordinated else {
            return try readFile(at: url)
        }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            readResult = Result { try readFile(at: coordinatedURL) }
        }
        if let coordinationError {
            throw coordinationError
        }
        guard let readResult else {
            throw VaultWriteError("The database could not be read through file coordination.")
        }
        return try readResult.get()
    }

    static let rollbackFailedPrefix = "The database write failed and restoring the previous bytes failed."
    static let concurrentInPlaceWritePrefix = "Another process modified the database in place during the save."

    private static func concurrentInPlaceWriteError(recoveryPath: String?) -> VaultWriteError {
        if let recoveryPath {
            return VaultWriteError("\(concurrentInPlaceWritePrefix) The previous copy is kept at \(recoveryPath).")
        }
        return VaultWriteError(concurrentInPlaceWritePrefix)
    }

    private static func pathMatches(_ path: String, descriptor info: stat) -> Bool {
        var pathInfo = stat()
        return lstat(path, &pathInfo) == 0
            && (pathInfo.st_mode & S_IFMT) == S_IFREG
            && pathInfo.st_dev == info.st_dev
            && pathInfo.st_ino == info.st_ino
    }

    /// Commits already-verified bytes directly to `url` through `NSFileCoordinator`, without creating sibling files
    /// in `url.deletingLastPathComponent()` and without cross-device `renamex_np`.
    /// New files are created exclusively with `0o600` (`O_CREAT | O_EXCL | O_NOFOLLOW`). Existing files are updated on
    /// the same open descriptor without upfront `O_TRUNC` and rolled back if writing, truncating, or `fsync` fails; the
    /// path is re-checked against `(st_dev, st_ino)` so a non-coordinated atomic rename never reports false success.
    private static func commitCoordinatedInPlace(
        bytes: Data,
        to url: URL,
        exists: Bool,
        createOnly: Bool,
        reference: Data?,
        forMerging: Bool,
        recoveryPath: String?,
        writer: (Int32, Data) throws -> Void,
        reader: (Int32) throws -> Data
    ) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var writeError: Error?
        let options: NSFileCoordinator.WritingOptions = forMerging ? .forMerging : []
        coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError) { coordinatedURL in
            do {
                if createOnly || !exists {
                    let fd = open(coordinatedURL.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                    guard fd >= 0 else {
                        if errno == EEXIST { throw changedOnDisk }
                        if errno == ELOOP { throw VaultWriteError("The database path is a symbolic link, so nothing was changed.") }
                        throw VaultWriteError("The database could not be created (\(errno)).")
                    }
                    var info = stat()
                    guard fstat(fd, &info) == 0 else {
                        let savedErrno = errno
                        _ = unlink(coordinatedURL.path)
                        _ = close(fd)
                        throw VaultWriteError("The database could not be inspected (\(savedErrno)).")
                    }
                    var succeeded = false
                    var stillOwnsPath = true
                    defer {
                        if !succeeded && stillOwnsPath && pathMatches(coordinatedURL.path, descriptor: info) {
                            _ = unlink(coordinatedURL.path)
                        }
                        _ = close(fd)
                    }
                    _ = fchmod(fd, 0o600)
                    try writer(fd, bytes)
                    guard fsync(fd) == 0 else {
                        throw VaultWriteError("The database could not be flushed to disk (\(errno)).")
                    }
                    let committed = try reader(fd)
                    guard pathMatches(coordinatedURL.path, descriptor: info) else {
                        stillOwnsPath = false
                        throw changedOnDisk
                    }
                    guard committed == bytes else {
                        stillOwnsPath = false
                        throw concurrentInPlaceWriteError(recoveryPath: nil)
                    }
                    succeeded = true
                } else {
                    let fd = open(coordinatedURL.path, O_RDWR | O_NOFOLLOW)
                    guard fd >= 0 else {
                        if errno == ELOOP { throw VaultWriteError("The database path is a symbolic link, so nothing was changed.") }
                        if errno == ENOENT { throw changedOnDisk }
                        throw VaultWriteError("The database could not be opened for update (\(errno)).")
                    }
                    defer { _ = close(fd) }
                    var info = stat()
                    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                        throw VaultWriteError("The database path is not a regular file, so nothing was changed.")
                    }
                    guard info.st_nlink == 1 else {
                        throw VaultWriteError("The database file has multiple hard links and cannot be updated safely in place.")
                    }
                    guard pathMatches(coordinatedURL.path, descriptor: info) else {
                        throw changedOnDisk
                    }
                    let original = try reader(fd)
                    if isLegacyKDBX3Header(original) {
                        throw KDBXError.unsupported("KDBX 3.1 databases are read-only. Create a KDBX 4 copy to save changes.")
                    }
                    if let reference, original != reference {
                        throw changedOnDisk
                    }
                    guard lseek(fd, 0, SEEK_SET) == 0 else {
                        throw VaultWriteError("The database could not be rewritten (\(errno)).")
                    }
                    do {
                        try writer(fd, bytes)
                        let writtenNow = try reader(fd)
                        guard pathMatches(coordinatedURL.path, descriptor: info) else {
                            throw changedOnDisk
                        }
                        let expectedNow: Bool
                        if bytes.count >= original.count {
                            expectedNow = writtenNow == bytes
                        } else {
                            expectedNow = writtenNow.count == original.count
                                && writtenNow.prefix(bytes.count) == bytes
                                && writtenNow.suffix(original.count - bytes.count) == original.suffix(original.count - bytes.count)
                        }
                        guard expectedNow else {
                            throw concurrentInPlaceWriteError(recoveryPath: recoveryPath)
                        }
                        guard ftruncate(fd, Int64(bytes.count)) == 0 else {
                            throw VaultWriteError("The database could not be truncated to its new size (\(errno)).")
                        }
                        guard fsync(fd) == 0 else {
                            throw VaultWriteError("The database could not be flushed to disk (\(errno)).")
                        }
                        let committed = try reader(fd)
                        guard pathMatches(coordinatedURL.path, descriptor: info) else {
                            throw changedOnDisk
                        }
                        guard committed == bytes else {
                            throw concurrentInPlaceWriteError(recoveryPath: recoveryPath)
                        }
                    } catch {
                        if let writeErr = error as? VaultWriteError,
                           writeErr == changedOnDisk || writeErr.description.hasPrefix(concurrentInPlaceWritePrefix) {
                            throw writeErr
                        }
                        guard pathMatches(coordinatedURL.path, descriptor: info) else {
                            throw changedOnDisk
                        }
                        var rollbackOK = lseek(fd, 0, SEEK_SET) == 0
                        if rollbackOK, bytes.count > original.count {
                            rollbackOK = ftruncate(fd, Int64(original.count)) == 0
                        }
                        if rollbackOK {
                            do {
                                try writeAll(fd: fd, bytes: original)
                                rollbackOK = ftruncate(fd, Int64(original.count)) == 0 && fsync(fd) == 0
                            } catch {
                                rollbackOK = false
                            }
                        }
                        if !rollbackOK {
                            if let recoveryPath {
                                throw VaultWriteError("\(rollbackFailedPrefix) The previous copy is kept at \(recoveryPath).")
                            }
                            throw VaultWriteError(rollbackFailedPrefix)
                        }
                        throw error
                    }
                }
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

    private static func commitCreateOnly(
        temp: URL,
        url: URL,
        keepTemp: inout Bool,
        exclusiveRename: (URL, URL) -> Int32
    ) throws {
        if exclusiveRename(temp, url) == 0 {
            keepTemp = true
            return
        }
        if errno == EEXIST {
            throw changedOnDisk
        }
        if errno == ENOTSUP || errno == EINVAL {
            if link(temp.path, url.path) == 0 {
                // Defer removes `temp`, leaving only the newly linked `url`.
                return
            }
            if errno == EEXIST {
                throw changedOnDisk
            }
            throw VaultWriteError("The database could not be created (\(errno)).")
        }
        throw VaultWriteError("The database could not be created (\(errno)).")
    }

    private static func readAll(fd: Int32, maxBytes: Int? = nil) throws -> Data {
        guard lseek(fd, 0, SEEK_SET) == 0 else {
            throw VaultWriteError("The database could not be read (\(errno)).")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let toRead: Int
            if let maxBytes {
                let remaining = maxBytes - data.count
                guard remaining > 0 else { return data }
                toRead = min(buffer.count, remaining)
            } else {
                toRead = buffer.count
            }
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base, toRead)
            }
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw VaultWriteError("The database could not be read (\(errno)).")
            }
        }
    }

    static func writeAll(fd: Int32, bytes: Data) throws {
        guard !bytes.isEmpty else { return }
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if count > 0 {
                    written += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    throw VaultWriteError("The database could not be written (\(errno)).")
                }
            }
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

    @discardableResult
    private static func copySnapshot(of url: URL, backupDirectory: URL? = nil, beforeCommit: () throws -> Void) throws -> Data? {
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
        let capturedBytes: Data?
        if backupDirectory != nil {
            let bytes = try readVaultBytes(at: url, coordinated: true, noFollow: true)
            try bytes.write(to: staging, options: .atomic)
            capturedBytes = bytes
        } else {
            try manager.copyItem(at: url, to: staging)
            capturedBytes = nil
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
        return capturedBytes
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
