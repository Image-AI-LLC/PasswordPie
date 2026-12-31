import Foundation

// Moving an item to another database (docs/ONE_COPY.md, "Move to Another Database…"), in two halves the app writes one
// after the other: first the destination gets the item, then, only once the destination's file holds it, the source loses
// it. Both are done on the decrypted documents, as a merge is (`KDBXMerge.swift`): the item's element is carried whole,
// with its attachments copied into the destination's own binary pool the way a merge copies them, so nothing the app does
// not model is lost on the way.
//
// The source keeps a record that the item was moved away (`MovedAway`), and every merge puts a copy of it that another Mac
// changed after the move into the Recycle Bin, so a moved item does not come back as a second live copy.

public enum VaultMove {
    public enum Problem: Error, Equatable, Sendable {
        /// The source or the destination is not a KeePass database this process read or wrote.
        case notADatabase
        /// The destination is a copy of the source: the same root group.
        case sameDatabase
        /// The source does not hold the item.
        case notFound
        /// The source holds the item in its Recycle Bin only.
        case inRecycleBin
        /// The destination already holds another version of the item outside its Recycle Bin.
        case differentVersionThere
        /// The source holds a record of moved items that this version cannot read, so the move could not be recorded.
        case unreadableRecord
        /// The destination holds a record of moved items that this version cannot read, so the item could not be noted
        /// as back there, and a version that reads the record would put it in the Recycle Bin at its next merge.
        case unreadableRecordThere
        /// The item, or an earlier version that would go with it, has an attachment that is not in the file's own list
        /// of binaries: a reference to bytes the file does not hold, or a file that also keeps KDBX 3 `Meta/Binaries`.
        /// Moving it could lose the bytes, so nothing is moved.
        case attachmentsNotSupported
    }

    public struct Placed: Equatable, Sendable {
        public var vault: Vault
        /// The destination already held this version of the item: `vault` is the destination unchanged, and only the
        /// source is left to write.
        public var alreadyThere: Bool

        public init(vault: Vault, alreadyThere: Bool) {
            self.vault = vault
            self.alreadyThere = alreadyThere
        }
    }

    /// First half. The destination with the item in it, under the same UUID and in the same folder path; `source` is not
    /// changed. Without `keepingHistory` the item's earlier versions and its list of previous passwords stay behind.
    public static func place(_ id: UUID, from source: Vault, into destination: Vault, keepingHistory: Bool, now: Date) throws -> Placed {
        guard source.preserve != nil, destination.preserve != nil else { throw Problem.notADatabase }
        guard !source.isLegacyKDBX3, !destination.isLegacyKDBX3 else {
            throw KDBXError.unsupported("KDBX 3.1 databases are read-only. Create a KDBX 4 copy before moving items.")
        }
        let from = try VaultMerge.settledDocument(of: source)
        let into = try VaultMerge.settledDocument(of: destination)
        if let root = from.rootGroupID(), root == into.rootGroupID() { throw Problem.sameDatabase }
        let stamp = wholeSecond(now)

        let found = locate(id, in: from)
        guard let item = found.live.first else { throw found.trashed.isEmpty ? Problem.notFound : Problem.inRecycleBin }

        // What goes: the item, its earlier versions if chosen, never the group it was in before in the source's tree.
        guard let copy = item.element.copy() else { throw KDBXError.xml("Could not copy an item.") }
        if !keepingHistory {
            for history in direct(copy, "History") { history.detach() }
            for field in direct(copy, "String") where direct(field, "Key").first?.stringValue == PreviousPasswords.key {
                field.detach()
            }
        }
        var previousParents: [XMLTreeElement] = []
        walkElements(copy) { element in
            if element.name == "PreviousParentGroup", element.parent?.name == "Entry" { previousParents.append(element) }
        }
        for element in previousParents { element.detach() }
        guard attachmentsCarry(copy, from: from, into: into) else { throw Problem.attachmentsNotSupported }

        let carrier = KDBXMerger(target: into, source: from)
        let there = locate(id, in: into)
        if let existing = there.live.first {
            // The same item, whatever PasswordPie's own list of previous passwords says: a Move tried again finishes.
            let same = carrier.digest(of: existing.element, pool: carrier.targetPool, kind: .reportable)
                == carrier.digest(of: item.element, pool: carrier.sourcePool, kind: .reportable)
            guard same else { throw Problem.differentVersionThere }
            return Placed(vault: destination, alreadyThere: true)
        }
        guard MovedAway(customData: into.metaCustomData()).isReadable else { throw Problem.unreadableRecordThere }

        guard let arriving = try carrier.cloned(copy) else { throw KDBXError.xml("Could not copy an item.") }
        let sample = into.timeSample
        writeTimes(in: arriving, like: sample)
        setTime("LastModificationTime", of: arriving, to: formatTime(stamp, like: sample))
        setTime("LocationChanged", of: arriving, to: formatTime(stamp, like: sample))

        // A copy in the destination's Recycle Bin: its versions join the arriving item's history, and it goes.
        if !there.trashed.isEmpty {
            var versions = direct(arriving, "History").flatMap { direct($0, "Entry") }
            for old in there.trashed {
                versions.append(contentsOf: direct(old, "History").flatMap { direct($0, "Entry") })
                if let current = old.copy() {
                    for history in direct(current, "History") { history.detach() }
                    versions.append(current)
                }
            }
            var seen = Set<KDBXMerger.VersionKey>()
            var kept: [(key: KDBXMerger.VersionKey, element: XMLTreeElement)] = []
            for version in versions {
                let key = carrier.versionKey(version, pool: carrier.targetPool)
                if seen.insert(key).inserted { kept.append((key, version)) }
            }
            let container = direct(arriving, "History").first ?? {
                let created = XMLTreeElement(name: "History")
                arriving.addChild(created)
                return created
            }()
            for old in direct(container, "Entry") { old.detach() }
            for version in kept.sorted(by: { $0.key < $1.key }) {
                version.element.detach()
                container.addChild(version.element)
            }
            for old in there.trashed { old.detach() }
        }
        if let history = direct(arriving, "History").first { into.trimHistory(history) }

        let group = try into.group(at: item.path, fallbackName: destination.rootName)
        carrier.place(entry: arriving, in: group)
        copyCustomIcons(of: arriving, from: from, into: into)
        forgetDeletion(of: id, in: into)

        // Moved back into a database it was moved out of: an older copy of this file must not mark it away again.
        var moved = MovedAway(customData: into.metaCustomData())
        if moved.isAway(id) {
            moved.set(id, away: false, at: stamp)
            into.setMetaCustomData(moved.text, forKey: MovedAway.customDataKey)
        }
        return Placed(vault: vault(of: into, from: destination), alreadyThere: false)
    }

    /// Second half. The source without the item: deleted for good, not put in the Recycle Bin, listed in the file's
    /// `DeletedObjects` as any KeePass app lists a deletion, and recorded as moved away. Attachment bytes that only the
    /// item named leave the file with it: one copy of a key file, not a second one nothing points at.
    public static func remove(_ id: UUID, from source: Vault, now: Date) throws -> Vault {
        guard source.preserve != nil else { throw Problem.notADatabase }
        guard !source.isLegacyKDBX3 else {
            throw KDBXError.unsupported("KDBX 3.1 databases are read-only. Create a KDBX 4 copy before moving items.")
        }
        let document = try VaultMerge.settledDocument(of: source)
        let stamp = wholeSecond(now)
        let found = locate(id, in: document)
        guard !found.live.isEmpty else { throw found.trashed.isEmpty ? Problem.notFound : Problem.inRecycleBin }
        var moved = MovedAway(customData: document.metaCustomData())
        guard moved.isReadable else { throw Problem.unreadableRecord }

        let named = binaryReferences(in: document)
        for item in found.live { item.element.detach() }
        purgeBinaries(named.subtracting(binaryReferences(in: document)), in: document)
        try listDeletion(of: id, at: stamp, in: document)
        moved.set(id, away: true, at: stamp)
        document.setMetaCustomData(moved.text, forKey: MovedAway.customDataKey)
        return vault(of: document, from: source)
    }

    // MARK: Attachments

    /// Every `Binary` reference of the element, its earlier versions' included.
    private static func references(in element: XMLTreeElement) -> [String] {
        var found: [String] = []
        walkElements(element) { value in
            guard value.name == "Value", value.parent?.name == "Binary", let ref = value.attribute(forName: "Ref")?.stringValue else { return }
            found.append(ref)
        }
        return found
    }

    /// Whether every attachment of `entry` can be carried as a merge carries one. Inline bytes travel inside the element.
    /// A reference must name bytes in the source's inner-header binaries, and neither file may keep KDBX 3
    /// `Meta/Binaries`, which a reference could mean instead.
    private static func attachmentsCarry(_ entry: XMLTreeElement, from source: KDBXPreserve, into destination: KDBXPreserve) -> Bool {
        let refs = references(in: entry)
        guard !refs.isEmpty else { return true }
        if hasMetaBinaries(source) || hasMetaBinaries(destination) { return false }
        let count = source.binaryPayloads.count
        return refs.allSatisfy { Int($0).map { (0..<count).contains($0) } ?? false }
    }

    private static func hasMetaBinaries(_ preserve: KDBXPreserve) -> Bool {
        preserve.document.rootElement().flatMap { direct($0, "Meta").first }.map { !direct($0, "Binaries").isEmpty } ?? false
    }

    /// The indexes of the inner header's binaries that something in the document names: any item, in the Recycle Bin
    /// too, and any earlier version.
    private static func binaryReferences(in preserve: KDBXPreserve) -> Set<Int> {
        guard let root = preserve.document.rootElement() else { return [] }
        let count = preserve.binaryPayloads.count
        return Set(references(in: root).compactMap { Int($0) }.filter { (0..<count).contains($0) })
    }

    /// Takes the binaries at `indexes` out of the inner header and renumbers every reference to the ones after them.
    /// Left alone in a file that also keeps `Meta/Binaries`, where a reference may mean those.
    private static func purgeBinaries(_ indexes: Set<Int>, in preserve: KDBXPreserve) {
        guard !indexes.isEmpty, !hasMetaBinaries(preserve), let root = preserve.document.rootElement() else { return }
        var renumbered: [Int: Int] = [:]
        var pieces: [InnerPiece] = []
        var index = 0
        for piece in preserve.pieces {
            guard case .binary = piece else {
                pieces.append(piece)
                continue
            }
            if !indexes.contains(index) {
                renumbered[index] = renumbered.count
                pieces.append(piece)
            }
            index += 1
        }
        preserve.pieces = pieces
        walkElements(root) { value in
            guard value.name == "Value", value.parent?.name == "Binary", let ref = value.attribute(forName: "Ref"),
                  let old = Int(ref.stringValue ?? ""), let new = renumbered[old], new != old else { return }
            ref.stringValue = String(new)
        }
    }

    // MARK: Finding the item

    private struct Located {
        var element: XMLTreeElement
        /// The names of the groups it is in, below the root group.
        var path: [String]
    }

    /// The item's elements, outside and inside the Recycle Bin, as the model tells them apart: inside a group the
    /// database names its bin, or one called "Recycle Bin".
    private static func locate(_ id: UUID, in preserve: KDBXPreserve) -> (live: [Located], trashed: [XMLTreeElement]) {
        guard let root = preserve.document.rootElement().flatMap({ direct($0, "Root").first }) else { return ([], []) }
        let binID = preserve.recycleBinID()
        var live: [Located] = [], trashed: [XMLTreeElement] = []
        func visit(_ group: XMLTreeElement, path: [String], inBin: Bool, top: Bool) {
            let name = direct(group, "Name").first?.stringValue ?? ""
            let groupID = direct(group, "UUID").first.flatMap { uuidFromBase64($0.stringValue ?? "") }
            let bin = inBin || name.caseInsensitiveCompare("Recycle Bin") == .orderedSame || (binID != nil && groupID == binID)
            let here = top ? path : path + [name]
            for entry in direct(group, "Entry") {
                guard direct(entry, "UUID").first.flatMap({ uuidFromBase64($0.stringValue ?? "") }) == id else { continue }
                if bin { trashed.append(entry) } else { live.append(Located(element: entry, path: here)) }
            }
            for child in direct(group, "Group") { visit(child, path: here, inBin: bin, top: false) }
        }
        for group in direct(root, "Group") { visit(group, path: [], inBin: false, top: true) }
        return (live, trashed)
    }

    // MARK: Writing

    private static func vault(of preserve: KDBXPreserve, from original: Vault) -> Vault {
        var result = preserve.makeVault(kdf: original.kdf)
        result.recovery = original.recovery
        result.recoveryNotice = original.recoveryNotice
        if let baseline = original.fileBaseline { result.noteFileContents(baseline) }
        return result
    }

    /// Whole seconds, which is all a KDBX file holds: the record and the file then say the same time.
    private static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private static let timeNames: Set<String> = ["CreationTime", "LastModificationTime", "LastAccessTime", "ExpiryTime", "LocationChanged"]

    /// The item's times, and its earlier versions', as the destination writes times: a KDBX 3 file reads ISO 8601 only.
    private static func writeTimes(in entry: XMLTreeElement, like sample: String?) {
        let iso = sample.map { $0.contains("-") || $0.contains(":") } ?? false
        walkElements(entry) { element in
            guard element.name == "Times" else { return }
            for time in element.children ?? [] {
                guard let time = time as? XMLTreeElement, timeNames.contains(time.name ?? ""), let text = time.stringValue else { continue }
                let isISO = text.contains("-") || text.contains(":")
                guard isISO != iso, let date = parseTime(text) else { continue }
                time.stringValue = formatTime(date, like: sample)
            }
        }
    }

    private static func setTime(_ name: String, of entry: XMLTreeElement, to text: String) {
        let times = direct(entry, "Times").first ?? {
            let created = XMLTreeElement(name: "Times")
            let index = (entry.children ?? []).firstIndex { ($0 as? XMLTreeElement)?.name == "String" } ?? entry.childCount
            entry.insertChild(created, at: index)
            return created
        }()
        if let node = direct(times, name).first {
            node.stringValue = text
        } else {
            let node = XMLTreeElement(name: name)
            node.stringValue = text
            times.addChild(node)
        }
    }

    /// The custom icons the item and its versions name that the destination lacks, from the source's.
    private static func copyCustomIcons(of entry: XMLTreeElement, from source: KDBXPreserve, into destination: KDBXPreserve) {
        var named = Set<UUID>()
        walkElements(entry) { element in
            guard element.name == "CustomIconUUID", let id = uuidFromBase64(element.stringValue ?? "") else { return }
            named.insert(id)
        }
        guard !named.isEmpty, let file = destination.document.rootElement() else { return }
        func icons(_ preserve: KDBXPreserve) -> [XMLTreeElement] {
            preserve.document.rootElement().flatMap { direct($0, "Meta").first }.flatMap { direct($0, "CustomIcons").first }
                .map { direct($0, "Icon") } ?? []
        }
        let have = Set(icons(destination).compactMap { direct($0, "UUID").first.flatMap { uuidFromBase64($0.stringValue ?? "") } })
        let wanted = icons(source).filter { icon in
            guard let id = direct(icon, "UUID").first.flatMap({ uuidFromBase64($0.stringValue ?? "") }) else { return false }
            return named.contains(id) && !have.contains(id)
        }
        guard !wanted.isEmpty else { return }
        let meta = direct(file, "Meta").first ?? {
            let created = XMLTreeElement(name: "Meta")
            file.insertChild(created, at: 0)
            return created
        }()
        let container = direct(meta, "CustomIcons").first ?? {
            let created = XMLTreeElement(name: "CustomIcons")
            meta.addChild(created)
            return created
        }()
        for icon in wanted {
            if let copy = icon.copy() { container.addChild(copy) }
        }
    }

    /// The destination listed the item as deleted once. It is here again, later than that: as a merge would, the
    /// deletion is forgotten.
    private static func forgetDeletion(of id: UUID, in preserve: KDBXPreserve) {
        guard let root = preserve.document.rootElement().flatMap({ direct($0, "Root").first }) else { return }
        for object in direct(root, "DeletedObjects").flatMap({ direct($0, "DeletedObject") })
        where direct(object, "UUID").first.flatMap({ uuidFromBase64($0.stringValue ?? "") }) == id {
            object.detach()
        }
    }

    /// `<DeletedObject><UUID>…</UUID><DeletionTime>…</DeletionTime></DeletedObject>`, the time as the file writes times.
    private static func listDeletion(of id: UUID, at stamp: Date, in preserve: KDBXPreserve) throws {
        guard let root = preserve.document.rootElement().flatMap({ direct($0, "Root").first }) else {
            throw KDBXError.xml("The database XML has no root.")
        }
        let time = formatTime(stamp, like: preserve.timeSample)
        let container = direct(root, "DeletedObjects").first ?? {
            let created = XMLTreeElement(name: "DeletedObjects")
            // After the groups, where KeePass apps write it.
            let children = root.children ?? []
            let index = (children.lastIndex { ($0 as? XMLTreeElement)?.name == "Group" }).map { $0 + 1 } ?? children.count
            root.insertChild(created, at: index)
            return created
        }()
        if let listed = direct(container, "DeletedObject").first(where: {
            direct($0, "UUID").first.flatMap { uuidFromBase64($0.stringValue ?? "") } == id
        }) {
            let node = direct(listed, "DeletionTime").first ?? {
                let created = XMLTreeElement(name: "DeletionTime")
                listed.addChild(created)
                return created
            }()
            node.stringValue = time
            return
        }
        let object = XMLTreeElement(name: "DeletedObject")
        let uuid = XMLTreeElement(name: "UUID")
        uuid.stringValue = base64UUID(id)
        let deletion = XMLTreeElement(name: "DeletionTime")
        deletion.stringValue = time
        object.addChild(uuid)
        object.addChild(deletion)
        container.addChild(object)
    }
}
