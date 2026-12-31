import Foundation

/// One inner-header field kept across a save, in its original order.
/// Stream id, stream key, and the end marker are not included: a save writes a fresh id and key.
enum InnerPiece: Equatable, Sendable {
    /// KDBX 4 binary. `flags` is the leading byte (KeePassXC writes `0x01`); `data` is the raw file bytes.
    case binary(flags: UInt8, data: Data)
    case other(type: UInt8, payload: Data)
}

struct HeaderField: Equatable, Sendable {
    var type: UInt8
    var payload: Data
}

/// Plaintext KeePass XML plus the header and binary pool needed to write the same file back.
/// Protected values stay decrypted here. A save encrypts a copy so the next edit cannot encrypt twice.
final class KDBXPreserve: @unchecked Sendable {
    let document: XMLTreeDocument
    var pieces: [InnerPiece]
    var version: UInt32
    var headerFields: [HeaderField]
    var compressed: Bool
    /// Byte range of the KDF salt inside the type-11 header payload. The salt is replaced in place.
    var kdfSaltRange: Range<Int>

    init(
        document: XMLTreeDocument,
        pieces: [InnerPiece],
        version: UInt32,
        headerFields: [HeaderField],
        compressed: Bool,
        kdfSaltRange: Range<Int>
    ) {
        self.document = document
        self.pieces = pieces
        self.version = version
        self.headerFields = headerFields
        self.compressed = compressed
        self.kdfSaltRange = kdfSaltRange
    }

    var binaryPayloads: [Data] {
        pieces.compactMap { piece in
            if case .binary(_, let data) = piece { return data }
            return nil
        }
    }

    var isLegacyKDBX3: Bool {
        (version & 0xFFFF0000) == 0x00030000
    }

    var outerCipher: KDBXOuterCipher? {
        guard let uuid = headerFields.last(where: { $0.type == 2 })?.payload else { return nil }
        return KDBXOuterCipher(uuid: uuid)
    }

    /// A document the caller can edit without changing this one. Header bytes are values, so they are copied too.
    func isolatedCopy() throws -> KDBXPreserve {
        let copied: XMLTreeDocument
        do {
            copied = try document.copyDocument()
        } catch {
            throw KDBXError.xml("Could not copy the database XML.")
        }
        return KDBXPreserve(
            document: copied,
            pieces: pieces,
            version: version,
            headerFields: headerFields,
            compressed: compressed,
            kdfSaltRange: kdfSaltRange
        )
    }

    func makeVault(kdf: KDFParameters) -> Vault {
        let walked = walkDatabase()
        var vault = Vault(name: walked.databaseName, rootName: walked.rootName, entries: walked.entries.map(\.model), kdf: kdf)
        vault.customData = metaCustomData()
        vault.preserve = self
        return vault
    }

    /// Updates only entries the model changed. Every other element is left alone.
    func applyEdits(_ vault: Vault) throws {
        let walked = walkDatabase()
        let fallbackTime = firstTimeText(named: "LastModificationTime")
        var consumed = Set<ObjectIdentifier>()
        for model in vault.entries {
            if let live = walked.entries.first(where: { $0.id == model.id && !consumed.contains(ObjectIdentifier($0.element)) }) {
                consumed.insert(ObjectIdentifier(live.element))
                try update(live, to: model, timeSample: fallbackTime, rootName: walked.rootName)
            } else {
                let created = newEntry(model, timeSample: fallbackTime)
                writeAttachments(pendingAttachments(model.attachments, in: created), to: created)
                let parent = try targetGroup(for: model, fallbackName: walked.rootName)
                parent.addChild(created)
            }
        }
        for live in walked.entries where !consumed.contains(ObjectIdentifier(live.element)) {
            // Already in the recycle bin: leaving it out of the model is not a permanent delete.
            if live.location.trashed { continue }
            try rememberPreviousVersion(of: live.element)
            setTime(named: "LastModificationTime", in: live.element, sample: fallbackTime)
            setTime(named: "LocationChanged", in: live.element, sample: fallbackTime)
            let bin = try ensureRecycleBin(fallbackName: walked.rootName)
            move(live.element, to: bin)
        }
        if vault.customData != metaCustomData() {
            applyMetaCustomData(vault.customData)
        }
    }

    // MARK: Database custom data

    /// `Meta/CustomData`: the database's own key-value settings, which KeePass apps keep and pass on. PasswordPie keeps
    /// what agents may ask for there (docs/AGENTS.md, "Sharing"), so it moves with the file and is under the master key.
    func metaCustomData() -> [String: String] {
        guard let file = document.rootElement(), let meta = direct(file, "Meta").first,
              let custom = direct(meta, "CustomData").first else { return [:] }
        var values: [String: String] = [:]
        for item in direct(custom, "Item") {
            guard let key = direct(item, "Key").first?.stringValue else { continue }
            values[key] = direct(item, "Value").first?.stringValue ?? ""
        }
        return values
    }

    /// Sets one key of `Meta/CustomData`, or removes it when `value` is nil. Every other item is left as it is.
    func setMetaCustomData(_ value: String?, forKey key: String) {
        guard let file = document.rootElement() else { return }
        let existing = direct(file, "Meta").first.flatMap { direct($0, "CustomData").first }
        let item = existing.flatMap { custom in direct(custom, "Item").first { direct($0, "Key").first?.stringValue == key } }
        guard let value else {
            item?.detach()
            return
        }
        if let item {
            let node = direct(item, "Value").first ?? {
                let created = leaf("Value", "")
                item.addChild(created)
                return created
            }()
            if node.stringValue != value { node.stringValue = value }
            return
        }
        let meta = direct(file, "Meta").first ?? {
            let created = XMLTreeElement(name: "Meta")
            file.insertChild(created, at: 0)
            return created
        }()
        let custom = existing ?? {
            let created = XMLTreeElement(name: "CustomData")
            meta.addChild(created)
            return created
        }()
        let created = XMLTreeElement(name: "Item")
        created.addChild(leaf("Key", key))
        created.addChild(leaf("Value", value))
        custom.addChild(created)
    }

    /// Makes `Meta/CustomData` hold exactly `values`. Items keep their place; new ones go last.
    private func applyMetaCustomData(_ values: [String: String]) {
        guard let file = document.rootElement() else { return }
        let meta = direct(file, "Meta").first ?? {
            let created = XMLTreeElement(name: "Meta")
            file.insertChild(created, at: 0)
            return created
        }()
        let custom = direct(meta, "CustomData").first ?? {
            let created = XMLTreeElement(name: "CustomData")
            meta.addChild(created)
            return created
        }()
        var remaining = values
        for item in direct(custom, "Item") {
            let key = direct(item, "Key").first?.stringValue ?? ""
            if let value = remaining.removeValue(forKey: key) {
                let valueNode = direct(item, "Value").first ?? {
                    let created = leaf("Value", "")
                    item.addChild(created)
                    return created
                }()
                if valueNode.stringValue != value { valueNode.stringValue = value }
            } else {
                custom.removeChild(at: item.index)
            }
        }
        for key in remaining.keys.sorted() {
            let item = XMLTreeElement(name: "Item")
            item.addChild(leaf("Key", key))
            item.addChild(leaf("Value", remaining[key] ?? ""))
            custom.addChild(item)
        }
    }

    // MARK: Attachments

    /// The attachments' names of the live entries in `ids` (all when nil), in one walk, without decoding any. Only
    /// attachments that point at bytes the file holds.
    func attachmentNames(of ids: Set<UUID>?) -> [UUID: [String]] {
        let count = binaryPayloads.count
        let inlineMetaIDs = metaBinaryIDs()
        var names: [UUID: [String]] = [:]
        for live in walkDatabase().entries where !live.location.trashed && ids?.contains(live.id) != false {
            let keys = direct(live.element, "Binary").compactMap { binary -> String? in
                guard let key = direct(binary, "Key").first?.stringValue, !key.isEmpty,
                      let value = direct(binary, "Value").first else { return nil }
                if let ref = value.attribute(forName: "Ref")?.stringValue {
                    if Int(ref).map({ (0..<count).contains($0) }) == true { return key }
                    return inlineMetaIDs.contains(ref) ? key : nil
                }
                let text = (value.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty || isInnerProtected(value) ? nil : key
            }
            if !keys.isEmpty { names[live.id] = keys }
        }
        return names
    }

    /// The attachments of the live entry `id`, by name, read from the file on demand: the model does not hold them.
    func attachments(of id: UUID) -> [(name: String, data: Data)] {
        guard let live = walkDatabase().entries.first(where: { $0.id == id && !$0.location.trashed }) else { return [] }
        let payloads = binaryPayloads
        let needed = referencedMetaBinaryIDs(in: direct(live.element, "Binary"), innerBinaryCount: payloads.count)
        return readAttachments(live.element, payloads: payloads, metaBinaries: metaBinaries(onlyIDs: needed))
    }

    /// One attachment's bytes for live entry `id`, decoding only the referenced legacy `<Meta><Binaries>` entry.
    func attachment(named name: String, of id: UUID) -> Data? {
        guard let live = walkDatabase().entries.first(where: { $0.id == id && !$0.location.trashed }) else { return nil }
        let matching = direct(live.element, "Binary").filter {
            direct($0, "Key").first?.stringValue == name
        }
        guard !matching.isEmpty else { return nil }
        let payloads = binaryPayloads
        let needed = referencedMetaBinaryIDs(in: matching, innerBinaryCount: payloads.count)
        let resolved = metaBinaries(onlyIDs: needed)
        for binary in matching {
            guard let value = direct(binary, "Value").first else { continue }
            if let ref = value.attribute(forName: "Ref")?.stringValue {
                if let index = Int(ref), payloads.indices.contains(index) {
                    return payloads[index]
                } else if let data = resolved[ref] {
                    return data
                }
            } else if !isInnerProtected(value) {
                let text = (value.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { continue }
                let compressed = value.attribute(forName: "Compressed")?.stringValue?.lowercased() == "true"
                if let bytes = compressed ? try? gzipDecompress(data) : data {
                    return bytes
                }
            }
        }
        return nil
    }

    /// The attachments of the live entries in `ids`, by entry, in one walk.
    func attachments(of ids: Set<UUID>) -> [UUID: [(name: String, data: Data)]] {
        let payloads = binaryPayloads
        let matches = walkDatabase().entries.filter { !$0.location.trashed && ids.contains($0.id) }
        var needed = Set<String>()
        for live in matches {
            needed.formUnion(referencedMetaBinaryIDs(in: direct(live.element, "Binary"), innerBinaryCount: payloads.count))
        }
        let inlineMeta = metaBinaries(onlyIDs: needed)
        var found: [UUID: [(name: String, data: Data)]] = [:]
        for live in matches {
            found[live.id] = readAttachments(live.element, payloads: payloads, metaBinaries: inlineMeta)
        }
        return found
    }

    private func referencedMetaBinaryIDs(in binaries: [XMLTreeElement], innerBinaryCount: Int) -> Set<String> {
        var needed = Set<String>()
        for binary in binaries {
            guard let value = direct(binary, "Value").first,
                  let ref = value.attribute(forName: "Ref")?.stringValue,
                  !ref.isEmpty else { continue }
            if let index = Int(ref), (0..<innerBinaryCount).contains(index) {
                continue
            }
            needed.insert(ref)
        }
        return needed
    }

    /// IDs declared in KDBX 3.1 `<Meta><Binaries><Binary ID="...">`, without decoding attachment bytes.
    private func metaBinaryIDs() -> Set<String> {
        guard let file = document.rootElement(), let meta = direct(file, "Meta").first else { return [] }
        var ids = Set<String>()
        for binaries in direct(meta, "Binaries") {
            for binary in direct(binaries, "Binary") {
                if let id = binary.attribute(forName: "ID")?.stringValue, !id.isEmpty {
                    ids.insert(id)
                }
            }
        }
        return ids
    }

    /// Decoded payloads of KDBX 3.1 `<Meta><Binaries><Binary ID="..." Compressed="...">` entries.
    func metaBinaries(onlyIDs: Set<String>? = nil) -> [String: Data] {
        if onlyIDs?.isEmpty == true { return [:] }
        guard let file = document.rootElement(), let meta = direct(file, "Meta").first else { return [:] }
        var found: [String: Data] = [:]
        var remaining = kdbxMaxInnerPayloadSize
        for binaries in direct(meta, "Binaries") {
            for binary in direct(binaries, "Binary") {
                guard let id = binary.attribute(forName: "ID")?.stringValue, !id.isEmpty else { continue }
                if let onlyIDs, !onlyIDs.contains(id) { continue }
                let text = (binary.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let raw: Data
                if text.isEmpty {
                    raw = Data()
                } else {
                    guard let decoded = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { continue }
                    raw = decoded
                }
                let compressed = binary.attribute(forName: "Compressed")?.stringValue?.lowercased() == "true"
                guard let bytes = compressed ? try? gzipDecompress(raw, limit: remaining) : raw,
                      bytes.count <= remaining else { continue }
                remaining -= bytes.count
                found[id] = bytes
            }
        }
        return found
    }

    /// An entry's `Binary` elements that resolve to bytes: a KDBX 4 reference into the inner header's binaries (stored
    /// as they are; their flag only asks to protect them in memory), a KDBX 3.1 reference into `<Meta><Binaries>`,
    /// or an inline `<Entry><Binary><Value>`.
    private func readAttachments(_ entry: XMLTreeElement, payloads: [Data], metaBinaries: [String: Data] = [:]) -> [(name: String, data: Data)] {
        var found: [(name: String, data: Data)] = []
        for binary in direct(entry, "Binary") {
            let key = direct(binary, "Key").first?.stringValue ?? ""
            guard !key.isEmpty, let value = direct(binary, "Value").first else { continue }
            if let ref = value.attribute(forName: "Ref")?.stringValue {
                // A reference to a binary the file does not have is no attachment, not an empty one.
                if let index = Int(ref), payloads.indices.contains(index) {
                    found.append((key, payloads[index]))
                } else if let data = metaBinaries[ref] {
                    found.append((key, data))
                }
            } else if !isInnerProtected(value) {
                let text = (value.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { continue }
                let compressed = value.attribute(forName: "Compressed")?.stringValue?.lowercased() == "true"
                // Compressed bytes that do not decompress are no attachment: never the encoded bytes in its place.
                guard let bytes = compressed ? try? gzipDecompress(data) : data else { continue }
                found.append((key, bytes))
            }
        }
        return found
    }

    /// Migrates a KDBX 3.1 document in place (on an isolated copy) to KDBX 4 XML/inner-header semantics:
    /// moves `<Meta><Binaries>` into `pieces` (`InnerPiece.binary`), remaps every `<Binary><Value Ref="...">`
    /// across live entries and history, removes `<Meta><Binaries>` and `<Meta><HeaderHash>`, and converts ISO 8601
    /// KeePass timestamps into KDBX 4 base64 binary timestamps while preserving all unknown XML, history, and custom data.
    func prepareForKDBX4Upgrade() throws {
        guard let root = document.rootElement() else {
            throw KDBXError.xml("The database XML has no root.")
        }
        var sawMetaBinaries = false
        var idMap: [String: Int] = [:]
        if let meta = direct(root, "Meta").first {
            var remaining = kdbxMaxInnerPayloadSize
            var nextIndex = binaryPayloads.count
            for binaries in direct(meta, "Binaries") {
                sawMetaBinaries = true
                guard binaryPayloads.isEmpty else {
                    throw KDBXError.unsupported("Cannot upgrade a database that mixes KDBX 3.1 Meta/Binaries with KDBX 4 inner binaries.")
                }
                for binary in direct(binaries, "Binary") {
                    let id = binary.attribute(forName: "ID")?.stringValue ?? ""
                    if !id.isEmpty, idMap[id] != nil {
                        throw KDBXError.crypto("Duplicate binary ID '\(id)' in Meta/Binaries.")
                    }
                    let text = (binary.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let raw: Data
                    if text.isEmpty {
                        raw = Data()
                    } else {
                        guard let decoded = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else {
                            throw KDBXError.crypto("An attachment in Meta/Binaries is not valid base64.")
                        }
                        raw = decoded
                    }
                    let isCompressed = binary.attribute(forName: "Compressed")?.stringValue?.lowercased() == "true"
                    let payload = isCompressed ? try gzipDecompress(raw, limit: remaining) : raw
                    guard payload.count <= remaining else {
                        throw VaultOpenError.unsupported("This file is too large to read.")
                    }
                    remaining -= payload.count
                    pieces.append(.binary(flags: 0x01, data: payload))
                    if !id.isEmpty {
                        idMap[id] = nextIndex
                    }
                    nextIndex += 1
                }
                binaries.detach()
            }
            for headerHash in direct(meta, "HeaderHash") {
                headerHash.detach()
            }
        }
        if sawMetaBinaries || isLegacyKDBX3 {
            var missingRef: String?
            walkElements(root) { element in
                guard missingRef == nil,
                      element.name == "Value",
                      let binary = element.parent, binary.name == "Binary",
                      let entry = binary.parent, isKeePassEntry(entry, in: root),
                      let refAttr = element.attribute(forName: "Ref"),
                      let oldRef = refAttr.stringValue else { return }
                guard let newIndex = idMap[oldRef] else {
                    missingRef = oldRef
                    return
                }
                refAttr.stringValue = String(newIndex)
            }
            if let missingRef {
                throw KDBXError.crypto("An entry references missing binary ID '\(missingRef)'.")
            }
        }
        convertISO8601TimestampsToBinary(in: root)
    }

    private func isKeePassGroup(_ node: XMLTreeNode, in root: XMLTreeElement) -> Bool {
        var cursor: XMLTreeNode? = node
        while let current = cursor {
            guard let name = current.name else { return false }
            if name == "Root" {
                return current.parent === root
            }
            guard name == "Group" else { return false }
            cursor = current.parent
        }
        return false
    }

    private func isKeePassEntry(_ node: XMLTreeNode, in root: XMLTreeElement) -> Bool {
        guard node.name == "Entry", var parent = node.parent else { return false }
        if parent.name == "History" {
            guard let owner = parent.parent, owner.name == "Entry", let ownerParent = owner.parent else { return false }
            parent = ownerParent
        }
        return parent.name == "Group" && isKeePassGroup(parent, in: root)
    }

    private func convertISO8601TimestampsToBinary(in root: XMLTreeElement) {
        let timesChildren: Set<String> = [
            "CreationTime", "LastModificationTime", "LastAccessTime", "ExpiryTime", "LocationChanged"
        ]
        let metaTimeChildren: Set<String> = [
            "DatabaseNameChanged", "DatabaseDescriptionChanged", "DefaultUserNameChanged",
            "EntryTemplatesGroupChanged", "MasterKeyChanged", "RecycleBinChanged", "SettingsChanged"
        ]
        func isKeePassTimestamp(_ element: XMLTreeElement) -> Bool {
            guard let name = element.name, let parent = element.parent, let parentName = parent.name else { return false }
            let grand = parent.parent
            let grandName = grand?.name
            let greatGrand = grand?.parent
            if parentName == "Meta", grand === root, metaTimeChildren.contains(name) {
                return true
            }
            if name == "LastModificationTime", parentName == "Icon", grandName == "CustomIcons",
               greatGrand?.name == "Meta", greatGrand?.parent === root {
                return true
            }
            if name == "DeletionTime", parentName == "DeletedObject", grandName == "DeletedObjects",
               greatGrand?.name == "Root", greatGrand?.parent === root {
                return true
            }
            if parentName == "Times", timesChildren.contains(name),
               let owner = grand, isKeePassEntry(owner, in: root) || (owner.name == "Group" && isKeePassGroup(owner, in: root)) {
                return true
            }
            if name == "LastModificationTime", parentName == "Item", grandName == "CustomData",
               let owner = greatGrand {
                if owner.name == "Meta", owner.parent === root {
                    return true
                }
                if isKeePassEntry(owner, in: root) || (owner.name == "Group" && isKeePassGroup(owner, in: root)) {
                    return true
                }
            }
            return false
        }
        walkElements(root) { element in
            guard isKeePassTimestamp(element) else { return }
            let text = (element.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.contains("-") || text.contains(":"), let date = parseTime(text) else { return }
            element.stringValue = formatTime(date, like: nil)
        }
    }

    // MARK: Writing attachments

    /// The attachments of a new database's entries, which the generated XML does not carry. No version is kept: the
    /// entries are new.
    func addAttachments(of entries: [VaultEntry]) {
        let walked = walkDatabase()
        var consumed = Set<ObjectIdentifier>()
        for model in entries {
            guard let live = walked.entries.first(where: { $0.id == model.id && !consumed.contains(ObjectIdentifier($0.element)) }) else { continue }
            consumed.insert(ObjectIdentifier(live.element))
            writeAttachments(pendingAttachments(model.attachments, in: live.element), to: live.element)
        }
    }

    /// What the model hands over that `entry` does not hold yet under that name: an attachment that is new, or whose
    /// bytes changed. The model carries attachments only on their way in (an import); what the file holds is read from
    /// the file, so an entry with none in the model keeps all of its own.
    private func pendingAttachments(_ attachments: [VaultAttachment], in entry: XMLTreeElement) -> [VaultAttachment] {
        guard !attachments.isEmpty else { return [] }
        let held = Dictionary(readAttachments(entry, payloads: binaryPayloads).map { ($0.name, $0.data) }, uniquingKeysWith: { first, _ in first })
        return Self.uniquelyNamed(attachments, held: held).filter { held[$0.name] != $0.data }
    }

    /// Adds each attachment to the entry, or points the one of that name at the new bytes. Bytes the file already holds
    /// are stored once; new ones go after every binary there is, so no reference that exists changes its meaning.
    private func writeAttachments(_ attachments: [VaultAttachment], to entry: XMLTreeElement) {
        for attachment in attachments {
            let index = binaryIndex(holding: attachment.data)
            let existing = direct(entry, "Binary").first { direct($0, "Key").first?.stringValue == attachment.name }
            let binary = existing ?? {
                let created = XMLTreeElement(name: "Binary")
                created.addChild(leaf("Key", attachment.name))
                insert(created, into: entry, before: ["AutoType", "CustomData", "History"])
                return created
            }()
            for value in direct(binary, "Value") { value.detach() }
            let value = XMLTreeElement(name: "Value")
            let ref = XMLTreeNode.attribute(withName: "Ref", stringValue: String(index))
            value.addAttribute(ref)
            binary.addChild(value)
        }
    }

    private func binaryIndex(holding data: Data) -> Int {
        let payloads = binaryPayloads
        if let index = payloads.firstIndex(of: data) { return index }
        // KeePassXC writes 0x01 on every binary: "protect in memory". The bytes are stored as they are.
        pieces.append(.binary(flags: 0x01, data: data))
        return payloads.count
    }

    /// Names as the file can hold them, each once per entry: KeePass apps keep one attachment per name and let a
    /// second one replace the first without a word. A repeated name gets "name (2).ext", one the entry does not already
    /// hold with other bytes; an empty one is "attachment".
    static func uniquelyNamed(_ attachments: [VaultAttachment], held: [String: Data] = [:]) -> [VaultAttachment] {
        // A name that was asked for keeps it: only a repeat moves to a free one.
        var taken = Set<String>()
        var result: [VaultAttachment] = []
        let cleaned = attachments.map { attachment -> VaultAttachment in
            let name = storedXMLText(attachment.name).trimmingCharacters(in: .whitespacesAndNewlines)
            return VaultAttachment(name: name.isEmpty ? "attachment" : name, data: attachment.data, keepsHeld: attachment.keepsHeld)
        }
        let asked = Set(cleaned.map(\.name))
        for attachment in cleaned {
            var name = attachment.name
            // A file that came with a folded-in account never takes the place of the entry's own file of that name.
            let besideHeld = attachment.keepsHeld && held[name] != nil && held[name] != attachment.data
            if taken.contains(name) || besideHeld {
                let file = name as NSString
                let ext = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
                let stem = ext.isEmpty ? name : file.deletingPathExtension
                var number = 2
                repeat {
                    name = "\(stem) (\(number))\(ext)"
                    number += 1
                } while taken.contains(name) || asked.contains(name) || (held[name] != nil && held[name] != attachment.data)
            }
            taken.insert(name)
            result.append(VaultAttachment(name: name, data: attachment.data))
        }
        return result
    }

    func encryptedXML(streamKey: Data, algorithm: KDBXInnerStreamAlgorithm = .chacha20) throws -> Data {
        let copy: XMLTreeDocument
        do {
            copy = try document.copyDocument()
        } catch {
            throw KDBXError.xml("Could not copy the database XML.")
        }
        try cryptProtectedValues(in: copy, streamKey: streamKey, algorithm: algorithm, encrypting: true)
        return escapingCarriageReturns(try copy.xmlDataChecked())
    }

    // MARK: Recovery report

    /// Finds the fields a repair changed and any that still look wrong, including history. Holds no values.
    func locateRecovery(changedTexts: Set<String>, uncertainTexts: Set<String>, into recovery: inout KDBXRecovery) {
        guard let root = document.rootElement() else { return }
        var located = Set<String>()
        var found = recovery
        func visitEntry(_ entry: XMLTreeElement, inHistory: Bool) {
            let strings = direct(entry, "String")
            let titleValue = strings.first { direct($0, "Key").first?.stringValue == "Title" }.flatMap { direct($0, "Value").first }
            let title = isInnerProtected(titleValue) ? "(protected title)" : titleValue?.stringValue ?? ""
            for string in strings {
                guard let value = direct(string, "Value").first else { continue }
                let text = value.stringValue ?? ""
                let location = KDBXRecovery.Location(
                    entryTitle: title,
                    fieldKey: direct(string, "Key").first?.stringValue ?? "",
                    inHistory: inHistory
                )
                if isInnerProtected(value) {
                    if text.unicodeScalars.contains("\u{FFFD}") {
                        found.unreadableProtectedFields.append(location)
                    }
                } else if uncertainTexts.contains(text) {
                    found.uncertainFields.append(location)
                    located.insert(text)
                } else if changedTexts.contains(text) {
                    found.repairedFields.append(location)
                    located.insert(text)
                } else if text.range(of: "&(#[0-9]+|#x[0-9a-fA-F]+|amp|lt|gt|quot|apos);", options: .regularExpression) != nil {
                    found.suspectFields.append(location)
                }
            }
            for history in direct(entry, "History") {
                for old in direct(history, "Entry") {
                    visitEntry(old, inHistory: true)
                }
            }
        }
        walkElements(root) { element in
            guard element.name == "Group" else { return }
            for entry in direct(element, "Entry") {
                visitEntry(entry, inHistory: false)
            }
        }
        found.otherRepairedTexts = changedTexts.subtracting(located).count
        recovery = found
    }

    // MARK: Walking

    private struct LiveEntry {
        var element: XMLTreeElement
        var id: UUID
        var location: EntryLocation
        var fields: [VaultField]
        var tags: String

        var model: VaultEntry {
            VaultEntry(id: id, groupPath: location.groupPath, trashed: location.trashed, tags: tags, fields: fields)
        }
    }

    private struct EntryLocation: Equatable {
        var groupPath: [String]
        var trashed: Bool
    }

    private struct GroupFrame {
        var name: String
        var trashed: Bool
    }

    private struct Walk {
        var databaseName: String
        var rootName: String
        var entries: [LiveEntry]
    }

    private func walkDatabase() -> Walk {
        guard let file = document.rootElement() else {
            return Walk(databaseName: "PasswordPie", rootName: "PasswordPie", entries: [])
        }
        var databaseName = "PasswordPie"
        if let meta = direct(file, "Meta").first, let name = direct(meta, "DatabaseName").first {
            databaseName = storedXMLText(name.stringValue ?? "")
        }
        let recycleID = recycleBinID()
        var rootName = "PasswordPie"
        var seenRootName = false
        var entries: [LiveEntry] = []
        guard let root = direct(file, "Root").first else {
            return Walk(databaseName: databaseName, rootName: rootName, entries: [])
        }
        // Document order. rootName is the first group Name, including an empty one, and is known
        // before that group's entries are recorded.
        func visit(_ group: XMLTreeElement, ancestors: [GroupFrame]) {
            let nameNode = direct(group, "Name").first
            let name = storedXMLText(nameNode?.stringValue ?? "")
            if !seenRootName, nameNode != nil {
                rootName = name
                seenRootName = true
            }
            let uuid = direct(group, "UUID").first.flatMap { uuidFromBase64($0.stringValue ?? "") }
            var trashed = ancestors.last?.trashed ?? false
            if name.caseInsensitiveCompare("Recycle Bin") == .orderedSame || (uuid != nil && uuid == recycleID) {
                trashed = true
            }
            let frames = ancestors + [GroupFrame(name: name, trashed: trashed)]
            for child in group.children ?? [] {
                guard let element = child as? XMLTreeElement else { continue }
                if element.name == "Group" {
                    visit(element, ancestors: frames)
                } else if element.name == "Entry" {
                    entries.append(readEntry(element, frames: frames, rootName: rootName))
                }
            }
        }
        for group in direct(root, "Group") {
            visit(group, ancestors: [])
        }
        return Walk(databaseName: databaseName, rootName: rootName, entries: entries)
    }

    private func readEntry(_ element: XMLTreeElement, frames: [GroupFrame], rootName: String) -> LiveEntry {
        let id: UUID
        if let existing = direct(element, "UUID").first, let parsed = uuidFromBase64(existing.stringValue ?? "") {
            id = parsed
        } else {
            id = UUID()
            let node = direct(element, "UUID").first ?? {
                let created = leaf("UUID", "")
                element.insertChild(created, at: 0)
                return created
            }()
            node.stringValue = base64UUID(id)
        }
        let tags = storedXMLText(direct(element, "Tags").first?.stringValue ?? "")
        return LiveEntry(
            element: element,
            id: id,
            location: location(of: frames, rootName: rootName),
            fields: fields(of: element),
            tags: tags
        )
    }

    func fields(of element: XMLTreeElement) -> [VaultField] {
        direct(element, "String").map { stringElement in
            let key = storedXMLText(direct(stringElement, "Key").first?.stringValue ?? "")
            let valueElement = direct(stringElement, "Value").first
            let protected = isInnerProtected(valueElement)
            let rawValue = valueElement?.stringValue ?? ""
            return VaultField(
                key: key,
                value: protected ? rawValue : storedXMLText(rawValue),
                protected: protected
            )
        }
    }

    // MARK: Earlier versions

    /// The versions the file keeps in the history of the entry `id`, oldest first. An edit puts the version before it
    /// here, and so does a merge with the version that did not become current (`KDBXMerge.swift`).
    func versions(of id: UUID) -> [VaultEntryVersion] {
        guard let live = walkDatabase().entries.first(where: { $0.id == id }) else { return [] }
        return direct(live.element, "History").flatMap { direct($0, "Entry") }.enumerated().map { index, version in
            VaultEntryVersion(
                id: index,
                modified: modificationTime(of: version),
                fields: fields(of: version),
                tags: storedXMLText(direct(version, "Tags").first?.stringValue ?? "")
            )
        }
    }

    func rootGroupID() -> UUID? {
        document.rootElement().flatMap { direct($0, "Root").first }.flatMap { direct($0, "Group").first }
            .flatMap { direct($0, "UUID").first }.flatMap { uuidFromBase64($0.stringValue ?? "") }
    }

    /// When the current version of the entry `id` was last changed.
    func modified(_ id: UUID) -> Date? {
        walkDatabase().entries.first { $0.id == id }.flatMap { modificationTime(of: $0.element) }
    }

    /// Same path rules as the previous reader: drop the database root and any "Recycle Bin" segment.
    private func location(of frames: [GroupFrame], rootName: String) -> EntryLocation {
        let trashed = frames.last?.trashed ?? false
        if frames.count <= 1 {
            return EntryLocation(groupPath: [], trashed: trashed)
        }
        var path = frames.map(\.name).filter { !$0.isEmpty && $0.caseInsensitiveCompare("Recycle Bin") != .orderedSame }
        if path.first == rootName {
            path.removeFirst()
        }
        return EntryLocation(groupPath: path, trashed: trashed)
    }

    // MARK: Entry edits

    private func update(_ live: LiveEntry, to model: VaultEntry, timeSample: String?, rootName: String) throws {
        let fieldsDiffer = live.fields != model.fields
        let tagsDiffer = live.tags != model.tags
        let moved = moved(live.location, toward: model)
        // Only what the entry does not hold yet: handing over an attachment it already has is no edit.
        let attachments = pendingAttachments(model.attachments, in: live.element)
        guard fieldsDiffer || tagsDiffer || moved || !attachments.isEmpty else { return }
        // Bookkeeping about older passwords is not an edit of the account: no new version, and its dates stay.
        if fieldsDiffer, !tagsDiffer, !moved, attachments.isEmpty, onlyPreviousPasswordsDiffer(live.fields, model.fields) {
            try applyFields(model.fields, to: live.element)
            return
        }
        try rememberPreviousVersion(of: live.element)
        if fieldsDiffer {
            try applyFields(model.fields, to: live.element)
        }
        writeAttachments(attachments, to: live.element)
        if tagsDiffer {
            applyTags(model.tags, to: live.element)
        }
        setTime(named: "LastModificationTime", in: live.element, sample: timeSample)
        if moved {
            setTime(named: "LocationChanged", in: live.element, sample: timeSample)
            let parent = try targetGroup(for: model, fallbackName: rootName)
            move(live.element, to: parent)
        }
    }

    private func onlyPreviousPasswordsDiffer(_ lhs: [VaultField], _ rhs: [VaultField]) -> Bool {
        lhs.filter { $0.key != PreviousPasswords.key } == rhs.filter { $0.key != PreviousPasswords.key }
    }

    /// An entry already in the bin stays there even if the model still carries its old folder.
    private func moved(_ location: EntryLocation, toward model: VaultEntry) -> Bool {
        if model.trashed && location.trashed { return false }
        if model.trashed != location.trashed { return true }
        return model.groupPath != location.groupPath
    }

    func applyFields(_ fields: [VaultField], to entry: XMLTreeElement) throws {
        let strings = direct(entry, "String")
        var used = Set<ObjectIdentifier>()
        for field in fields where !field.key.isEmpty {
            let match = strings.first { element in
                guard !used.contains(ObjectIdentifier(element)) else { return false }
                return storedXMLText(direct(element, "Key").first?.stringValue ?? "") == field.key
            }
            let stringElement: XMLTreeElement
            if let match {
                used.insert(ObjectIdentifier(match))
                stringElement = match
            } else {
                stringElement = XMLTreeElement(name: "String")
                stringElement.addChild(leaf("Key", field.key))
                stringElement.addChild(XMLTreeElement(name: "Value"))
                insert(stringElement, into: entry, before: ["Binary", "AutoType", "CustomData", "History"])
            }
            let value = valueNode(in: stringElement)
            if (value.stringValue ?? "") != field.value {
                value.stringValue = field.value
            }
            try setProtected(field.protected, on: value)
        }
        for field in fields where field.key.isEmpty {
            guard let match = strings.first(where: { element in
                guard !used.contains(ObjectIdentifier(element)) else { return false }
                return storedXMLText(direct(element, "Key").first?.stringValue ?? "").isEmpty
            }) else { continue }
            used.insert(ObjectIdentifier(match))
            let value = valueNode(in: match)
            if (value.stringValue ?? "") != field.value {
                value.stringValue = field.value
            }
            try setProtected(field.protected, on: value)
        }
        for element in strings where !used.contains(ObjectIdentifier(element)) {
            element.detach()
        }
    }

    private func applyTags(_ tags: String, to entry: XMLTreeElement) {
        if let existing = direct(entry, "Tags").first {
            if (existing.stringValue ?? "") != tags {
                existing.stringValue = tags
            }
            return
        }
        guard !tags.isEmpty else { return }
        insert(leaf("Tags", tags), into: entry, before: ["Times", "String", "Binary", "AutoType", "CustomData", "History"])
    }

    private func newEntry(_ model: VaultEntry, timeSample: String?) -> XMLTreeElement {
        let entry = XMLTreeElement(name: "Entry")
        entry.addChild(leaf("UUID", base64UUID(model.id)))
        entry.addChild(leaf("IconID", "0"))
        if !model.tags.isEmpty {
            entry.addChild(leaf("Tags", model.tags))
        }
        entry.addChild(timesElement(sample: timeSample))
        for field in model.fields where !field.key.isEmpty {
            let stringElement = XMLTreeElement(name: "String")
            stringElement.addChild(leaf("Key", field.key))
            let value = XMLTreeElement(name: "Value")
            value.stringValue = field.value
            if field.protected {
                value.addAttribute(XMLTreeNode.attribute(withName: "Protected", stringValue: "True"))
            }
            stringElement.addChild(value)
            entry.addChild(stringElement)
        }
        entry.addChild(XMLTreeElement(name: "History"))
        return entry
    }

    private func move(_ entry: XMLTreeElement, to parent: XMLTreeElement) {
        if entry.parent === parent { return }
        entry.detach()
        parent.addChild(entry)
    }

    // MARK: Password dates

    /// `LastModificationTime` moves on any edit, including a favorite. The oldest version still holding the password is
    /// the earliest it can be known to have been there, so that time is an upper bound on when it was set.
    func passwordDates() -> [UUID: Date] {
        let entries = walkDatabase().entries.filter { !$0.location.trashed }
        // The model is keyed by id. Two live entries sharing one can't be told apart, so neither gets a date.
        let counts = Dictionary(entries.map { ($0.id, 1) }, uniquingKeysWith: +)
        var dates: [UUID: Date] = [:]
        for live in entries where counts[live.id] == 1 {
            let password = passwordText(of: live.element)
            var earliest = modificationTime(of: live.element)
            let versions = direct(live.element, "History").flatMap { direct($0, "Entry") }
            for version in versions.reversed() {
                guard passwordText(of: version) == password else { break }
                if let time = modificationTime(of: version) { earliest = min(earliest ?? time, time) }
            }
            if let earliest { dates[live.id] = earliest }
        }
        return dates
    }

    private func passwordText(of entry: XMLTreeElement) -> String {
        let field = direct(entry, "String").first { direct($0, "Key").first?.stringValue == "Password" }
        return field.flatMap { direct($0, "Value").first }?.stringValue ?? ""
    }

    private func modificationTime(of entry: XMLTreeElement) -> Date? {
        direct(entry, "Times").first.flatMap { direct($0, "LastModificationTime").first }?.stringValue.flatMap(parseTime)
    }

    // MARK: History

    /// KeePassXC drops the oldest items down to HistoryMaxItems, then drops the item that crosses HistoryMaxSize and everything older.
    private func rememberPreviousVersion(of entry: XMLTreeElement) throws {
        guard let clone = entry.copy() else {
            throw KDBXError.xml("Could not copy an entry into its history.")
        }
        for history in direct(clone, "History") {
            history.detach()
        }
        let history = direct(entry, "History").first ?? {
            let created = XMLTreeElement(name: "History")
            entry.addChild(created)
            return created
        }()
        history.addChild(clone)
        trimHistory(history)
    }

    func trimHistory(_ history: XMLTreeElement) {
        let limits = historyLimits()
        var items = direct(history, "Entry")
        if limits.items >= 0, items.count > limits.items {
            for item in items.prefix(items.count - limits.items) {
                item.detach()
            }
            items = direct(history, "Entry")
        }
        guard limits.bytes >= 0 else { return }
        var total = 0
        var keepFrom = 0
        var overflow = false
        for index in stride(from: items.count - 1, through: 0, by: -1) {
            let size = entrySize(items[index])
            if total + size > limits.bytes {
                keepFrom = index + 1
                overflow = true
                break
            }
            total += size
        }
        guard overflow else { return }
        for item in items.prefix(keepFrom) {
            item.detach()
        }
    }

    private func historyLimits() -> (items: Int, bytes: Int) {
        let meta = document.rootElement().flatMap { direct($0, "Meta").first }
        func integer(_ name: String, default fallback: Int) -> Int {
            guard let meta, let text = direct(meta, name).first?.stringValue else { return fallback }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Int(trimmed) else { return fallback }
            return value < -1 ? fallback : value
        }
        return (integer("HistoryMaxItems", default: 10), integer("HistoryMaxSize", default: 6 * 1024 * 1024))
    }

    /// Byte count KeePassXC uses for HistoryMaxSize: strings (including missing default keys), autotype, custom data, tags, and raw attachments.
    private func entrySize(_ entry: XMLTreeElement) -> Int {
        var size = 0
        var seenKeys = Set<String>()
        for stringElement in direct(entry, "String") {
            let key = direct(stringElement, "Key").first?.stringValue ?? ""
            let value = direct(stringElement, "Value").first?.stringValue ?? ""
            size += key.utf8.count + value.utf8.count
            seenKeys.insert(key)
        }
        for key in ["Title", "UserName", "Password", "URL", "Notes"] where !seenKeys.contains(key) {
            size += key.utf8.count
        }
        if let autoType = direct(entry, "AutoType").first {
            for association in direct(autoType, "Association") {
                let window = direct(association, "Window").first?.stringValue ?? ""
                let sequence = direct(association, "KeystrokeSequence").first?.stringValue
                    ?? direct(association, "Sequence").first?.stringValue
                    ?? ""
                size += window.utf8.count + sequence.utf8.count
            }
        }
        if let custom = direct(entry, "CustomData").first {
            for item in direct(custom, "Item") {
                let key = direct(item, "Key").first?.stringValue ?? ""
                let value = direct(item, "Value").first?.stringValue ?? ""
                size += key.utf8.count + value.utf8.count
            }
        }
        if let tags = direct(entry, "Tags").first?.stringValue {
            var seen = Set<String>()
            for raw in tags.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\t" }) {
                let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty, seen.insert(tag).inserted else { continue }
                size += tag.utf8.count
            }
        }
        let payloads = binaryPayloads
        var inlineMeta: [String: Data]?
        for binary in direct(entry, "Binary") {
            let key = direct(binary, "Key").first?.stringValue ?? ""
            size += key.utf8.count
            guard let value = direct(binary, "Value").first else { continue }
            if let ref = value.attribute(forName: "Ref")?.stringValue {
                if let index = Int(ref), payloads.indices.contains(index) {
                    size += payloads[index].count
                } else {
                    let resolved = inlineMeta ?? {
                        let loaded = metaBinaries()
                        inlineMeta = loaded
                        return loaded
                    }()
                    if let data = resolved[ref] {
                        size += data.count
                    }
                }
            } else if !isInnerProtected(value) {
                let text = (value.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { continue }
                let compressed = value.attribute(forName: "Compressed")?.stringValue?.lowercased() == "true"
                if compressed, let raw = try? gzipDecompress(data) {
                    size += raw.count
                } else {
                    size += data.count
                }
            }
        }
        return size
    }

    // MARK: Groups

    private func targetGroup(for model: VaultEntry, fallbackName: String) throws -> XMLTreeElement {
        if model.trashed {
            return try ensureRecycleBin(fallbackName: fallbackName)
        }
        return try group(at: model.groupPath, fallbackName: fallbackName)
    }

    /// The group at `path` below the root group, made where missing. Never one inside the Recycle Bin.
    func group(at path: [String], fallbackName: String) throws -> XMLTreeElement {
        var current = try firstRootGroup(fallbackName: fallbackName)
        for component in path {
            if let child = direct(current, "Group").first(where: { groupName($0) == component && !isRecycleGroup($0) }) {
                current = child
                continue
            }
            let created = makeGroup(named: component)
            current.addChild(created)
            current = created
        }
        return current
    }

    private func firstRootGroup(fallbackName: String) throws -> XMLTreeElement {
        let root = try rootContainer()
        if let existing = direct(root, "Group").first {
            return existing
        }
        let name = fallbackName.isEmpty ? "PasswordPie" : fallbackName
        let created = makeGroup(named: name)
        root.addChild(created)
        return created
    }

    private func ensureRecycleBin(fallbackName: String) throws -> XMLTreeElement {
        try ensureRecycleBin(fallbackName: fallbackName, id: nil, at: nil)
    }

    /// The Recycle Bin, made when the database has none. `id` and `at`, when given, are the new group's UUID and times
    /// and the time the database says its bin changed, so two Macs that make it the same way write the same file.
    func ensureRecycleBin(fallbackName: String, id newID: UUID?, at time: Date?) throws -> XMLTreeElement {
        if let id = recycleBinID(), let found = findGroup(uuid: id) {
            return found
        }
        if let named = allGroups().first(where: { groupName($0).caseInsensitiveCompare("Recycle Bin") == .orderedSame }) {
            if let id = direct(named, "UUID").first.flatMap({ uuidFromBase64($0.stringValue ?? "") }), !isNilUUID(id) {
                try setMeta("RecycleBinUUID", base64UUID(id), replacing: false)
            }
            try setMeta("RecycleBinEnabled", "True", replacing: false)
            return named
        }
        let parent = try firstRootGroup(fallbackName: fallbackName)
        let bin = makeGroup(named: "Recycle Bin", id: newID, at: time)
        parent.addChild(bin)
        let id = direct(bin, "UUID").first?.stringValue ?? base64UUID(UUID())
        try setMeta("RecycleBinUUID", id, replacing: true)
        try setMeta("RecycleBinEnabled", "True", replacing: false)
        try setMeta("RecycleBinChanged", formatTime(time ?? Date(), like: firstTimeText(named: "LastModificationTime")), replacing: true)
        return bin
    }

    private func makeGroup(named name: String, id: UUID? = nil, at time: Date? = nil) -> XMLTreeElement {
        let group = XMLTreeElement(name: "Group")
        group.addChild(leaf("UUID", base64UUID(id ?? UUID())))
        group.addChild(leaf("Name", name))
        group.addChild(leaf("IconID", "48"))
        group.addChild(timesElement(sample: firstTimeText(named: "LastModificationTime"), at: time ?? Date()))
        return group
    }

    /// A time as this database writes them: base64 seconds in KDBX 4, ISO 8601 in a file that already writes those.
    var timeSample: String? {
        firstTimeText(named: "LastModificationTime") ?? (version < 0x00040000 ? "1970-01-01T00:00:00Z" : nil)
    }

    private func findGroup(uuid: UUID) -> XMLTreeElement? {
        allGroups().first { element in
            direct(element, "UUID").first.flatMap { uuidFromBase64($0.stringValue ?? "") } == uuid
        }
    }

    private func allGroups() -> [XMLTreeElement] {
        guard let root = document.rootElement().flatMap({ direct($0, "Root").first }) else { return [] }
        var found: [XMLTreeElement] = []
        var pending = direct(root, "Group")
        while !pending.isEmpty {
            let group = pending.removeFirst()
            found.append(group)
            pending.append(contentsOf: direct(group, "Group"))
        }
        return found
    }

    private func isRecycleGroup(_ group: XMLTreeElement) -> Bool {
        if groupName(group).caseInsensitiveCompare("Recycle Bin") == .orderedSame { return true }
        guard let id = recycleBinID() else { return false }
        return direct(group, "UUID").first.flatMap { uuidFromBase64($0.stringValue ?? "") } == id
    }

    private func groupName(_ group: XMLTreeElement) -> String {
        direct(group, "Name").first?.stringValue ?? ""
    }

    func recycleBinID() -> UUID? {
        guard let file = document.rootElement(), let meta = direct(file, "Meta").first else { return nil }
        guard let text = direct(meta, "RecycleBinUUID").first?.stringValue, let id = uuidFromBase64(text), !isNilUUID(id) else {
            return nil
        }
        return id
    }

    /// `replacing` false leaves an existing element, including an explicit RecycleBinEnabled of False.
    private func setMeta(_ name: String, _ value: String, replacing: Bool) throws {
        guard let file = document.rootElement() else { throw KDBXError.xml("The database XML has no root.") }
        let meta: XMLTreeElement
        if let existing = direct(file, "Meta").first {
            meta = existing
        } else {
            meta = XMLTreeElement(name: "Meta")
            if let root = direct(file, "Root").first, let children = file.children, let index = children.firstIndex(where: { $0 === root }) {
                file.insertChild(meta, at: index)
            } else {
                file.addChild(meta)
            }
        }
        if let existing = direct(meta, name).first {
            if !replacing { return }
            if (existing.stringValue ?? "") != value {
                existing.stringValue = value
            }
            return
        }
        meta.addChild(leaf(name, value))
    }

    private func rootContainer() throws -> XMLTreeElement {
        guard let file = document.rootElement(), let root = direct(file, "Root").first else {
            throw KDBXError.xml("The database XML has no root.")
        }
        return root
    }

    // MARK: Times

    private func setTime(named name: String, in entry: XMLTreeElement, sample fallback: String?) {
        let times = direct(entry, "Times").first ?? {
            let created = XMLTreeElement(name: "Times")
            insert(created, into: entry, before: ["History"])
            return created
        }()
        let node = direct(times, name).first ?? {
            let created = XMLTreeElement(name: name)
            times.addChild(created)
            return created
        }()
        let existing = node.stringValue ?? ""
        let formatted = formatTime(Date(), like: existing.isEmpty ? fallback : existing)
        if (node.stringValue ?? "") != formatted {
            node.stringValue = formatted
        }
    }

    private func timesElement(sample: String?, at time: Date = Date()) -> XMLTreeElement {
        let now = formatTime(time, like: sample)
        let times = XMLTreeElement(name: "Times")
        for name in ["CreationTime", "LastModificationTime", "LastAccessTime", "ExpiryTime"] {
            times.addChild(leaf(name, now))
        }
        times.addChild(leaf("Expires", "False"))
        times.addChild(leaf("UsageCount", "0"))
        times.addChild(leaf("LocationChanged", now))
        return times
    }

    func firstTimeText(named name: String) -> String? {
        guard let root = document.rootElement() else { return nil }
        var found: String?
        walkElements(root) { element in
            guard found == nil, element.name == name, let text = element.stringValue, !text.isEmpty else { return }
            found = text
        }
        return found
    }

    // MARK: XML helpers

    private func valueNode(in stringElement: XMLTreeElement) -> XMLTreeElement {
        if let value = direct(stringElement, "Value").first { return value }
        let value = XMLTreeElement(name: "Value")
        stringElement.addChild(value)
        return value
    }

    private func setProtected(_ protected: Bool, on value: XMLTreeElement) throws {
        if isInnerProtected(value) == protected { return }
        if let attribute = protectedAttribute(value) {
            if protected {
                attribute.stringValue = "True"
            } else if let name = attribute.name {
                value.removeAttribute(forName: name)
            }
            return
        }
        guard protected else { return }
        value.addAttribute(XMLTreeNode.attribute(withName: "Protected", stringValue: "True"))
    }

    private func insert(_ child: XMLTreeElement, into parent: XMLTreeElement, before names: [String]) {
        if let children = parent.children {
            if let index = children.firstIndex(where: { node in
                guard let element = node as? XMLTreeElement else { return false }
                return names.contains(element.name ?? "")
            }) {
                parent.insertChild(child, at: index)
                return
            }
        }
        parent.addChild(child)
    }

    private func leaf(_ name: String, _ value: String) -> XMLTreeElement {
        let element = XMLTreeElement(name: name)
        element.stringValue = value
        return element
    }
}

// MARK: Protected stream

/// Decrypts every non-empty `Protected="True"` value in document order, including history.
/// An empty protected value does not advance the stream, matching KeePassXC.
func decryptProtectedValues(
    in document: XMLTreeDocument,
    streamKey: Data,
    algorithm: KDBXInnerStreamAlgorithm = .chacha20
) throws {
    try cryptProtectedValues(in: document, streamKey: streamKey, algorithm: algorithm, encrypting: false)
}

func cryptProtectedValues(
    in document: XMLTreeDocument,
    streamKey: Data,
    algorithm: KDBXInnerStreamAlgorithm = .chacha20,
    encrypting: Bool
) throws {
    enum InnerStream {
        case salsa20(Salsa20)
        case chacha20(ChaCha20)
    }
    var stream: InnerStream
    switch algorithm {
    case .none:
        return
    case .salsa20:
        stream = .salsa20(Salsa20(protectedStreamKey: streamKey))
    case .chacha20:
        let parts = sha512SplitKey(protectedStreamKey: streamKey)
        stream = .chacha20(ChaCha20(key: parts.key, nonce: parts.nonce, counter: 0))
    }
    guard let root = document.rootElement() else { return }
    func xorStream(_ input: Data) -> Data {
        switch stream {
        case .salsa20(var s):
            let out = s.xor(input)
            stream = .salsa20(s)
            return out
        case .chacha20(var c):
            let out = c.xor(input)
            stream = .chacha20(c)
            return out
        }
    }
    var failure: Error?
    walkElements(root) { element in
        guard failure == nil, element.name == "Value", isInnerProtected(element) else { return }
        let text = element.stringValue ?? ""
        if encrypting {
            guard !text.isEmpty else { return }
            element.stringValue = xorStream(Data(text.utf8)).base64EncodedString()
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if !text.isEmpty { element.stringValue = "" }
            return
        }
        guard let decoded = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters) else {
            failure = KDBXError.xml("A protected value is not valid base64.")
            return
        }
        element.stringValue = String(decoding: xorStream(decoded), as: UTF8.self)
    }
    if let failure { throw failure }
}

func parseKDBXDocument(_ data: Data) throws -> XMLTreeDocument {
    let document: XMLTreeDocument
    do {
        document = try XMLTreeDocument(data: data)
    } catch {
        throw KDBXError.xml(error.localizedDescription)
    }
    try requireTextOnlyValues(in: document)
    return document
}

/// The old writer could turn `&lt;b&gt;` in a note into a real element. A nested `Value Protected="True"` would then
/// shift the decryption stream for every later password, so such a document is damage even though it parses.
private func requireTextOnlyValues(in document: XMLTreeDocument) throws {
    guard let root = document.rootElement() else { return }
    var damaged = false
    walkElements(root) { element in
        guard !damaged, element.name == "String" else { return }
        for value in direct(element, "Value") where value.children?.contains(where: { $0.kind == .element }) == true {
            damaged = true
        }
    }
    if damaged {
        throw KDBXError.xml("A field value contains XML elements.")
    }
}

func parseKDBXDocument(xml: String) throws -> XMLTreeDocument {
    do {
        return try XMLTreeDocument(xmlString: xml)
    } catch {
        throw KDBXError.xml(error.localizedDescription)
    }
}

func isInnerProtected(_ element: XMLTreeElement?) -> Bool {
    guard let element, let value = protectedAttribute(element)?.stringValue else { return false }
    return value.caseInsensitiveCompare("true") == .orderedSame
}

private func protectedAttribute(_ element: XMLTreeElement) -> XMLTreeNode? {
    for attribute in element.attributes ?? [] {
        if attribute.name?.caseInsensitiveCompare("Protected") == .orderedSame {
            return attribute
        }
    }
    return nil
}

func direct(_ element: XMLTreeElement, _ name: String) -> [XMLTreeElement] {
    (element.children ?? []).compactMap { node in
        guard let child = node as? XMLTreeElement, child.name == name else { return nil }
        return child
    }
}

func walkElements(_ element: XMLTreeElement, _ body: (XMLTreeElement) -> Void) {
    body(element)
    for child in element.children ?? [] {
        guard let element = child as? XMLTreeElement else { continue }
        walkElements(element, body)
    }
}

private func isNilUUID(_ id: UUID) -> Bool {
    id.uuidString == "00000000-0000-0000-0000-000000000000"
}

/// Either form a KeePass time can take: base64 seconds since 0001-01-01, or ISO 8601.
func parseTime(_ text: String) -> Date? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.contains("-") || trimmed.contains(":") {
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: trimmed) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: trimmed)
    }
    guard let data = Data(base64Encoded: trimmed), data.count == 8 else { return nil }
    var value: UInt64 = 0
    for byte in data.reversed() { value = value << 8 | UInt64(byte) }
    // The bytes come from the file, so the subtraction must not be able to trap.
    let (seconds, overflowed) = Int64(bitPattern: value).subtractingReportingOverflow(62_135_596_800)
    return overflowed ? nil : Date(timeIntervalSince1970: TimeInterval(seconds))
}

/// KeePass epoch is 0001-01-01 UTC. ISO is used only when the file already writes ISO timestamps.
func formatTime(_ date: Date, like sample: String?) -> String {
    if let sample, sample.contains("-") || sample.contains(":") {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
    let seconds = Int64(date.timeIntervalSince1970.rounded()) + 62_135_596_800
    var value = UInt64(bitPattern: seconds)
    var data = Data(count: 8)
    for index in 0..<8 {
        data[index] = UInt8(truncatingIfNeeded: value)
        value >>= 8
    }
    return data.base64EncodedString()
}
