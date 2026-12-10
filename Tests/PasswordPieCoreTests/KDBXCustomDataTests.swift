import XCTest
@testable import PasswordPieCore

/// The database's custom data (`Meta/CustomData`), where PasswordPie keeps what is shared with agents, and attachments read
/// on demand for agents.
final class KDBXCustomDataTests: XCTestCase {
    private func id(_ text: String) -> String { base64UUID(UUID(uuidString: text)!) }

    private func xml(customData: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile><Meta><DatabaseName>Box</DatabaseName>\(customData)</Meta>
        <Root><Group><UUID>\(id("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"))</UUID><Name>Root</Name>
        <Entry><UUID>\(id("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"))</UUID>
        <String><Key>Title</Key><Value>Key</Value></String>
        <String><Key>Password</Key><Value Protected="True">pw</Value></String>
        <Binary><Key>AuthKey.p8</Key><Value Ref="0"/></Binary>
        <Binary><Key>inline.txt</Key><Value>aW5saW5l</Value></Binary>
        <Binary><Key>dangling.bin</Key><Value Ref="7"/></Binary>
        </Entry></Group></Root></KeePassFile>
        """
    }

    func testCustomDataIsReadSavedAndKeptBesideOtherKeys() throws {
        let other = "<CustomData><Item><Key>KPXC_DECRYPTION_TIME_PREFERENCE</Key><Value>1000</Value></Item></CustomData>"
        var vault = try KDBX.load(data: try KDBX.testingDatabase(xml: xml(customData: other), password: "secret"), password: "secret")
        XCTAssertEqual(vault.customData, ["KPXC_DECRYPTION_TIME_PREFERENCE": "1000"])
        vault.customData["PasswordPie.AgentSharing"] = #"{"items":[]}"#
        let saved = try KDBX.save(vault: &vault, password: "secret")
        let reloaded = try KDBX.load(data: saved, password: "secret")
        XCTAssertEqual(reloaded.customData, ["KPXC_DECRYPTION_TIME_PREFERENCE": "1000", "PasswordPie.AgentSharing": #"{"items":[]}"#])
        var removed = reloaded
        removed.customData["PasswordPie.AgentSharing"] = nil
        let again = try KDBX.load(data: try KDBX.save(vault: &removed, password: "secret"), password: "secret")
        XCTAssertEqual(again.customData, ["KPXC_DECRYPTION_TIME_PREFERENCE": "1000"])
    }

    func testANewDatabaseKeepsItsCustomData() throws {
        var vault = Vault(name: "New", rootName: "New", entries: [VaultEntry(fields: [VaultField(key: "Title", value: "One")])], kdf: .fastTest)
        vault.customData = ["PasswordPie.AgentSharing": "<&>"]
        let saved = try KDBX.save(vault: &vault, password: "secret")
        XCTAssertEqual(try KDBX.load(data: saved, password: "secret").customData, ["PasswordPie.AgentSharing": "<&>"])
    }

    func testOnlyCustomDataChangingStillCountsAsAChange() throws {
        let vault = try KDBX.load(data: try KDBX.testingDatabase(xml: xml(), password: "secret"), password: "secret")
        var changed = vault
        changed.customData["x"] = "y"
        XCTAssertNotEqual(vault, changed)
    }

    func testAttachmentsAreReadByName() throws {
        let key = Data("-----BEGIN PRIVATE KEY-----".utf8)
        let vault = try KDBX.load(data: try KDBX.testingDatabase(xml: xml(), binaries: [key], password: "secret"), password: "secret")
        let entry = try XCTUnwrap(vault.entries.first)
        XCTAssertEqual(vault.attachmentNames(of: entry.id), ["AuthKey.p8", "inline.txt"])
        XCTAssertEqual(vault.attachment(named: "AuthKey.p8", of: entry.id), key)
        XCTAssertEqual(vault.attachment(named: "inline.txt", of: entry.id), Data("inline".utf8))
        XCTAssertNil(vault.attachment(named: "missing", of: entry.id))
        XCTAssertEqual(vault.attachmentNames(of: UUID()), [])
        XCTAssertEqual(vault.attachmentNames()[entry.id], ["AuthKey.p8", "inline.txt"], "the dangling reference is no attachment")
    }
}

#if PP_DIRECT
/// "Agents may use this database" (docs/ONE_COPY.md, "The switch"), as the app reads and writes it.
final class AgentDatabaseAccessTests: XCTestCase {
    private let key = AgentDatabaseAccess.customDataKey

    func testNoRecordIsOff() {
        let access = AgentDatabaseAccess(customData: ["other": "x"])
        XCTAssertFalse(access.enabled)
        XCTAssertFalse(access.hasRecord)
        XCTAssertFalse(access.unreadable)
        var data: [String: String] = ["other": "x"]
        access.write(into: &data)
        XCTAssertEqual(data, ["other": "x"], "nothing turned: nothing written")
    }

    func testTurningItWritesTheDecisionAndALaterOneIsLaterAlsoInTheSameSecond() throws {
        let now = Date(timeIntervalSince1970: 1_765_400_000.4)
        var access = AgentDatabaseAccess(customData: [:])
        access.set(true, at: now)
        var data: [String: String] = ["other": "x"]
        access.write(into: &data)
        XCTAssertEqual(data[key], #"{"at":1765400000,"enabled":true,"version":1}"#)
        XCTAssertEqual(data["other"], "x")
        let read = AgentDatabaseAccess(customData: data)
        XCTAssertTrue(read.enabled)
        XCTAssertTrue(read.hasRecord)
        var off = read
        off.set(false, at: now)
        off.write(into: &data)
        XCTAssertEqual(AgentAccessRecord(text: data[key]), AgentAccessRecord(enabled: false, at: 1_765_400_001), "turned in the same second: still the later decision")
        XCTAssertFalse(AgentDatabaseAccess(customData: data).enabled)
    }

    /// A record this version cannot read counts as off and stays in the file as it is.
    func testAnUnreadableRecordIsOffAndLeftAlone() {
        for text in ["{not json", #"{"at":1,"enabled":true,"version":2}"#, #"{"enabled":true}"#] {
            var access = AgentDatabaseAccess(customData: [key: text])
            XCTAssertFalse(access.enabled, text)
            XCTAssertTrue(access.hasRecord)
            XCTAssertTrue(access.unreadable)
            access.set(true, at: Date())
            XCTAssertFalse(access.enabled, "not turned: it is left alone")
            var data = [key: text]
            access.write(into: &data)
            XCTAssertEqual(data, [key: text])
        }
    }
}

final class AgentSharingTests: XCTestCase {
    func testNothingIsSharedByDefault() {
        let sharing = AgentSharing(customData: [:])
        XCTAssertTrue(sharing.isEmpty)
        XCTAssertFalse(sharing.covers(VaultEntry(groupPath: ["Agents"])))
    }

    func testItemsAndFoldersWithSubfoldersButNeverTheRecycleBin() {
        var sharing = AgentSharing()
        let item = VaultEntry(groupPath: ["Personal"])
        sharing.set(item: item.id, shared: true)
        sharing.set(folder: ["Developer"], shared: true)
        XCTAssertTrue(sharing.covers(item))
        XCTAssertTrue(sharing.covers(VaultEntry(groupPath: ["Developer"])))
        XCTAssertTrue(sharing.covers(VaultEntry(groupPath: ["Developer", "Apple"])))
        XCTAssertFalse(sharing.covers(VaultEntry(groupPath: ["Developers"])))
        XCTAssertFalse(sharing.covers(VaultEntry(groupPath: ["Developer"], trashed: true)))
        var trashed = item
        trashed.trashed = true
        XCTAssertFalse(sharing.covers(trashed))
    }

    func testRoundTripsThroughCustomData() {
        var sharing = AgentSharing()
        let id = UUID()
        sharing.set(item: id, shared: true)
        sharing.set(folder: ["B"], shared: true)
        sharing.set(folder: ["A", "B"], shared: true)
        var data: [String: String] = ["other": "kept"]
        sharing.write(into: &data)
        XCTAssertEqual(AgentSharing(customData: data), sharing)
        XCTAssertEqual(AgentSharing(customData: data).folders, [["A", "B"], ["B"]])
        var nothing = AgentSharing()
        nothing.write(into: &data)
        XCTAssertEqual(data, ["other": "kept"], "nothing shared and nothing ever unshared: no key")
        nothing.set(item: id, shared: false)
        nothing.write(into: &data)
        XCTAssertEqual(data, ["other": "kept"], "unsharing what was not shared records nothing")
    }

    /// What was unshared stays in the file as unshared, so that an older copy from another Mac cannot share it again
    /// (`AgentSharingRecord.merged`).
    func testAnUnshareStaysInTheFileAndWinsOverAnOlderCopyThatStillShares() throws {
        let id = UUID()
        let then = Date(timeIntervalSince1970: 1_780_272_000)
        var older = AgentSharing()
        older.set(item: id, shared: true, at: then)
        older.set(folder: ["Agents"], shared: true, at: then)
        var olderData: [String: String] = [:]
        older.write(into: &olderData)

        var newer = older
        newer.set(item: id, shared: false, at: then.addingTimeInterval(60))
        newer.set(folder: ["Agents"], shared: false, at: then.addingTimeInterval(60))
        XCTAssertTrue(newer.isEmpty)
        var newerData: [String: String] = [:]
        newer.write(into: &newerData)
        XCTAssertNotNil(newerData[AgentSharing.customDataKey])
        XCTAssertTrue(AgentSharing(customData: newerData).isEmpty)
        XCTAssertFalse(AgentSharing(customData: newerData).covers(VaultEntry(id: id)))

        for (mine, other) in [(newerData, olderData), (olderData, newerData)] {
            let merged = AgentSharingRecord.merged(mine[AgentSharing.customDataKey], other[AgentSharing.customDataKey])
            let sharing = AgentSharing(customData: [AgentSharing.customDataKey: try XCTUnwrap(merged)])
            XCTAssertTrue(sharing.isEmpty)
            XCTAssertFalse(sharing.covers(VaultEntry(groupPath: ["Agents"])))
        }
    }

    func testSharingAgainInTheSameSecondAsTheUnshareIsTheLaterDecision() throws {
        let id = UUID()
        let now = Date(timeIntervalSince1970: 1_780_272_000)
        var sharing = AgentSharing()
        sharing.set(item: id, shared: true, at: now)
        sharing.set(item: id, shared: false, at: now)
        var unshared: [String: String] = [:]
        sharing.write(into: &unshared)
        sharing.set(item: id, shared: true, at: now)
        var shared: [String: String] = [:]
        sharing.write(into: &shared)
        let merged = AgentSharingRecord.merged(unshared[AgentSharing.customDataKey], shared[AgentSharing.customDataKey])
        XCTAssertTrue(AgentSharing(customData: [AgentSharing.customDataKey: try XCTUnwrap(merged)]).items.contains(id))
    }

    func testAFileWrittenBeforeTimesWereKeptStillShares() {
        let id = UUID()
        let old = #"{"folders":[["Agents"]],"items":["\#(id.uuidString)"],"version":1}"#
        let sharing = AgentSharing(customData: [AgentSharing.customDataKey: old])
        XCTAssertEqual(sharing.items, [id])
        XCTAssertEqual(sharing.folders, [["Agents"]])
        XCTAssertTrue(AgentSharing(customData: [AgentSharing.customDataKey: #"{"items":[]}"#]).isEmpty)
    }

    func testUnreadableDataSharesNothing() {
        XCTAssertTrue(AgentSharing(customData: [AgentSharing.customDataKey: "{not json"]).isEmpty)
    }
}
#endif
