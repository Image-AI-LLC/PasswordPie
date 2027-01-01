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
        // F2: baseline-less replace pins snapshot bytes captured before beforeReplace, ignoring later snapshot refreshes.
        try bytes1.write(to: url, options: [])
        let snap = VaultFile.snapshotURL(for: url, backupDirectory: backupDirectory)
        XCTAssertThrowsError(try VaultFile.replace(url, with: bytes2, password: "secret", keyFile: nil, expecting: v2, backupDirectory: backupDirectory, beforeReplace: {
            try external.write(to: url, options: [])
            try external.write(to: snap, options: [])
        })) { XCTAssertEqual($0 as? VaultWriteError, VaultFile.changedOnDisk) }
        XCTAssertEqual(try Data(contentsOf: url), external)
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

    func testCreateKDBX4CopyCreateOnlyAndPermissions() throws {
        let legacyXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>Legacy</DatabaseName></Meta><Root><Group><UUID>\(base64UUID(UUID(uuidString: "11111111-1111-1111-1111-111111111111")!))</UUID><Name>Root</Name>
        <Entry><UUID>\(base64UUID(UUID(uuidString: "22222222-2222-2222-2222-222222222222")!))</UUID><String><Key>Title</Key><Value>One</Value></String><String><Key>Password</Key><Value Protected="True">pw</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        let legacyBytes = try KDBX.testingKDBX3Database(xml: legacyXML, password: "secret")
        let legacy = try KDBX.load(data: legacyBytes, password: "secret")

        let sourceURL = readOnlyDirectory.appendingPathComponent("Legacy.kdbx")
        try legacyBytes.write(to: sourceURL)
        let first = VaultFile.upgradedKDBX4URL(beside: sourceURL)
        XCTAssertEqual(first.lastPathComponent, "Legacy (KDBX 4).kdbx")
        try Data("occupied".utf8).write(to: first)
        let second = VaultFile.upgradedKDBX4URL(beside: sourceURL)
        XCTAssertEqual(second.lastPathComponent, "Legacy (KDBX 4) 2.kdbx")

        // Non-.kdbx refused.
        XCTAssertThrowsError(try VaultFile.createKDBX4Copy(from: legacy, to: readOnlyDirectory.appendingPathComponent("Out.txt"), password: "secret", keyFile: nil, kdf: .fastTest))

        // Existing file refused.
        XCTAssertThrowsError(try VaultFile.createKDBX4Copy(from: legacy, to: first, password: "secret", keyFile: nil, kdf: .fastTest))
        XCTAssertEqual(try Data(contentsOf: first), Data("occupied".utf8))

        // Dangling symlink refused without creating target.
        let missingTarget = rootDirectory.appendingPathComponent("should-not-exist.kdbx")
        let dangling = readOnlyDirectory.appendingPathComponent("Dangling.kdbx")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: missingTarget)
        XCTAssertThrowsError(try VaultFile.createKDBX4Copy(from: legacy, to: dangling, password: "secret", keyFile: nil, kdf: .fastTest, backupDirectory: backupDirectory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))

        // Race-arrival file at commit time refused in BOTH backupDirectory == nil and != nil modes.
        let raceData = Data("raced-in".utf8)
        for useBackupDir in [false, true] {
            let dest = readOnlyDirectory.appendingPathComponent("Race-\(useBackupDir).kdbx")
            XCTAssertThrowsError(try VaultFile.createKDBX4Copy(
                from: legacy,
                to: dest,
                password: "secret",
                keyFile: nil,
                kdf: .fastTest,
                backupDirectory: useBackupDir ? backupDirectory : nil,
                beforeReplace: {
                    try raceData.write(to: dest)
                }
            ))
            XCTAssertEqual(try Data(contentsOf: dest), raceData)
        }

        // Clean coordinated create yields 0600 permissions and zero siblings.
        let outDir = rootDirectory.appendingPathComponent("coord-create", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let createdURL = outDir.appendingPathComponent("Upgraded.kdbx")
        let upgraded = try VaultFile.createKDBX4Copy(from: legacy, to: createdURL, password: "secret", keyFile: nil, kdf: .fastTest, backupDirectory: backupDirectory)
        XCTAssertFalse(upgraded.isLegacyKDBX3)
        XCTAssertEqual(try mode(createdURL), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outDir.path), ["Upgraded.kdbx"])
    }

    func testSaveNewFileRefusesDanglingSymlinkAndConcurrentArrival() throws {
        let fresh = makeVault(name: "Fresh", title: "One", password: "pw")
        let missingTarget = rootDirectory.appendingPathComponent("target.kdbx")
        let dangling = readOnlyDirectory.appendingPathComponent("DanglingSave.kdbx")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: missingTarget)
        XCTAssertThrowsError(try VaultFile.save(fresh, to: dangling, password: "secret", keyFile: nil, backupDirectory: backupDirectory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingTarget.path))

        // Concurrent arrival between read (onDisk == nil) and commit forces retry and does not overwrite foreign file.
        let target = readOnlyDirectory.appendingPathComponent("Arrived.kdbx")
        var arrived = makeVault(name: "Other", title: "Foreign", password: "fpw")
        let foreignBytes = try KDBX.save(vault: &arrived, password: "secret")
        var injected = false
        XCTAssertThrowsError(try VaultFile.save(
            fresh,
            to: target,
            password: "secret",
            keyFile: nil,
            backupDirectory: backupDirectory,
            now: Date(),
            beforeReplace: {
                if !injected {
                    injected = true
                    try foreignBytes.write(to: target)
                }
            }
        ))
        XCTAssertEqual(try Data(contentsOf: target), foreignBytes)
    }

    func testCoordinatedUpdateRejectsSymlinkAndRollsBackOnWriteFailure() throws {
        let realURL = readOnlyDirectory.appendingPathComponent("Real.kdbx")
        var v1 = makeVault(name: "V1", title: "Alpha", password: "pw1")
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        try bytes1.write(to: realURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realURL.path)

        let linkURL = readOnlyDirectory.appendingPathComponent("Link.kdbx")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: realURL)
        var v2 = v1
        v2.entries[0].password = "pw2"
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")
        XCTAssertThrowsError(try VaultFile.replace(linkURL, with: bytes2, password: "secret", keyFile: nil, expecting: v2, backupDirectory: backupDirectory))
        XCTAssertEqual(try Data(contentsOf: realURL), bytes1)

        // Remove symlink and lock parent dir to 0o555, then simulate partial write failure.
        try FileManager.default.removeItem(at: linkURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)
        let simulated = VaultWriteError("Simulated disk limit failure.")
        var writerRan = false
        XCTAssertThrowsError(try VaultFile.replace(
            realURL,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedWriter: { fd, data in
                let partial = data.prefix(max(1, data.count / 3))
                try VaultFile.writeAll(fd: fd, bytes: Data(partial))
                writerRan = true
                throw simulated
            }
        )) { error in
            XCTAssertEqual(error as? VaultWriteError, simulated)
        }
        XCTAssertTrue(writerRan, "The injected partial write must execute before rollback is asserted")
        XCTAssertEqual(try Data(contentsOf: realURL), bytes1, "Failed coordinated update must roll back original bytes")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: readOnlyDirectory.path), ["Real.kdbx"])
    }

    func testCoordinatedWriteDetectsNonCoordinatedAtomicReplacement() throws {
        let dir = rootDirectory.appendingPathComponent("atomic-race", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Passwords.kdbx")
        var v1 = makeVault(name: "V1", title: "Alpha", password: "pw1")
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var v2 = v1
        v2.entries[0].password = "pw2"
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")
        let replacement = Data("other-writer-atomic".utf8)
        var writerRan = false
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedWriter: { fd, data in
                try VaultFile.writeAll(fd: fd, bytes: data)
                try replacement.write(to: url, options: .atomic)
                writerRan = true
            }
        )) { error in
            XCTAssertEqual(error as? VaultWriteError, VaultFile.changedOnDisk)
        }
        XCTAssertTrue(writerRan)
        XCTAssertEqual(try Data(contentsOf: url), replacement)
    }

    func testCoordinatedWriteDetectsSameInodeOverwriteAndRefusesHardLinks() throws {
        let dir = rootDirectory.appendingPathComponent("same-inode-race", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Passwords.kdbx")
        var v1 = makeVault(name: "V1", title: "Alpha", password: "pw1")
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var v2 = v1
        v2.entries[0].password = "pw2"
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")

        // Same-inode non-coordinated overwrite after writer runs must be detected as changedOnDisk.
        let rival = Data("same-inode-rival".utf8)
        var writerRan = false
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedWriter: { fd, data in
                try VaultFile.writeAll(fd: fd, bytes: data)
                let otherFD = open(url.path, O_RDWR)
                XCTAssertGreaterThanOrEqual(otherFD, 0)
                defer { _ = close(otherFD) }
                try VaultFile.writeAll(fd: otherFD, bytes: rival)
                XCTAssertEqual(ftruncate(otherFD, Int64(rival.count)), 0)
                writerRan = true
            }
        )) { error in
            let writeErr = error as? VaultWriteError
            XCTAssertNotEqual(writeErr, VaultFile.changedOnDisk)
            XCTAssertTrue(writeErr?.description.hasPrefix(VaultFile.concurrentInPlaceWritePrefix) == true, "Got: \(String(describing: error))")
            XCTAssertTrue(writeErr?.description.contains(".snapshot") == true, "Got: \(String(describing: error))")
        }
        XCTAssertTrue(writerRan)
        XCTAssertEqual(try Data(contentsOf: url), rival)

        // Restore valid file and create a hard link: in-place update must refuse st_nlink > 1.
        try bytes1.write(to: url)
        let hardlink = dir.appendingPathComponent("HardLinkBackup.kdbx")
        XCTAssertEqual(link(url.path, hardlink.path), 0)
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {}
        )) { error in
            let message = (error as? VaultWriteError)?.description ?? ""
            XCTAssertTrue(message.contains("hard links"), "Got: \(message)")
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes1)
        XCTAssertEqual(try Data(contentsOf: hardlink), bytes1)
    }

    func testUpgradedKDBX4URLSkipsDanglingSymlinkAndReadVaultBytesNoFollow() throws {
        let dir = rootDirectory.appendingPathComponent("dangling-url", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("Legacy.kdbx")
        try Data("src".utf8).write(to: source)
        let candidate1 = dir.appendingPathComponent("Legacy (KDBX 4).kdbx")
        let missingTarget = dir.appendingPathComponent("missing.kdbx")
        try FileManager.default.createSymbolicLink(at: candidate1, withDestinationURL: missingTarget)
        XCTAssertEqual(VaultFile.upgradedKDBX4URL(beside: source).lastPathComponent, "Legacy (KDBX 4) 2.kdbx")

        let real = dir.appendingPathComponent("Real.kdbx")
        try Data("real".utf8).write(to: real)
        let link = dir.appendingPathComponent("Link.kdbx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        for coordinated in [false, true] {
            XCTAssertThrowsError(try VaultFile.readVaultBytes(at: link, coordinated: coordinated, noFollow: true)) { error in
                let message = (error as? VaultWriteError)?.description ?? ""
                XCTAssertTrue(message.contains("symbolic link"), "Expected symlink refusal, got: \(message)")
            }
        }
    }

    func testRollbackFailureReportsActualRecoveryPathWithoutClaimingUnchanged() throws {
        let dir = rootDirectory.appendingPathComponent("rollback-msg", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Passwords.kdbx")
        var v1 = makeVault(name: "V1", title: "Alpha", password: "pw1")
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var v2 = v1
        v2.entries[0].password = "pw2"
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")

        // With keepingSnapshot: false and explicit recoveryCopyPath, closed fd forces rollback failure.
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: false,
            backupDirectory: backupDirectory,
            recoveryCopyPath: "/tmp/actual-damaged-copy",
            beforeReplace: {},
            coordinatedWriter: { fd, _ in
                _ = close(fd)
                throw VaultWriteError("Simulated write failure.")
            }
        )) { error in
            let message = (error as? VaultWriteError)?.description ?? ""
            XCTAssertTrue(message.hasPrefix(VaultFile.rollbackFailedPrefix))
            XCTAssertTrue(message.contains("/tmp/actual-damaged-copy"))
            XCTAssertFalse(message.contains(".snapshot"))
        }

        // With keepingSnapshot: false and no recoveryCopyPath, error omits `.snapshot`.
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: false,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedWriter: { fd, _ in
                _ = close(fd)
                throw VaultWriteError("Simulated write failure.")
            }
        )) { error in
            let message = (error as? VaultWriteError)?.description ?? ""
            XCTAssertEqual(message, VaultFile.rollbackFailedPrefix)
        }

        #if os(macOS)
        let damagedXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>Damaged4</DatabaseName></Meta><Root><Group><UUID>\(base64UUID(UUID(uuidString: "33333333-3333-3333-3333-333333333333")!))</UUID><Name>Root</Name>
        <Entry><UUID>\(base64UUID(UUID(uuidString: "44444444-4444-4444-4444-444444444444")!))</UUID>
        <String><Key>Title</Key><Value>Tom & Jerry</Value></String>
        <String><Key>Password</Key><Value Protected="True">pw</Value></String>
        </Entry></Group></Root></KeePassFile>
        """
        let damagedBytes = try KDBX.testingDatabase(rawXML: Data(damagedXML.utf8), streamKey: Data(repeating: 7, count: 64), password: "secret", innerAlgorithm: .none)
        let damagedURL = dir.appendingPathComponent("DamagedDoubleFault.kdbx")
        try damagedBytes.write(to: damagedURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: damagedURL.path)
        let opened = try VaultFile.openRecovering(
            url: damagedURL,
            password: "secret",
            keyFile: nil,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedWriter: { fd, _ in
                _ = close(fd)
                throw VaultWriteError("Simulated double fault.")
            }
        )
        let notice = try XCTUnwrap(opened.recoveryNotice)
        XCTAssertTrue(notice.contains("may have been partially overwritten"), "Got: \(notice)")
        XCTAssertFalse(notice.contains("was not changed"), "Got: \(notice)")
        XCTAssertTrue(notice.contains(".damaged-"), "Got: \(notice)")
        XCTAssertFalse(notice.contains(".snapshot"), "Got: \(notice)")
        #endif
    }

    func testRekeyResolvesSymlinkPathForBackupNamespace() throws {
        let realDir = rootDirectory.appendingPathComponent("real-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let linkDir = rootDirectory.appendingPathComponent("link-dir", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let realURL = realDir.appendingPathComponent("Passwords.kdbx")
        let linkURL = linkDir.appendingPathComponent("Passwords.kdbx")
        try MergeCopy(items: [MergeItem(0xD1, "Bank", password: "old")]).data().write(to: realURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realURL.path)

        var mine = try VaultFile.openRecovering(url: linkURL, password: "secret", keyFile: nil, backupDirectory: backupDirectory)
        let mergeBackup = try VaultFile.keepMergeBackup(try XCTUnwrap(mine.fileBaseline), of: linkURL, now: Date(), backupDirectory: backupDirectory)
        XCTAssertEqual(
            VaultFile.snapshotURL(for: linkURL, backupDirectory: backupDirectory),
            VaultFile.snapshotURL(for: realURL, backupDirectory: backupDirectory)
        )

        let rekeyed = try VaultFile.rekey(
            realURL,
            vault: &mine,
            password: "new-secret",
            keyFile: nil,
            baseline: try XCTUnwrap(mine.fileBaseline),
            backupDirectory: backupDirectory
        )
        XCTAssertTrue(rekeyed.snapshotRefreshed)
        XCTAssertTrue(rekeyed.staleCopies.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mergeBackup.path))
    }

    func testRekeyWithBackupDirectoryReportsPreExistingSiblingBackups() throws {
        let url = readOnlyDirectory.appendingPathComponent("Passwords.kdbx")
        try MergeCopy(items: [MergeItem(0xE1, "Bank", password: "old")]).data().write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let oldSnapshot = url.appendingPathExtension("snapshot")
        let oldMerge = readOnlyDirectory.appendingPathComponent("Passwords.kdbx.before-merge-20260101-000000")
        try Data("old-snap".utf8).write(to: oldSnapshot)
        try Data("old-merge".utf8).write(to: oldMerge)
        var mine = try VaultFile.openRecovering(url: url, password: "secret", keyFile: nil, backupDirectory: backupDirectory)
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
        XCTAssertEqual(rekeyed.staleCopies, ["Passwords.kdbx.before-merge-20260101-000000", "Passwords.kdbx.snapshot"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSnapshot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldMerge.path))
    }

    func testEnsureBackupFolderTightensPermissionsAndRejectsSymlink() throws {
        let targetURL = readOnlyDirectory.appendingPathComponent("Passwords.kdbx")
        let folder = VaultFile.backupFolder(for: targetURL, in: backupDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try VaultFile.ensureBackupFolder(folder)
        XCTAssertEqual(try mode(folder), 0o700)

        try FileManager.default.removeItem(at: folder)
        let outside = rootDirectory.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside)
        XCTAssertThrowsError(try VaultFile.ensureBackupFolder(folder))
    }

    #if os(macOS)
    func testOpenRecoveringWithBackupDirectoryKeepsDamagedCopyPrivate() throws {
        let damagedXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>Damaged4</DatabaseName></Meta><Root><Group><UUID>\(base64UUID(UUID(uuidString: "33333333-3333-3333-3333-333333333333")!))</UUID><Name>Root</Name>
        <Entry><UUID>\(base64UUID(UUID(uuidString: "44444444-4444-4444-4444-444444444444")!))</UUID>
        <String><Key>Title</Key><Value>Tom & Jerry</Value></String>
        <String><Key>Password</Key><Value Protected="True">pw</Value></String>
        </Entry></Group></Root></KeePassFile>
        """
        let damagedBytes = try KDBX.testingDatabase(
            rawXML: Data(damagedXML.utf8),
            streamKey: Data(repeating: 7, count: 64),
            password: "secret",
            innerAlgorithm: .none
        )
        let url = readOnlyDirectory.appendingPathComponent("Damaged.kdbx")
        try damagedBytes.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDirectory.path)

        let opened = try VaultFile.openRecovering(url: url, password: "secret", keyFile: nil, backupDirectory: backupDirectory)
        XCTAssertEqual(opened.entries.first?.title, "Tom & Jerry")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: readOnlyDirectory.path), ["Damaged.kdbx"])
        let folder = VaultFile.backupFolder(for: url, in: backupDirectory)
        let damagedCopies = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".damaged-") }
        XCTAssertEqual(damagedCopies.count, 1)
        XCTAssertEqual(try mode(folder.appendingPathComponent(damagedCopies[0])), 0o600)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(damagedCopies[0])), damagedBytes)
    }
    #endif

    func testPublicReplaceRefusesOverwritingKDBX31InPlace() throws {
        let dir = rootDirectory.appendingPathComponent("refuse-kdbx3-replace", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacyXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>Legacy</DatabaseName></Meta>
        <Root><Group><UUID>\(base64UUID(UUID(uuidString: "11111111-1111-1111-1111-111111111111")!))</UUID><Name>Root</Name>
        <Entry><UUID>\(base64UUID(UUID(uuidString: "22222222-2222-2222-2222-222222222222")!))</UUID>
        <String><Key>Title</Key><Value>Alpha</Value></String></Entry>
        </Group></Root></KeePassFile>
        """
        let legacyBytes = try KDBX.testingKDBX3Database(xml: legacyXML, password: "secret")
        let legacyVault = try KDBX.load(data: legacyBytes, password: "secret")
        let upgradedBytes = try KDBX.upgradeToKDBX4(vault: legacyVault, password: "secret", keyFile: nil, kdf: .fastTest)
        let upgradedVault = try KDBX.load(data: upgradedBytes, password: "secret")

        let url = dir.appendingPathComponent("Legacy.kdbx")
        try legacyBytes.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        for backupDir: URL? in [nil, backupDirectory] {
            XCTAssertThrowsError(try VaultFile.replace(url, with: upgradedBytes, password: "secret", keyFile: nil, expecting: upgradedVault, backupDirectory: backupDir)) { error in
                guard case KDBXError.unsupported = error else {
                    return XCTFail("Expected KDBXError.unsupported, got \(error)")
                }
            }
            XCTAssertThrowsError(try VaultFile.replace(url, with: upgradedBytes, password: "secret", keyFile: nil, expecting: upgradedVault, baseline: legacyBytes, backupDirectory: backupDir)) { error in
                guard case KDBXError.unsupported = error else {
                    return XCTFail("Expected KDBXError.unsupported, got \(error)")
                }
            }
            XCTAssertEqual(try Data(contentsOf: url), legacyBytes)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Legacy.kdbx"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: VaultFile.snapshotURL(for: url, backupDirectory: backupDir).path))
        }
    }

    func testCoordinatedVerificationReadErrorRollsBackAndShrinkTailMismatchDetectsConflict() throws {
        let dir = rootDirectory.appendingPathComponent("verify-read-and-tail", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Passwords.kdbx")

        // Ensure original is larger than replacement (incompressible original, fresh smaller replacement) so pre-ftruncate tail semantics are exercised.
        let incompressible = (0..<24).map { _ in UUID().uuidString }.joined()
        var v1 = makeVault(name: "LongOriginalDatabase", title: "AlphaLongEntry", password: incompressible)
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        var v2 = makeVault(name: "Short", title: "Alpha", password: "short")
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")
        XCTAssertLessThan(bytes2.count, bytes1.count)

        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        // 1. Pre-ftruncate readAll I/O error must propagate (not changedOnDisk) and roll back to original bytes.
        var readCount = 0
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedWriter: { fd, data in
                try VaultFile.writeAll(fd: fd, bytes: data)
            },
            coordinatedReader: { fd in
                readCount += 1
                if readCount == 2 {
                    throw VaultWriteError("simulated EIO")
                }
                return try VaultFile.readVaultBytes(at: url, coordinated: false, noFollow: true)
            }
        )) { error in
            XCTAssertEqual(error as? VaultWriteError, VaultWriteError("simulated EIO"))
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes1)

        // 2. Concurrent tail modification beyond bytes2.count when shrinking must be detected as changedOnDisk without truncating.
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedWriter: { fd, data in
                try VaultFile.writeAll(fd: fd, bytes: data)
                let otherFD = open(url.path, O_RDWR)
                XCTAssertGreaterThanOrEqual(otherFD, 0)
                defer { _ = close(otherFD) }
                let tailOffset = off_t(bytes1.count - 1)
                XCTAssertEqual(lseek(otherFD, tailOffset, SEEK_SET), tailOffset)
                var flipped = bytes1[bytes1.count - 1] ^ 0xFF
                XCTAssertEqual(Darwin.write(otherFD, &flipped, 1), 1)
            }
        )) { error in
            let writeErr = error as? VaultWriteError
            XCTAssertNotEqual(writeErr, VaultFile.changedOnDisk)
            XCTAssertTrue(writeErr?.description.hasPrefix(VaultFile.concurrentInPlaceWritePrefix) == true, "Got: \(String(describing: error))")
            XCTAssertTrue(writeErr?.description.contains(".snapshot") == true, "Got: \(String(describing: error))")
        }
        let afterTailRace = try Data(contentsOf: url)
        XCTAssertEqual(afterTailRace.count, bytes1.count)
        XCTAssertEqual(afterTailRace[bytes1.count - 1], bytes1[bytes1.count - 1] ^ 0xFF)
    }

    func testCoordinatedPostFsyncFailureRollsBackAndPostReadRenameAndNoRetry() throws {
        func readFD(_ fd: Int32) -> Data {
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            var offset: off_t = 0
            while true {
                let n = buf.withUnsafeMutableBytes { raw -> Int in
                    Darwin.pread(fd, raw.baseAddress, raw.count, offset)
                }
                if n <= 0 { break }
                out.append(buf, count: n)
                offset += off_t(n)
            }
            return out
        }

        let dir = rootDirectory.appendingPathComponent("post-fsync-and-toctou", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Passwords.kdbx")
        var v1 = makeVault(name: "V1", title: "Alpha", password: "pw1")
        let bytes1 = try KDBX.save(vault: &v1, password: "secret")
        v1.noteFileContents(bytes1)
        var v2 = v1
        v2.entries[0].password = "pw2"
        let bytes2 = try KDBX.save(vault: &v2, password: "secret")

        // 1. Post-fsync reader failure (3rd read) rolls back disk bytes cleanly to original.
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var readCall = 0
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedReader: { fd in
                readCall += 1
                if readCall == 3 {
                    throw VaultWriteError("post-fsync EIO")
                }
                return readFD(fd)
            }
        )) { error in
            XCTAssertEqual(error as? VaultWriteError, VaultWriteError("post-fsync EIO"))
        }
        XCTAssertEqual(readCall, 3)
        XCTAssertEqual(try Data(contentsOf: url), bytes1)

        // 1b. Post-fsync reader failure when rollback itself fails reports rollbackFailedPrefix + recoveryPath.
        var closedReadCall = 0
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            recoveryCopyPath: "/tmp/post-fsync-recovery",
            beforeReplace: {},
            coordinatedReader: { fd in
                closedReadCall += 1
                if closedReadCall == 3 {
                    _ = close(fd)
                    throw VaultWriteError("post-fsync EIO")
                }
                return readFD(fd)
            }
        )) { error in
            let message = (error as? VaultWriteError)?.description ?? ""
            XCTAssertTrue(message.hasPrefix(VaultFile.rollbackFailedPrefix), "Got: \(message)")
            XCTAssertTrue(message.contains("/tmp/post-fsync-recovery"), "Got: \(message)")
        }

        // 2a. Update branch: atomic rename landing during the final reader(fd) returns changedOnDisk (no false success).
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let atomicWinner = Data("atomic-winner-update".utf8)
        let stagingUpdate = dir.appendingPathComponent("winner-update.tmp")
        var updateReadCall = 0
        XCTAssertThrowsError(try VaultFile.replace(
            url,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            baseline: bytes1,
            keepingSnapshot: true,
            backupDirectory: backupDirectory,
            beforeReplace: {},
            coordinatedReader: { fd in
                updateReadCall += 1
                let snap = readFD(fd)
                if updateReadCall == 3 {
                    try atomicWinner.write(to: stagingUpdate)
                    XCTAssertEqual(rename(stagingUpdate.path, url.path), 0)
                }
                return snap
            }
        )) { error in
            XCTAssertEqual(error as? VaultWriteError, VaultFile.changedOnDisk)
        }
        XCTAssertEqual(try Data(contentsOf: url), atomicWinner)

        // 2b. Create-only branch: atomic rename landing during final reader(fd) returns changedOnDisk and leaves winner intact.
        let createURL = dir.appendingPathComponent("NewVault.kdbx")
        let createWinner = Data("atomic-winner-create".utf8)
        let stagingCreate = dir.appendingPathComponent("winner-create.tmp")
        XCTAssertThrowsError(try VaultFile.replace(
            createURL,
            with: bytes2,
            password: "secret",
            keyFile: nil,
            expecting: v2,
            backupDirectory: backupDirectory,
            createOnly: true,
            beforeReplace: {},
            coordinatedReader: { fd in
                let snap = readFD(fd)
                try createWinner.write(to: stagingCreate)
                XCTAssertEqual(rename(stagingCreate.path, createURL.path), 0)
                return snap
            }
        )) { error in
            XCTAssertEqual(error as? VaultWriteError, VaultFile.changedOnDisk)
        }
        XCTAssertEqual(try Data(contentsOf: createURL), createWinner)

        // 3. VaultFile.save does NOT retry concurrentInPlaceWriteError on same-inode conflict.
        try bytes1.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var afterReadCount = 0
        let rival = Data("save-no-retry-rival".utf8)
        XCTAssertThrowsError(try VaultFile.save(
            v2,
            to: url,
            password: "secret",
            keyFile: nil,
            backupDirectory: backupDirectory,
            now: Date(),
            afterRead: { afterReadCount += 1 },
            beforeReplace: {},
            coordinatedWriter: { fd, data in
                try VaultFile.writeAll(fd: fd, bytes: data)
                let otherFD = open(url.path, O_RDWR)
                XCTAssertGreaterThanOrEqual(otherFD, 0)
                defer { _ = close(otherFD) }
                try VaultFile.writeAll(fd: otherFD, bytes: rival)
                XCTAssertEqual(ftruncate(otherFD, Int64(rival.count)), 0)
            }
        )) { error in
            let message = (error as? VaultWriteError)?.description ?? ""
            XCTAssertNotEqual(error as? VaultWriteError, VaultFile.changedOnDisk)
            XCTAssertTrue(message.hasPrefix(VaultFile.concurrentInPlaceWritePrefix), "Got: \(message)")
        }
        XCTAssertEqual(afterReadCount, 1)
        XCTAssertEqual(try Data(contentsOf: url), rival)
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
