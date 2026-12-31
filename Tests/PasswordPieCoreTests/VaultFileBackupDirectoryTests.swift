import Foundation
@testable import PasswordPieCore
import XCTest

final class VaultFileBackupDirectoryTests: XCTestCase {
    private var rootDirectory: URL!
    private var readOnlyDirectory: URL!
    private var backupDirectory: URL!

    override func setUpWithError() throws {
        rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-backup-dir-\(UUID().uuidString)", isDirectory: true)
        readOnlyDirectory = rootDirectory.appendingPathComponent("readonly-parent", isDirectory: true)
        backupDirectory = rootDirectory.appendingPathComponent("private-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let readOnlyDirectory {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDirectory.path)
        }
        if let rootDirectory {
            try? FileManager.default.removeItem(at: rootDirectory)
        }
    }

    func testReplaceInReadOnlyParentDirectorySucceedsWithBackupDirectoryAndCreatesZeroSiblings() throws {
        let url = readOnlyDirectory.appendingPathComponent("Passwords.kdbx")
        var v1 = makeVault(name: "V1", title: "Alpha", password: "pw1")
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        // Lock down the parent directory so ANY sibling file creation fails with EACCES.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)

        var v2 = v1
        v2.entries[0].password = "pw2"
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")

        // Without backupDirectory, macOS sibling write must fail because parent dir is read-only.
        XCTAssertThrowsError(try VaultFile.replace(url, with: bytes2, password: "secret", keyFile: nil, expecting: v2))

        // With backupDirectory, coordinated in-place write succeeds with ZERO sibling files!
        try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            backupDirectory: backupDirectory
        )

        let siblings = try FileManager.default.contentsOfDirectory(atPath: readOnlyDirectory.path)
        XCTAssertEqual(siblings, ["Passwords.kdbx"], "Zero sibling files may be created beside the target .kdbx")

        let reloaded = try KDBX.load(data: Data(contentsOf: url), password: "secret")
        XCTAssertEqual(reloaded.entries.first?.password, "pw2")

        let snapshotURL = VaultFile.snapshotURL(for: url, backupDirectory: backupDirectory)
        XCTAssertTrue(snapshotURL.path.hasPrefix(backupDirectory.path))
        XCTAssertEqual(try Data(contentsOf: snapshotURL), bytes1)
        XCTAssertEqual(try mode(snapshotURL), 0o600)

        // No leftover staging temp files inside backupDirectory.
        let backupFolder = snapshotURL.deletingLastPathComponent()
        let leftover = try FileManager.default.contentsOfDirectory(atPath: backupFolder.path)
            .filter { $0.contains(".passwordpie-write") }
        XCTAssertTrue(leftover.isEmpty)
    }

    func testSaveMergeInReadOnlyParentDirectoryStoresSnapshotAndMergeBackupInBackupDirectory() throws {
        let url = readOnlyDirectory.appendingPathComponent("Passwords.kdbx")
        let bank = MergeItem(0xB1, "Bank", password: "old")
        let mail = MergeItem(0xB2, "Mail", password: "mail-v1")
        try MergeCopy(items: [bank, mail]).data().write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        var mine = try VaultFile.openRecovering(url: url, password: "secret", keyFile: nil, backupDirectory: backupDirectory)
        let ours = try XCTUnwrap(mine.fileBaseline)

        // Simulate another device replacing the file in place (same inode, writable file).
        let theirs = try MergeCopy(items: [
            bank,
            MergeItem(0xB2, "Mail", password: "mail-v2", modified: 20, history: [mail]),
            MergeItem(0xB3, "AddedOnOtherDevice", modified: 25)
        ]).data()
        try theirs.write(to: url, options: [])

        // Lock down parent directory so no sibling files can be created.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)

        mine.entries[0].password = "bank-local-edit"
        let saved = try VaultFile.save(
            mine,
            to: url,
            password: "secret",
            keyFile: nil,
            backupDirectory: backupDirectory
        )

        XCTAssertTrue(saved.wrote)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: readOnlyDirectory.path), ["Passwords.kdbx"])

        let onDisk = try KDBX.load(data: Data(contentsOf: url), password: "secret")
        XCTAssertEqual(onDisk.item(0xB1)?.password, "bank-local-edit")
        XCTAssertEqual(onDisk.item(0xB2)?.password, "mail-v2")
        XCTAssertNotNil(onDisk.item(0xB3))

        // Snapshot holds `theirs`, merge backup holds `ours` — both inside `backupDirectory`!
        let snapshotURL = VaultFile.snapshotURL(for: url, backupDirectory: backupDirectory)
        XCTAssertEqual(try Data(contentsOf: snapshotURL), theirs)
        let mergeBackup = try XCTUnwrap(saved.backup)
        XCTAssertTrue(mergeBackup.path.hasPrefix(backupDirectory.path))
        XCTAssertTrue(mergeBackup.lastPathComponent.hasPrefix("Passwords.kdbx.before-merge-"))
        XCTAssertEqual(try Data(contentsOf: mergeBackup), ours)
        XCTAssertEqual(try mode(mergeBackup), 0o600)
    }

    func testBaselineConflictCheckStillRejectsConcurrentWriteWithBackupDirectory() throws {
        let url = readOnlyDirectory.appendingPathComponent("Passwords.kdbx")
        var v1 = makeVault(name: "V1", title: "Alpha", password: "pw1")
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)

        var v2 = v1
        v2.entries[0].password = "pw2"
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")

        let external = Data("external-writer-won".utf8)
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {
                // Concurrent external write lands right before coordinated commit.
                try external.write(to: url, options: [])
            }
        )) { error in
            XCTAssertEqual(error as? VaultWriteError, VaultFile.changedOnDisk)
        }

        // External writer's bytes were preserved and snapshot holds original bytes1.
        XCTAssertEqual(try Data(contentsOf: url), external)
        XCTAssertEqual(try Data(contentsOf: VaultFile.snapshotURL(for: url, backupDirectory: backupDirectory)), bytes1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: readOnlyDirectory.path), ["Passwords.kdbx"])
    }

    func testRekeyWithBackupDirectoryRefreshesSnapshotAndRemovesMergeBackupsInBackupDirectory() throws {
        let url = readOnlyDirectory.appendingPathComponent("Passwords.kdbx")
        let bank = MergeItem(0xC1, "Bank", password: "old")
        try MergeCopy(items: [bank]).data().write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        var mine = try VaultFile.openRecovering(url: url, password: "secret", keyFile: nil, backupDirectory: backupDirectory)
        // Create a merge backup first inside backupDirectory.
        _ = try VaultFile.keepMergeBackup(try XCTUnwrap(mine.fileBaseline), of: url, now: Date(), backupDirectory: backupDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)

        let rekeyed = try VaultFile.rekey(
            url,
            vault: &mine,
            password: "new-secret",
            keyFile: nil,
            baseline: try XCTUnwrap(mine.fileBaseline),
            backupDirectory: backupDirectory
        )

        XCTAssertTrue(rekeyed.snapshotRefreshed)
        XCTAssertTrue(rekeyed.staleCopies.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: readOnlyDirectory.path), ["Passwords.kdbx"])
        XCTAssertEqual(try Data(contentsOf: url), rekeyed.data)
        XCTAssertEqual(try Data(contentsOf: VaultFile.snapshotURL(for: url, backupDirectory: backupDirectory)), rekeyed.data)
        XCTAssertEqual(try KDBX.load(data: Data(contentsOf: url), password: "new-secret").entries.first?.title, "Bank")

        let backupSubdir = VaultFile.snapshotURL(for: url, backupDirectory: backupDirectory).deletingLastPathComponent()
        let remainingMergeBackups = try FileManager.default.contentsOfDirectory(atPath: backupSubdir.path)
            .filter { $0.contains(".before-merge-") }
        XCTAssertTrue(remainingMergeBackups.isEmpty)
    }

    func testSameFilenameInDifferentFoldersUsesDistinctNamespacesInSharedBackupDirectory() throws {
        let dirA = rootDirectory.appendingPathComponent("folder-a", isDirectory: true)
        let dirB = rootDirectory.appendingPathComponent("folder-b", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let urlA = dirA.appendingPathComponent("Passwords.kdbx")
        let urlB = dirB.appendingPathComponent("Passwords.kdbx")
        var a1 = makeVault(name: "A", title: "Alpha", password: "a1")
        var b1 = makeVault(name: "B", title: "Beta", password: "b1")
        let bytesA1 = try KDBX.save(vault: &a1, password: "secret")
        let bytesB1 = try KDBX.save(vault: &b1, password: "secret")
        try bytesA1.write(to: urlA)
        try bytesB1.write(to: urlB)

        var a2 = a1; a2.entries[0].password = "a2"
        var b2 = b1; b2.entries[0].password = "b2"
        try VaultFile.replace(urlA, with: try KDBX.save(vault: &a2, password: "secret"), password: "secret", keyFile: nil, expecting: a2, backupDirectory: backupDirectory)
        try VaultFile.replace(urlB, with: try KDBX.save(vault: &b2, password: "secret"), password: "secret", keyFile: nil, expecting: b2, backupDirectory: backupDirectory)

        let snapA = VaultFile.snapshotURL(for: urlA, backupDirectory: backupDirectory)
        let snapB = VaultFile.snapshotURL(for: urlB, backupDirectory: backupDirectory)
        XCTAssertNotEqual(snapA, snapB)
        XCTAssertEqual(try Data(contentsOf: snapA), bytesA1)
        XCTAssertEqual(try Data(contentsOf: snapB), bytesB1)
    }

    // MARK: - Helpers

    private func makeVault(name: String, title: String, password: String) -> Vault {
        var entry = VaultEntry()
        entry.title = title
        entry.password = password
        return Vault(name: name, entries: [entry], kdf: .fastTest)
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? Int) ?? -1
    }
}
