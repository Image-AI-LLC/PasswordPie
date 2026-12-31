import Foundation
@testable import PasswordPieCore
import XCTest

/// Moving an item to another database (`VaultMove.swift`), the record of moved items (`MovedAway`) and the merge rule that
/// keeps a moved item from coming back (docs/ONE_COPY.md, sections 7 and 8). Real KDBX bytes, written and read back.
final class VaultMoveTests: XCTestCase {
    /// When the move is made, in seconds after the fixtures' zero.
    private let moveTime = 100

    private let deployBytes = Data("deploy key".utf8)
    private let oldBytes = Data("old deploy key".utf8)
    private let mailBytes = Data("mail key".utf8)
    private let theirBytes = Data("their bytes".utf8)

    private var original: MergeItem {
        MergeItem(0xA1, "Deploy", password: "v1", modified: 10, binaries: [("old.pem", 2)])
    }

    /// The item that moves: protected and plain fields, tags, an attachment, a custom icon, something the app does not
    /// know, PasswordPie's list of previous passwords, and one earlier version with its own attachment.
    private var moving: MergeItem {
        MergeItem(
            0xA1, "Deploy", password: "s3cret", modified: 20, located: 5,
            fields: [("Token", "tok", true), ("Plain", "plain", false), (PreviousPasswords.key, "{\"v\":1}", true)],
            binaries: [("deploy.pem", 0)],
            history: [original],
            extra: "<Tags>ops;keys</Tags><CustomIconUUID>\(base64UUID(mergeID(0xC1)))</CustomIconUUID><FutureThing a=\"1\">kept</FutureThing>"
        )
    }

    /// The source database: root 0x01, the item in Work/Servers.
    private func sourceCopy(item: MergeItem? = nil) -> MergeCopy {
        var copy = MergeCopy(
            items: [MergeItem(0xA2, "Mail", binaries: [("mail.pem", 1)])],
            groups: [
                MergeGroup(0x10, "Work", items: [MergeItem(0xA0, "First in Work")], groups: [
                    MergeGroup(0x11, "Servers", items: [item ?? moving])
                ]),
                mergeBin()
            ]
        )
        copy.binaries = [deployBytes, mailBytes, oldBytes]
        copy.metaExtra = "<CustomIcons><Icon><UUID>\(base64UUID(mergeID(0xC1)))</UUID><Data>aWNvbg==</Data></Icon></CustomIcons>"
        return copy
    }

    /// Another database: root 0x51, Recycle Bin 0x52, a Work folder without Servers.
    private func destinationCopy(items: [MergeItem] = [], bin: [MergeItem] = []) -> MergeCopy {
        var copy = MergeCopy(
            items: [MergeItem(0xB1, "Theirs", binaries: [("theirs.bin", 0)])] + items,
            groups: [
                MergeGroup(0x60, "Work", items: [MergeItem(0xB2, "Their work item")], groups: [MergeGroup(0x61, "Deeper")]),
                mergeBin(bin, id: 0x52)
            ]
        )
        copy.root.id = 0x51
        copy.recycleBin = 0x52
        copy.binaries = [theirBytes]
        return copy
    }

    // MARK: Helpers

    /// Saved and read back, as the next unlock gets it.
    private func reopen(_ vault: Vault) throws -> Vault {
        var saved = vault
        let data = try KDBX.save(vault: &saved, password: "secret")
        var loaded = try KDBX.load(data: data, password: "secret")
        loaded.noteFileContents(data)
        return loaded
    }

    /// Every entry with this UUID in the file, outside a history: live and in the Recycle Bin.
    private func elements(_ id: UUID, in vault: Vault) -> [XMLTreeElement] {
        guard let file = vault.preserve?.document.rootElement() else { return [] }
        var found: [XMLTreeElement] = []
        walkElements(file) { candidate in
            guard candidate.name == "Entry", candidate.parent?.name == "Group",
                  direct(candidate, "UUID").first.flatMap({ uuidFromBase64($0.stringValue ?? "") }) == id else { return }
            found.append(candidate)
        }
        return found
    }

    private func element(_ id: Int, in vault: Vault) throws -> XMLTreeElement {
        try XCTUnwrap(elements(mergeID(id), in: vault).first)
    }

    private func time(_ name: String, of entry: XMLTreeElement) -> Int? {
        direct(entry, "Times").first.flatMap { direct($0, name).first }?.stringValue.flatMap(parseTime)
            .map { Int($0.timeIntervalSince1970) - 1_780_272_000 }
    }

    /// The element's XML with each attachment reference replaced by the bytes it names in `vault`'s binaries.
    private func withBytes(_ entry: XMLTreeElement, in vault: Vault) -> String {
        let payloads = vault.preserve?.binaryPayloads ?? []
        guard let copy = entry.copy() else { return "" }
        walkElements(copy) { value in
            guard value.name == "Value", value.parent?.name == "Binary", let ref = value.attribute(forName: "Ref") else { return }
            ref.stringValue = Int(ref.stringValue ?? "").flatMap { payloads.indices.contains($0) ? payloads[$0].base64EncodedString() : nil } ?? "dangling"
        }
        return copy.xmlString
    }

    /// Everything about the items other than `except`: their XML, as the file holds them, with each attachment reference
    /// replaced by the bytes it names (a removal may renumber the file's binaries), and their attachments' bytes.
    private func others(_ vault: Vault, except: Int) -> [String] {
        guard let file = vault.preserve?.document.rootElement() else { return [] }
        var lines: [String] = []
        walkElements(file) { candidate in
            guard candidate.name == "Entry", candidate.parent?.name == "Group",
                  let id = direct(candidate, "UUID").first.flatMap({ uuidFromBase64($0.stringValue ?? "") }), id != mergeID(except) else { return }
            lines.append(withBytes(candidate, in: vault))
            for name in vault.attachmentNames(of: id) {
                lines.append("\(id) \(name)=\(vault.attachment(named: name, of: id)?.base64EncodedString() ?? "?")")
            }
        }
        return lines.sorted()
    }

    private func deletions(in vault: Vault) -> [String] {
        mergeContents(vault).filter { $0.hasPrefix("deleted") }
    }

    private func seconds(_ offset: Int) -> Int64 {
        Int64(mergeDate(offset).timeIntervalSince1970)
    }

    private func record(_ states: [Int: (away: Bool, at: Int)]) -> String {
        var converted: [UUID: MovedAwayRecord.State] = [:]
        for (id, state) in states { converted[mergeID(id)] = .init(away: state.away, at: seconds(state.at)) }
        return MovedAwayRecord(states: converted).text ?? ""
    }

    private func movedAway(_ vault: Vault) -> MovedAway {
        MovedAway(customData: vault.customData)
    }

    /// Moves 0xA1 out of `source` into `destination` and returns both files, saved and read back.
    private func move(from source: Vault, into destination: Vault, keepingHistory: Bool = true) throws -> (source: Vault, destination: Vault) {
        let placed = try VaultMove.place(mergeID(0xA1), from: source, into: destination, keepingHistory: keepingHistory, now: mergeDate(moveTime))
        let destination = try reopen(placed.vault)
        let source = try reopen(try VaultMove.remove(mergeID(0xA1), from: source, now: mergeDate(moveTime)))
        return (source, destination)
    }

    // MARK: The record

    func testTheRecordKeepsTheLaterOfTwoStatementsWhicheverCopyIsMergedIntoWhich() {
        let awayEarly = record([0xA1: (true, 10)]), backLater = record([0xA1: (false, 20)])
        for (mine, other) in [(awayEarly, backLater), (backLater, awayEarly)] {
            let merged = MovedAwayRecord(text: MovedAwayRecord.merged(mine, other))
            XCTAssertEqual(merged?.states[mergeID(0xA1)], .init(away: false, at: seconds(20)))
        }
        let backEarly = record([0xA1: (false, 10)]), awayLater = record([0xA1: (true, 20)])
        for (mine, other) in [(backEarly, awayLater), (awayLater, backEarly)] {
            let merged = MovedAwayRecord(text: MovedAwayRecord.merged(mine, other))
            XCTAssertEqual(merged?.states[mergeID(0xA1)], .init(away: true, at: seconds(20)))
        }
    }

    func testAtTheSameSecondTheRecordSaysAway() {
        let away = record([0xA1: (true, 10)]), back = record([0xA1: (false, 10)])
        XCTAssertEqual(MovedAwayRecord.merged(away, back), away)
        XCTAssertEqual(MovedAwayRecord.merged(back, away), away)
    }

    func testARecordThisVersionCannotReadIsLeftAloneAndNeverReplacesOneItCan() {
        let readable = record([0xA1: (true, 10)])
        XCTAssertEqual(MovedAwayRecord.merged("{future", readable), "{future")
        XCTAssertEqual(MovedAwayRecord.merged(readable, "{future"), readable)
        XCTAssertEqual(MovedAwayRecord.merged(nil, readable), readable)
        XCTAssertEqual(MovedAwayRecord.merged(readable, nil), readable)
        XCTAssertNil(MovedAwayRecord.merged(nil, nil))
        // The app's reader does not write over it either.
        var unreadable = MovedAway(customData: [MovedAway.customDataKey: "{future"])
        XCTAssertFalse(unreadable.isReadable)
        unreadable.set(mergeID(0xA1), away: true, at: mergeDate(5))
        var customData = [MovedAway.customDataKey: "{future"]
        unreadable.write(into: &customData)
        XCTAssertEqual(customData, [MovedAway.customDataKey: "{future"])
        // Another version, with a field this one does not know, is left byte for byte too.
        let newer = #"{"version":2,"items":[],"later":true}"#
        XCTAssertNil(MovedAwayRecord(text: newer))
        XCTAssertEqual(MovedAwayRecord.merged(newer, readable), newer)
        XCTAssertFalse(MovedAway(customData: [MovedAway.customDataKey: newer]).isReadable)
    }

    func testTheMergedRecordIsOneTextWhicheverWayItIsMergedAndAnUnchangedOneIsReturnedAsItWas() throws {
        let mine = record([0xA3: (true, 10), 0xA1: (false, 30)])
        let other = record([0xA2: (true, 20), 0xA1: (true, 25)])
        let one = try XCTUnwrap(MovedAwayRecord.merged(mine, other))
        XCTAssertEqual(MovedAwayRecord.merged(other, mine), one)
        XCTAssertNotEqual(one, mine)
        XCTAssertNotEqual(one, other)
        XCTAssertEqual(one, """
        {"items":[{"at":\(seconds(30)),"away":false,"item":"\(mergeID(0xA1).uuidString)"},{"at":\(seconds(20)),"away":true,"item":"\(mergeID(0xA2).uuidString)"},{"at":\(seconds(10)),"away":true,"item":"\(mergeID(0xA3).uuidString)"}],"version":1}
        """)
        // Nothing to add: the very text that was there, even written another way, so nothing is written.
        let handWritten = #"{"version":1,"items":[{"item":"\#(mergeID(0xA1).uuidString)","away":true,"at":\#(seconds(10))}]}"#
        XCTAssertEqual(MovedAwayRecord.merged(handWritten, record([0xA1: (true, 5)])), handWritten)
        XCTAssertEqual(MovedAwayRecord.merged(one, mine), one)
    }

    func testTheAppsReaderAndWriter() {
        var moved = MovedAway(customData: [:])
        XCTAssertTrue(moved.isReadable)
        XCTAssertFalse(moved.isAway(mergeID(0xA1)))
        moved.set(mergeID(0xA1), away: true, at: mergeDate(10).addingTimeInterval(0.7))
        XCTAssertTrue(moved.isAway(mergeID(0xA1)))
        XCTAssertEqual(moved.movedAt(mergeID(0xA1)), mergeDate(10))
        // Moved back with a clock that is behind: still later than what is recorded.
        moved.set(mergeID(0xA1), away: false, at: mergeDate(3))
        XCTAssertFalse(moved.isAway(mergeID(0xA1)))
        XCTAssertNil(moved.movedAt(mergeID(0xA1)))
        var customData = ["Other": "kept"]
        moved.write(into: &customData)
        XCTAssertEqual(customData["Other"], "kept")
        XCTAssertEqual(MovedAwayRecord(text: customData[MovedAway.customDataKey])?.states[mergeID(0xA1)], .init(away: false, at: seconds(11)))
        XCTAssertEqual(MovedAway(customData: customData), moved)
    }

    // MARK: Place

    func testPlaceCarriesTheItemWholeUnderTheSameUUIDIntoItsFolderPath() throws {
        let source = try sourceCopy().vault(), destination = try destinationCopy().vault()
        let placed = try VaultMove.place(mergeID(0xA1), from: source, into: destination, keepingHistory: true, now: mergeDate(moveTime))
        XCTAssertFalse(placed.alreadyThere)
        let vault = try reopen(placed.vault)

        let item = try XCTUnwrap(vault.item(0xA1))
        XCTAssertEqual(item.groupPath, ["Work", "Servers"])
        XCTAssertFalse(item.trashed)
        XCTAssertEqual(item.title, "Deploy")
        XCTAssertEqual(item.password, "s3cret")
        XCTAssertEqual(item.fields.first { $0.key == "Password" }?.protected, true)
        XCTAssertEqual(item.fields.first { $0.key == "Token" }, VaultField(key: "Token", value: "tok", protected: true))
        XCTAssertEqual(item.fields.first { $0.key == "Plain" }, VaultField(key: "Plain", value: "plain", protected: false))
        XCTAssertEqual(item.tags, "ops;keys")
        XCTAssertEqual(vault.attachment(named: "deploy.pem", of: mergeID(0xA1)), deployBytes)
        let entry = try element(0xA1, in: vault)
        XCTAssertEqual(direct(entry, "FutureThing").first?.stringValue, "kept")
        XCTAssertEqual(direct(entry, "CustomIconUUID").first?.stringValue, base64UUID(mergeID(0xC1)))
        let icons = direct(try XCTUnwrap(vault.preserve?.document.rootElement()), "Meta").first.flatMap { direct($0, "CustomIcons").first }
        XCTAssertEqual(icons.map { direct($0, "Icon").compactMap { direct($0, "UUID").first?.stringValue } }, [base64UUID(mergeID(0xC1))])
        // Its place and its modification are now.
        XCTAssertEqual(time("LastModificationTime", of: entry), moveTime)
        XCTAssertEqual(time("LocationChanged", of: entry), moveTime)
        XCTAssertEqual(time("CreationTime", of: entry), 0)
        // The destination's own attachments keep their indexes; the item's bytes come after them.
        XCTAssertEqual(vault.preserve?.binaryPayloads, [theirBytes, deployBytes, oldBytes])
        XCTAssertEqual(vault.attachment(named: "theirs.bin", of: mergeID(0xB1)), theirBytes)
    }

    func testPlaceAddsTheItemAfterTheGroupsOtherItemsAndMakesOnlyTheFoldersThatAreMissing() throws {
        let source = try sourceCopy(item: nil).vault()
        let placed = try VaultMove.place(mergeID(0xA0), from: source, into: try destinationCopy().vault(), keepingHistory: true, now: mergeDate(moveTime))
        let vault = try reopen(placed.vault)
        let work = try XCTUnwrap(try element(0xA0, in: vault).parent as? XMLTreeElement)
        XCTAssertEqual(direct(work, "UUID").first?.stringValue, base64UUID(mergeID(0x60)), "into the Work folder that is there")
        let children = (work.children ?? []).compactMap { ($0 as? XMLTreeElement) }.filter { $0.name == "Entry" || $0.name == "Group" }
        XCTAssertEqual(children.map { direct($0, "UUID").first?.stringValue }, [mergeID(0xB2), mergeID(0xA0), mergeID(0x61)].map(base64UUID))

        let deeper = try reopen(try VaultMove.place(mergeID(0xA1), from: source, into: try destinationCopy().vault(), keepingHistory: true, now: mergeDate(moveTime)).vault)
        XCTAssertEqual(deeper.item(0xA1)?.groupPath, ["Work", "Servers"])
        let servers = try XCTUnwrap(try element(0xA1, in: deeper).parent as? XMLTreeElement)
        XCTAssertEqual(direct(servers, "Name").first?.stringValue, "Servers")
        let outer = try XCTUnwrap(servers.parent as? XMLTreeElement)
        XCTAssertEqual(direct(outer, "UUID").first?.stringValue, base64UUID(mergeID(0x60)), "Servers was made inside the Work that is there")
        XCTAssertEqual(direct(outer, "Group").compactMap { direct($0, "Name").first?.stringValue }, ["Deeper", "Servers"])
    }

    func testWithItsEarlierVersionsTheHistoryComesTrimmedToTheDestinationsLimit() throws {
        let versions = [MergeItem(0xA1, "Deploy", password: "v0", modified: 5), original, MergeItem(0xA1, "Deploy", password: "v2", modified: 15)]
        var item = moving
        item.history = versions
        var destination = destinationCopy()
        destination.historyMaxItems = 2
        let vault = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy(item: item).vault(), into: try destination.vault(), keepingHistory: true, now: mergeDate(moveTime)).vault)
        XCTAssertEqual(vault.historyPasswords(0xA1), ["v1", "v2"])
        XCTAssertEqual(vault.item(0xA1)?.value(for: PreviousPasswords.key), "{\"v\":1}")
        // The earlier version's attachment came too, and points at its bytes in this file.
        let old = try XCTUnwrap(direct(try element(0xA1, in: vault), "History").first.flatMap { direct($0, "Entry").first })
        let ref = try XCTUnwrap(direct(old, "Binary").first.flatMap { direct($0, "Value").first }?.attribute(forName: "Ref")?.stringValue)
        XCTAssertEqual(vault.preserve?.binaryPayloads[try XCTUnwrap(Int(ref))], oldBytes)
    }

    func testTheCurrentVersionOnlyLeavesTheHistoryAndThePreviousPasswordsBehind() throws {
        let vault = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: try destinationCopy().vault(), keepingHistory: false, now: mergeDate(moveTime)).vault)
        let entry = try element(0xA1, in: vault)
        XCTAssertTrue(direct(entry, "History").isEmpty)
        XCTAssertEqual(vault.versions(of: mergeID(0xA1)), [])
        XCTAssertEqual(vault.item(0xA1)?.fields.contains { $0.key == PreviousPasswords.key }, false)
        XCTAssertEqual(vault.item(0xA1)?.password, "s3cret")
        // The earlier version's attachment is not carried into the file either.
        XCTAssertEqual(vault.preserve?.binaryPayloads, [theirBytes, deployBytes])
    }

    func testPlaceDoesNotChangeTheSourceOrItsBytes() throws {
        for keepingHistory in [true, false] {
            let source = try sourceCopy().vault()
            let xml = source.preserve?.document.rootElement()?.xmlString
            let pieces = source.preserve?.pieces
            let baseline = source.fileBaseline
            _ = try VaultMove.place(mergeID(0xA1), from: source, into: try destinationCopy().vault(), keepingHistory: keepingHistory, now: mergeDate(moveTime))
            XCTAssertEqual(source.preserve?.document.rootElement()?.xmlString, xml)
            XCTAssertEqual(source.preserve?.pieces, pieces)
            XCTAssertEqual(source.fileBaseline, baseline)
            XCTAssertEqual(source, try sourceCopy().vault())
        }
    }

    /// A file that writes its times in ISO 8601 (as a KDBX 3 file must) gets the arriving item's times, and the
    /// deletion's, in that form.
    func testTimesAreWrittenAsTheFileWritesThem() throws {
        func isoDatabase(_ copy: MergeCopy) throws -> Vault {
            var xml = copy.xml
            let pattern = try NSRegularExpression(pattern: "<(CreationTime|LastModificationTime|LastAccessTime|ExpiryTime|LocationChanged|DeletionTime)>([^<]+)</")
            for match in pattern.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).reversed() {
                guard let range = Range(match.range(at: 2), in: xml), let date = parseTime(String(xml[range])) else { continue }
                xml.replaceSubrange(range, with: formatTime(date, like: "1970-01-01T00:00:00Z"))
            }
            let data = try KDBX.testingDatabase(xml: xml, binaries: copy.binaries, password: "secret")
            var vault = try KDBX.load(data: data, password: "secret")
            vault.noteFileContents(data)
            return vault
        }
        func times(_ entry: XMLTreeElement) -> [String] {
            var found: [String] = []
            walkElements(entry) { element in
                guard element.parent?.name == "Times", element.name != "Expires", element.name != "UsageCount" else { return }
                found.append(element.stringValue ?? "")
            }
            return found
        }
        let destination = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: try isoDatabase(destinationCopy()), keepingHistory: true, now: mergeDate(moveTime)).vault)
        let arrived = times(try element(0xA1, in: destination))
        XCTAssertEqual(arrived.count, 10, "the item's five times and its earlier version's")
        XCTAssertTrue(arrived.allSatisfy { $0.contains("-") && $0.contains(":") }, "\(arrived)")
        XCTAssertEqual(time("LastModificationTime", of: try element(0xA1, in: destination)), moveTime)

        let source = try reopen(try VaultMove.remove(mergeID(0xA1), from: try isoDatabase(sourceCopy()), now: mergeDate(moveTime)))
        let deletion = source.preserve?.document.rootElement().flatMap { direct($0, "Root").first }
            .flatMap { direct($0, "DeletedObjects").first }.flatMap { direct($0, "DeletedObject").first }.flatMap { direct($0, "DeletionTime").first }?.stringValue
        XCTAssertEqual(deletion, formatTime(mergeDate(moveTime), like: "1970-01-01T00:00:00Z"))
    }

    func testTheDestinationsOtherItemsAreUntouchedThroughASaveAndARead() throws {
        let destination = try destinationCopy(bin: [MergeItem(0xB9, "Trashed there", located: 3)]).vault()
        let before = others(destination, except: 0xA1)
        let placed = try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: destination, keepingHistory: true, now: mergeDate(moveTime))
        XCTAssertEqual(placed.vault.fileBaseline, destination.fileBaseline, "saved as the destination would be")
        let vault = try reopen(placed.vault)
        XCTAssertEqual(others(vault, except: 0xA1), before)
        XCTAssertEqual(Set(vault.entries.map(\.id)), Set(destination.entries.map(\.id)).union([mergeID(0xA1)]))
        XCTAssertEqual(vault.rootGroupID, mergeID(0x51))
    }

    func testPlacingAgainWhatIsAlreadyThereChangesNothing() throws {
        let source = try sourceCopy().vault()
        // The first Move wrote the destination, without the history, and the source's write failed.
        let once = try reopen(try VaultMove.place(mergeID(0xA1), from: source, into: try destinationCopy().vault(), keepingHistory: false, now: mergeDate(moveTime)).vault)
        for keepingHistory in [false, true] {
            let again = try VaultMove.place(mergeID(0xA1), from: source, into: once, keepingHistory: keepingHistory, now: mergeDate(moveTime + 50))
            XCTAssertTrue(again.alreadyThere)
            XCTAssertEqual(again.vault, once)
            XCTAssertEqual(again.vault.preserve?.document.rootElement()?.xmlString, once.preserve?.document.rootElement()?.xmlString)
        }
    }

    func testADifferentVersionInTheDestinationIsRefused() throws {
        let destination = try destinationCopy(items: [MergeItem(0xA1, "Deploy", password: "other", modified: 30)]).vault()
        XCTAssertThrowsError(try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: destination, keepingHistory: true, now: mergeDate(moveTime))) {
            XCTAssertEqual($0 as? VaultMove.Problem, .differentVersionThere)
        }
    }

    func testACopyInTheDestinationsRecycleBinBecomesPartOfTheArrivingItemsHistory() throws {
        // The bin's copy has the version the source also holds in its history, and two of its own.
        let binCopy = MergeItem(0xA1, "Deploy", password: "binned", modified: 12, located: 13, history: [MergeItem(0xA1, "Deploy", password: "v0", modified: 5), original])
        let vault = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: try destinationCopy(bin: [binCopy]).vault(), keepingHistory: true, now: mergeDate(moveTime)).vault)
        XCTAssertEqual(elements(mergeID(0xA1), in: vault).count, 1, "one item, out of the bin")
        XCTAssertEqual(vault.item(0xA1)?.trashed, false)
        XCTAssertEqual(vault.item(0xA1)?.groupPath, ["Work", "Servers"])
        XCTAssertEqual(vault.historyPasswords(0xA1), ["v0", "v1", "binned"])
        XCTAssertEqual(vault.historyTimes(0xA1), [5, 10, 12])

        // Without the source's history, the destination's own versions are still kept.
        let current = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: try destinationCopy(bin: [binCopy]).vault(), keepingHistory: false, now: mergeDate(moveTime)).vault)
        XCTAssertEqual(current.historyPasswords(0xA1), ["v0", "v1", "binned"])
    }

    func testPlaceRefusesWhatCannotBeMoved() throws {
        let source = try sourceCopy().vault(), destination = try destinationCopy().vault()
        func problem(_ body: () throws -> Any) -> VaultMove.Problem? {
            do {
                _ = try body()
                return nil
            } catch {
                return error as? VaultMove.Problem
            }
        }
        let fresh = Vault(entries: [VaultEntry(id: mergeID(0xA1), fields: [VaultField(key: "Title", value: "New")])], kdf: .fastTest)
        XCTAssertEqual(problem { try VaultMove.place(mergeID(0xA1), from: fresh, into: destination, keepingHistory: true, now: mergeDate(moveTime)) }, .notADatabase)
        XCTAssertEqual(problem { try VaultMove.place(mergeID(0xA1), from: source, into: fresh, keepingHistory: true, now: mergeDate(moveTime)) }, .notADatabase)
        XCTAssertEqual(problem { try VaultMove.place(mergeID(0xA1), from: source, into: try MergeCopy().vault(), keepingHistory: true, now: mergeDate(moveTime)) }, .sameDatabase)
        XCTAssertEqual(problem { try VaultMove.place(mergeID(0xEE), from: source, into: destination, keepingHistory: true, now: mergeDate(moveTime)) }, .notFound)
        var trashed = sourceCopy()
        trashed.root.groups[1].items = [MergeItem(0xA7, "Trashed", located: 3)]
        XCTAssertEqual(problem { try VaultMove.place(mergeID(0xA7), from: try trashed.vault(), into: destination, keepingHistory: true, now: mergeDate(moveTime)) }, .inRecycleBin)
        XCTAssertEqual(problem { try VaultMove.remove(mergeID(0xA7), from: try trashed.vault(), now: mergeDate(moveTime)) }, .inRecycleBin)
        XCTAssertEqual(problem { try VaultMove.remove(mergeID(0xEE), from: source, now: mergeDate(moveTime)) }, .notFound)
        XCTAssertEqual(problem { try VaultMove.remove(mergeID(0xA1), from: fresh, now: mergeDate(moveTime)) }, .notADatabase)
        var unreadable = sourceCopy()
        unreadable.customData = [(MovedAway.customDataKey, "{future", nil)]
        XCTAssertEqual(problem { try VaultMove.remove(mergeID(0xA1), from: try unreadable.vault(), now: mergeDate(moveTime)) }, .unreadableRecord)
    }

    func testAnItemMovedBackIsNoLongerMarkedAway() throws {
        var destination = destinationCopy()
        destination.customData = [(MovedAway.customDataKey, record([0xA1: (true, 50), 0xA9: (true, 40)]), nil), ("Other", "kept", nil)]
        let vault = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: try destination.vault(), keepingHistory: true, now: mergeDate(moveTime)).vault)
        XCTAssertFalse(movedAway(vault).isAway(mergeID(0xA1)))
        XCTAssertTrue(movedAway(vault).isAway(mergeID(0xA9)))
        XCTAssertEqual(MovedAwayRecord(text: vault.customData[MovedAway.customDataKey])?.states[mergeID(0xA1)], .init(away: false, at: seconds(moveTime)))
        XCTAssertEqual(vault.customData["Other"], "kept")
    }

    /// A destination whose record of moved items this version cannot read is refused: the item could not be noted as
    /// back, and a PasswordPie that reads the record would put it in the Recycle Bin at its next merge.
    func testADestinationWhoseRecordThisVersionCannotReadIsRefused() throws {
        var destination = destinationCopy()
        let newer = #"{"version":2,"items":[{"item":"\#(mergeID(0xA1).uuidString)","away":true}],"later":true}"#
        destination.customData = [(MovedAway.customDataKey, newer, nil)]
        XCTAssertThrowsError(try VaultMove.place(mergeID(0xA1), from: try sourceCopy().vault(), into: try destination.vault(), keepingHistory: true, now: mergeDate(moveTime))) {
            XCTAssertEqual($0 as? VaultMove.Problem, .unreadableRecordThere)
        }
    }

    // MARK: Remove

    func testRemoveDeletesTheItemForGoodListsTheDeletionAndRecordsTheMove() throws {
        var copy = sourceCopy()
        copy.customData = [("Other", "kept", nil)]
        let source = try copy.vault()
        let before = others(source, except: 0xA1)
        let removed = try VaultMove.remove(mergeID(0xA1), from: source, now: mergeDate(moveTime).addingTimeInterval(0.6))
        XCTAssertNil(removed.item(0xA1), "gone from the model")
        XCTAssertEqual(removed.fileBaseline, source.fileBaseline)

        let vault = try reopen(removed)
        XCTAssertNil(vault.item(0xA1))
        XCTAssertEqual(elements(mergeID(0xA1), in: vault), [], "not in the Recycle Bin, nowhere")
        XCTAssertEqual(deletions(in: vault), ["deleted \(mergeID(0xA1).uuidString) at \(moveTime)"])
        let deletionTime = try XCTUnwrap(vault.preserve?.document.rootElement().flatMap { direct($0, "Root").first }
            .flatMap { direct($0, "DeletedObjects").first }.flatMap { direct($0, "DeletedObject").first }.flatMap { direct($0, "DeletionTime").first }?.stringValue)
        XCTAssertEqual(deletionTime, mergeTime(moveTime), "written as the file writes times")
        XCTAssertTrue(movedAway(vault).isAway(mergeID(0xA1)))
        XCTAssertEqual(movedAway(vault).movedAt(mergeID(0xA1)), mergeDate(moveTime))
        XCTAssertEqual(vault.customData["Other"], "kept")
        XCTAssertEqual(others(vault, except: 0xA1), before)
        XCTAssertEqual(vault.entries.count, source.entries.count - 1)
    }

    func testSavingTheSourceThroughItsFileDoesNotBringTheItemBack() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vault-move-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Source.kdbx")
        try sourceCopy().data().write(to: url)
        let source = try VaultFile.openRecovering(url: url, password: "secret")

        let removed = try VaultMove.remove(mergeID(0xA1), from: source, now: mergeDate(moveTime))
        let saved = try VaultFile.save(removed, to: url, password: "secret", keyFile: nil)
        XCTAssertTrue(saved.wrote)
        XCTAssertNil(saved.merge)
        let file = try KDBX.load(data: Data(contentsOf: url), password: "secret")
        XCTAssertNil(file.item(0xA1))
        XCTAssertEqual(elements(mergeID(0xA1), in: file), [])
        XCTAssertTrue(movedAway(file).isAway(mergeID(0xA1)))
    }

    // MARK: Not coming back

    func testAnUnchangedCopyElsewhereLosesTheItemAndNothingIsListed() throws {
        let other = try sourceCopy().vault()
        let source = try move(from: try sourceCopy().vault(), into: try destinationCopy().vault()).source
        let one = try merged(other, into: source)
        let two = try merged(source, into: other)
        for outcome in [one, two] {
            XCTAssertEqual(elements(mergeID(0xA1), in: outcome.vault), [])
            XCTAssertEqual(outcome.report.changedOnBoth, [])
            XCTAssertNil(outcome.vault.customData[MergeConflictLog.customDataKey])
            XCTAssertTrue(MovedAway(customData: outcome.vault.customData).isAway(mergeID(0xA1)))
        }
        XCTAssertEqual(mergeContents(one.vault), mergeContents(two.vault))
        XCTAssertFalse(one.report.changed, "the source already holds everything")
        XCTAssertFalse(try merged(two.vault, into: one.vault).report.changed)
    }

    /// The other Mac changed the item after it was moved and before it saw the move.
    private func changedAfterTheMove(at offset: Int, previous: [MergeItem] = []) -> MergeItem {
        MergeItem(0xA1, "Deploy (edited)", password: "edited-\(offset)", modified: offset, located: 5, binaries: [("deploy.pem", 0)], history: [original] + previous)
    }

    func testAChangeMadeElsewhereAfterTheMoveEndsInTheRecycleBinAndIsListedWhicheverWayTheMergeRuns() throws {
        let source = try move(from: try sourceCopy().vault(), into: try destinationCopy().vault()).source
        let other = try sourceCopy(item: changedAfterTheMove(at: moveTime + 10)).vault()

        let one = try merged(other, into: source)
        let two = try merged(source, into: other)
        let record = MergeConflictLog.Record(item: mergeID(0xA1), kept: seconds(moveTime + 10), older: seconds(moveTime))
        for outcome in [one, two] {
            let item = try XCTUnwrap(outcome.vault.item(0xA1))
            XCTAssertTrue(item.trashed)
            XCTAssertEqual(item.password, "edited-\(moveTime + 10)", "the other Mac's change is kept")
            XCTAssertEqual(elements(mergeID(0xA1), in: outcome.vault).count, 1)
            XCTAssertEqual(outcome.report.changedOnBoth, [
                VaultMergeReport.Item(id: mergeID(0xA1), title: "Deploy (edited)", kept: mergeDate(moveTime + 10), older: mergeDate(moveTime))
            ])
            XCTAssertEqual(MergeConflictLog.records(in: outcome.vault.customData), [record])
            // Placed at the later of its change and the move, not at the time of the merge.
            XCTAssertEqual(time("LocationChanged", of: try element(0xA1, in: outcome.vault)), moveTime + 10)
            XCTAssertTrue(outcome.report.changed)
        }
        XCTAssertEqual(mergeContents(one.vault), mergeContents(two.vault))
        // The same element, attachment references aside: each file numbers its own binaries.
        XCTAssertEqual(try withBytes(element(0xA1, in: one.vault), in: one.vault), try withBytes(element(0xA1, in: two.vault), in: two.vault))
        // Again, with any of the copies: nothing changes, nothing is listed again.
        for again in [source, other, two.vault] {
            let outcome = try merged(again, into: one.vault)
            XCTAssertFalse(outcome.report.changed)
            XCTAssertEqual(outcome.report.changedOnBoth, [])
        }
        XCTAssertFalse(try merged(one.vault, into: two.vault).report.changed)
    }

    func testEachLaterChangeElsewhereEndsInTheRecycleBinAgainAndIsListedAgain() throws {
        let source = try move(from: try sourceCopy().vault(), into: try destinationCopy().vault()).source
        let first = changedAfterTheMove(at: moveTime + 10)
        let merged1 = try merged(try sourceCopy(item: first).vault(), into: source).vault
        // The other Mac, still without the move, edits the item once more.
        var firstVersion = first
        firstVersion.history = []
        let again = try sourceCopy(item: changedAfterTheMove(at: moveTime + 20, previous: [firstVersion])).vault()

        let one = try merged(again, into: merged1)
        let two = try merged(merged1, into: again)
        for outcome in [one, two] {
            XCTAssertEqual(outcome.vault.item(0xA1)?.trashed, true)
            XCTAssertEqual(outcome.vault.item(0xA1)?.password, "edited-\(moveTime + 20)")
            XCTAssertEqual(outcome.report.changedOnBoth.map(\.id), [mergeID(0xA1)])
            XCTAssertEqual(outcome.report.changedOnBoth.first?.kept, mergeDate(moveTime + 20))
            XCTAssertEqual(MergeConflictLog.records(in: outcome.vault.customData), [
                MergeConflictLog.Record(item: mergeID(0xA1), kept: seconds(moveTime + 10), older: seconds(moveTime)),
                MergeConflictLog.Record(item: mergeID(0xA1), kept: seconds(moveTime + 20), older: seconds(moveTime))
            ])
        }
        XCTAssertEqual(mergeContents(one.vault), mergeContents(two.vault))
        XCTAssertFalse(try merged(again, into: one.vault).report.changed)
        XCTAssertFalse(try merged(two.vault, into: one.vault).report.changed)
    }

    func testAnItemMovedBackLaterStaysWhereItIs() throws {
        let moved = try move(from: try sourceCopy().vault(), into: try destinationCopy().vault())
        // Moved back from the destination into the source, later.
        let back = try VaultMove.place(mergeID(0xA1), from: moved.destination, into: moved.source, keepingHistory: true, now: mergeDate(moveTime + 50))
        let source = try reopen(back.vault)
        XCTAssertFalse(movedAway(source).isAway(mergeID(0xA1)))
        // A copy of the source that the other Mac changed after the first move and before the move back.
        let other = try sourceCopy(item: changedAfterTheMove(at: moveTime + 10)).vault()
        for outcome in [try merged(other, into: source), try merged(source, into: other)] {
            XCTAssertEqual(outcome.vault.item(0xA1)?.trashed, false)
            XCTAssertEqual(outcome.vault.item(0xA1)?.title, "Deploy")
            XCTAssertFalse(MovedAway(customData: outcome.vault.customData).isAway(mergeID(0xA1)))
        }
    }

    func testTheRuleFollowsTheLaterOfAMoveAndAMoveBack() throws {
        func copies(_ here: [Int: (away: Bool, at: Int)], _ there: [Int: (away: Bool, at: Int)]) throws -> (Vault, Vault) {
            var one = MergeCopy(items: [MergeItem(0xA1, "Bank", modified: 30)], groups: [mergeBin()])
            one.customData = [(MovedAway.customDataKey, record(here), nil)]
            var two = MergeCopy(items: [MergeItem(0xA1, "Bank", modified: 30)], groups: [mergeBin()])
            two.customData = [(MovedAway.customDataKey, record(there), nil)]
            return (try one.vault(), try two.vault())
        }
        let (movedBack, movedAway) = try copies([0xA1: (false, 20)], [0xA1: (true, 10)])
        for outcome in [try merged(movedBack, into: movedAway), try merged(movedAway, into: movedBack)] {
            XCTAssertEqual(outcome.vault.item(0xA1)?.trashed, false)
            XCTAssertEqual(outcome.report.changedOnBoth, [])
        }
        let (stillBack, awayAgain) = try copies([0xA1: (false, 10)], [0xA1: (true, 20)])
        for outcome in [try merged(stillBack, into: awayAgain), try merged(awayAgain, into: stillBack)] {
            XCTAssertEqual(outcome.vault.item(0xA1)?.trashed, true)
            XCTAssertEqual(outcome.report.changedOnBoth.map(\.id), [mergeID(0xA1)])
        }
    }

    func testTheMergeJoinsTheRecordsItemByItem() throws {
        var here = MergeCopy(items: [MergeItem(0xA3, "Other")])
        here.customData = [(MovedAway.customDataKey, record([0xA1: (true, 10), 0xA2: (false, 30)]), nil)]
        var there = MergeCopy(items: [MergeItem(0xA3, "Other")])
        there.customData = [(MovedAway.customDataKey, record([0xA1: (false, 20), 0xA2: (true, 25)]), nil)]
        let one = try merged(try there.vault(), into: try here.vault())
        let two = try merged(try here.vault(), into: try there.vault())
        for outcome in [one, two] {
            XCTAssertEqual(MovedAwayRecord(text: outcome.vault.customData[MovedAway.customDataKey])?.states, [
                mergeID(0xA1): .init(away: false, at: seconds(20)), mergeID(0xA2): .init(away: false, at: seconds(30))
            ])
        }
        XCTAssertEqual(one.vault.customData, two.vault.customData)
        XCTAssertFalse(try merged(try there.vault(), into: one.vault).report.changed)
    }

    func testAnItemAlreadyInTheRecycleBinIsLeftAloneAndNotListed() throws {
        var here = MergeCopy(groups: [mergeBin([MergeItem(0xA1, "Bank", modified: 30, located: 30)])])
        here.customData = [(MovedAway.customDataKey, record([0xA1: (true, 10)]), nil)]
        let there = MergeCopy(groups: [mergeBin([MergeItem(0xA1, "Bank", modified: 30, located: 30)])])
        let one = try merged(try there.vault(), into: try here.vault())
        XCTAssertFalse(one.report.changed)
        XCTAssertEqual(one.report.changedOnBoth, [])
        let two = try merged(try here.vault(), into: try there.vault())
        XCTAssertEqual(two.report.changedOnBoth, [])
        XCTAssertEqual(time("LocationChanged", of: try element(0xA1, in: two.vault)), 30)
    }

    func testADatabaseWithoutARecycleBinGetsTheSameOneWhicheverWayTheMergeRuns() throws {
        var here = MergeCopy(items: [MergeItem(0xA2, "Other")])
        here.recycleBin = nil
        here.customData = [(MovedAway.customDataKey, record([0xA1: (true, 10)]), nil)]
        var there = MergeCopy(items: [MergeItem(0xA1, "Bank", modified: 30), MergeItem(0xA2, "Other")])
        there.recycleBin = nil
        let one = try merged(try there.vault(), into: try here.vault())
        let two = try merged(try here.vault(), into: try there.vault())
        XCTAssertEqual(one.vault.item(0xA1)?.trashed, true)
        XCTAssertEqual(mergeContents(one.vault), mergeContents(two.vault))
        let bin = try XCTUnwrap(one.vault.preserve?.recycleBinID())
        XCTAssertEqual(two.vault.preserve?.recycleBinID(), bin)
        XCTAssertFalse(try merged(two.vault, into: one.vault).report.changed)
        XCTAssertFalse(try merged(one.vault, into: two.vault).report.changed)
    }

    func testAnOlderDeletionInAnotherCopyOfTheDestinationDoesNotRemoveTheArrivedItem() throws {
        // The item left this database once, before it changed at 20; a copy of the destination still lists that.
        var destination = destinationCopy()
        destination.deleted = [(0xA1, 40)]
        var otherCopy = destinationCopy()
        otherCopy.deleted = [(0xA1, 40)]
        let arrived = try move(from: try sourceCopy().vault(), into: try destination.vault()).destination
        XCTAssertEqual(deletions(in: arrived), [], "the destination no longer lists it as deleted")
        let elsewhere = try otherCopy.vault()
        for outcome in [try merged(elsewhere, into: arrived), try merged(arrived, into: elsewhere)] {
            XCTAssertEqual(outcome.vault.item(0xA1)?.trashed, false)
            XCTAssertEqual(outcome.vault.item(0xA1)?.password, "s3cret")
            XCTAssertEqual(deletions(in: outcome.vault), [])
        }
    }

    // MARK: The moved item's attachments leave the source

    private let shared = Data("shared".utf8), historyOnly = Data("history only".utf8), binned = Data("binned".utf8)
    private let stray = Data("stray, named by nothing".utf8), current = Data("current".utf8), olderBytes = Data("older".utf8)

    /// Binaries: 0 the item's own, 1 shared by the item and two others, 2 shared by the item's earlier version and an
    /// item in the Recycle Bin, 3 another item's earlier version's, 4 the binned item's own, 5 named by nothing before
    /// the move, 6 another item's current, 7 the item's earlier version's own.
    private func attachmentsCopy() -> MergeCopy {
        var copy = MergeCopy(
            items: [
                MergeItem(0xA1, "Deploy", modified: 20, binaries: [("deploy.pem", 0), ("shared.txt", 1)],
                          history: [MergeItem(0xA1, "Deploy", password: "v1", modified: 10, binaries: [("old.pem", 2), ("older.pem", 7)])]),
                MergeItem(0xA2, "Shares", binaries: [("shared.txt", 1)]),
                MergeItem(0xA3, "Shares too", binaries: [("same.txt", 1)]),
                MergeItem(0xA4, "Has history", modified: 9, binaries: [("current.bin", 6)], history: [MergeItem(0xA4, "Has history", binaries: [("old.bin", 3)])])
            ],
            groups: [mergeBin([MergeItem(0xA7, "Binned", located: 3, binaries: [("binned.bin", 4), ("old.pem", 2)])])]
        )
        copy.binaries = [deployBytes, shared, oldBytes, historyOnly, binned, stray, current, olderBytes]
        return copy
    }

    /// The bytes each `Binary` of the item and of its earlier versions names, by version and name.
    private func attachmentBytes(_ id: Int, in vault: Vault) throws -> [String: Data] {
        let payloads = vault.preserve?.binaryPayloads ?? []
        var found: [String: Data] = [:]
        let entry = try element(id, in: vault)
        let versions = [entry] + direct(entry, "History").flatMap { direct($0, "Entry") }
        for (index, version) in versions.enumerated() {
            for binary in direct(version, "Binary") {
                let name = direct(binary, "Key").first?.stringValue ?? ""
                let ref = try XCTUnwrap(direct(binary, "Value").first?.attribute(forName: "Ref")?.stringValue.flatMap { Int($0) })
                found["\(index) \(name)"] = payloads.indices.contains(ref) ? payloads[ref] : Data("dangling".utf8)
            }
        }
        return found
    }

    func testRemoveTakesTheBytesOnlyTheMovedItemNamedOutOfTheFile() throws {
        let source = try attachmentsCopy().vault()
        let before = try [0xA2, 0xA3, 0xA4, 0xA7].map { try attachmentBytes($0, in: source) }
        let vault = try reopen(try VaultMove.remove(mergeID(0xA1), from: source, now: mergeDate(moveTime)))

        // The item's own bytes and its earlier version's own are gone; what anything else names stays (in the Recycle
        // Bin too), and so does what nothing named before the move: only this removal's leftovers are taken out.
        XCTAssertEqual(vault.preserve?.binaryPayloads, [shared, oldBytes, historyOnly, binned, stray, current])
        XCTAssertEqual(try [0xA2, 0xA3, 0xA4, 0xA7].map { try attachmentBytes($0, in: vault) }, before)
        XCTAssertEqual(vault.attachment(named: "shared.txt", of: mergeID(0xA2)), shared)
        XCTAssertEqual(vault.attachment(named: "same.txt", of: mergeID(0xA3)), shared)
        XCTAssertEqual(vault.attachment(named: "current.bin", of: mergeID(0xA4)), current)
        XCTAssertEqual(try attachmentBytes(0xA4, in: vault)["1 old.bin"], historyOnly)
        XCTAssertEqual(try attachmentBytes(0xA7, in: vault)["0 binned.bin"], binned)
        XCTAssertEqual(try attachmentBytes(0xA7, in: vault)["0 old.pem"], oldBytes)
    }

    /// The source merged with an older copy of itself that still has the item, unchanged: the deletion removes it either
    /// way. Merged into the source, the bytes do not come back. Merged into the older copy, that copy's pool keeps them,
    /// named by nothing, as a merge keeps the bytes of any item a deletion removes (the merge never purges).
    func testMergingWithAnOlderCopyDoesNotBringTheItemBack() throws {
        let older = try attachmentsCopy().vault()
        let removed = try reopen(try VaultMove.remove(mergeID(0xA1), from: try attachmentsCopy().vault(), now: mergeDate(moveTime)))
        let intoSource = try merged(older, into: removed)
        XCTAssertEqual(elements(mergeID(0xA1), in: intoSource.vault), [])
        XCTAssertFalse(intoSource.report.changed)
        XCTAssertEqual(intoSource.vault.preserve?.binaryPayloads.contains(deployBytes), false)
        XCTAssertEqual(intoSource.vault.preserve?.binaryPayloads.contains(olderBytes), false)

        let intoOlder = try merged(removed, into: older)
        XCTAssertEqual(elements(mergeID(0xA1), in: intoOlder.vault), [])
        XCTAssertEqual(intoOlder.vault.preserve?.binaryPayloads.contains(deployBytes), true, "the older copy's own pool, as merges leave it")
        XCTAssertEqual(mergeContents(intoSource.vault), mergeContents(intoOlder.vault))
    }

    // MARK: Attachments the file's binaries do not hold

    private let metaBinaries = "<Binaries><Binary ID=\"0\" Compressed=\"False\">ZGF0YQ==</Binary></Binaries>"

    func testAnAttachmentNotInTheFilesBinariesIsRefusedBeforeAnythingIsMoved() throws {
        let destination = try destinationCopy().vault()
        func refused(_ copy: MergeCopy, into: Vault? = nil, keepingHistory: Bool = true, line: UInt = #line) throws {
            XCTAssertThrowsError(try VaultMove.place(mergeID(0xA1), from: try copy.vault(), into: into ?? destination, keepingHistory: keepingHistory, now: mergeDate(moveTime)), line: line) {
                XCTAssertEqual($0 as? VaultMove.Problem, .attachmentsNotSupported, line: line)
            }
        }
        // A KDBX 3 style `Meta/Binaries` in the source, which a reference might mean.
        var oldStyle = sourceCopy()
        oldStyle.metaExtra += metaBinaries
        try refused(oldStyle)
        // A reference to bytes the file does not hold.
        var dangling = sourceCopy(item: MergeItem(0xA1, "Deploy", modified: 20, binaries: [("gone.pem", 9)]))
        dangling.binaries = []
        try refused(dangling)
        // In an earlier version only: refused with the history, moved without it.
        let inHistory = sourceCopy(item: MergeItem(0xA1, "Deploy", modified: 20, history: [MergeItem(0xA1, "Deploy", binaries: [("gone.pem", 9)])]))
        try refused(inHistory)
        let current = try VaultMove.place(mergeID(0xA1), from: try inHistory.vault(), into: destination, keepingHistory: false, now: mergeDate(moveTime))
        XCTAssertNotNil(current.vault.item(0xA1))
        // A destination with `Meta/Binaries`, where a new reference could mean those.
        var oldDestination = destinationCopy()
        oldDestination.metaExtra += metaBinaries
        try refused(sourceCopy(), into: try oldDestination.vault())
        // An item without attachments still moves from such a file.
        var plain = sourceCopy(item: MergeItem(0xA1, "Deploy", modified: 20))
        plain.metaExtra += metaBinaries
        let moved = try reopen(try VaultMove.place(mergeID(0xA1), from: try plain.vault(), into: destination, keepingHistory: true, now: mergeDate(moveTime)).vault)
        XCTAssertEqual(moved.item(0xA1)?.title, "Deploy")
    }

    /// A reference in such a file may mean `Meta/Binaries`: nothing is renumbered or taken out there.
    func testRemoveLeavesTheBinariesOfAFileThatAlsoKeepsMetaBinaries() throws {
        var oldStyle = sourceCopy()
        oldStyle.metaExtra += metaBinaries
        let vault = try reopen(try VaultMove.remove(mergeID(0xA1), from: try oldStyle.vault(), now: mergeDate(moveTime)))
        XCTAssertNil(vault.item(0xA1))
        XCTAssertEqual(vault.preserve?.binaryPayloads, [deployBytes, mailBytes, oldBytes])
        XCTAssertEqual(vault.attachment(named: "mail.pem", of: mergeID(0xA2)), mailBytes)
    }

    func testAnAttachmentHeldInTheItemItselfComesWithIt() throws {
        let zipped = try gzipCompress(Data("zipped key".utf8)).base64EncodedString()
        let item = MergeItem(0xA1, "Deploy", modified: 20, extra: "<Binary><Key>inline.pem</Key><Value>\(Data("inline key".utf8).base64EncodedString())</Value></Binary><Binary><Key>zipped.pem</Key><Value Compressed=\"True\">\(zipped)</Value></Binary>")
        let vault = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy(item: item).vault(), into: try destinationCopy().vault(), keepingHistory: true, now: mergeDate(moveTime)).vault)
        XCTAssertEqual(vault.attachment(named: "inline.pem", of: mergeID(0xA1)), Data("inline key".utf8))
        XCTAssertEqual(vault.attachment(named: "zipped.pem", of: mergeID(0xA1)), Data("zipped key".utf8))
        XCTAssertEqual(vault.preserve?.binaryPayloads, [theirBytes])
    }

    func testThePreviousParentGroupOfAnotherDatabaseIsNotCarried() throws {
        let previous = "<PreviousParentGroup>\(base64UUID(mergeID(0x10)))</PreviousParentGroup>"
        var item = moving
        item.extra += previous
        item.history = [MergeItem(0xA1, "Deploy", password: "v1", modified: 10, extra: previous)]
        let vault = try reopen(try VaultMove.place(mergeID(0xA1), from: try sourceCopy(item: item).vault(), into: try destinationCopy().vault(), keepingHistory: true, now: mergeDate(moveTime)).vault)
        var found: [XMLTreeElement] = []
        walkElements(try element(0xA1, in: vault)) { if $0.name == "PreviousParentGroup" { found.append($0) } }
        XCTAssertEqual(found, [])
        XCTAssertEqual(vault.historyPasswords(0xA1), ["v1"])
    }

    // MARK: KeePassXC

    /// KeePassXC opens a destination written by `place` and a source written by `remove` and says nothing, in particular
    /// not that a binary is named by no item: the moved item's attachment bytes left the source.
    func testKeePassXCOpensBothFilesOfAMove() throws {
        let cli = ["/opt/homebrew/bin/keepassxc-cli", "/usr/local/bin/keepassxc-cli", "/Applications/KeePassXC.app/Contents/MacOS/keepassxc-cli"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let cli else { throw XCTSkip("keepassxc-cli is not installed") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vault-move-kpxc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Without the element KeePassXC does not know, which it reports as skipped.
        var item = moving
        item.extra = "<Tags>ops;keys</Tags><CustomIconUUID>\(base64UUID(mergeID(0xC1)))</CustomIconUUID>"
        let moved = try move(from: try sourceCopy(item: item).vault(), into: try destinationCopy(bin: [MergeItem(0xA1, "Deploy", password: "binned", modified: 12, located: 13)]).vault())
        let notes = ["destination": [String](), "source": [String]()]
        for (name, vault, expect, absent) in [("destination", moved.destination, "Deploy", ""), ("source", moved.source, "Mail", "Deploy")] {
            var saved = vault
            let url = directory.appendingPathComponent("\(name).kdbx")
            try KDBX.save(vault: &saved, password: "secret").write(to: url)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = ["ls", "-R", "-f", url.path]
            let input = Pipe(), output = Pipe(), errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            input.fileHandleForWriting.write(Data("secret\n".utf8))
            try input.fileHandleForWriting.close()
            let listed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let warned = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(name): \(warned)")
            XCTAssertTrue(listed.contains(expect), "\(name): \(listed)")
            if !absent.isEmpty { XCTAssertFalse(listed.contains(absent), "\(name): \(listed)") }
            let lines = warned.split(separator: "\n").map(String.init).filter { !$0.lowercased().contains("enter password") }
            XCTAssertEqual(lines.sorted(), notes[name], "\(name): what KeePassXC said")
        }
    }
}
