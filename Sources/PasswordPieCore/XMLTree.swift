import Foundation
import libxml2

/// Errors thrown when parsing, validating, copying, or querying an XML document.
enum XMLTreeError: Error, LocalizedError, Equatable {
    case parseFailed(String)
    case doctypeNotAllowed
    case copyFailed
    case invalidXPath(String)

    var errorDescription: String? {
        switch self {
        case .parseFailed(let reason):
            return reason
        case .doctypeNotAllowed:
            return "XML DOCTYPE declarations are not allowed."
        case .copyFailed:
            return "Could not copy the XML document."
        case .invalidXPath(let expression):
            return "Invalid XPath expression: \(expression)"
        }
    }
}

/// One-time thread-safe libxml2 initialization: disables all external entity loading process-wide.
private let initializeLibXMLOnce: Void = {
    xmlInitParser()
    xmlSetExternalEntityLoader { _, _, _ in
        nil
    }
}()

/// Collects structured parser errors on the current thread without writing to stderr.
private final class XMLParseErrorCollector {
    var messages: [String] = []
}

private func xmlTreeStructuredErrorCallback(_ userData: UnsafeMutableRawPointer?, _ error: xmlErrorPtr?) {
    guard let userData, let error, let rawMessage = error.pointee.message else { return }
    let message = String(cString: rawMessage).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { return }
    let collector = Unmanaged<XMLParseErrorCollector>.fromOpaque(userData).takeUnretainedValue()
    collector.messages.append(message)
}

// MARK: - Ownership & Wrapper Identity

private final class WeakNodeBox {
    weak var value: XMLTreeNode?
    init(_ value: XMLTreeNode) {
        self.value = value
    }
}

/// Owned exclusively by `XMLTreeDocument` so wrappers vended for a live document keep stable `ObjectIdentifier`s
/// for the document's lifetime without creating a retain cycle with `XMLDocStorage`.
private final class XMLWrapperPinPool {
    var nodes: [UnsafeMutableRawPointer: XMLTreeNode] = [:]
}

/// Common storage interface shared by document-owned nodes (`XMLDocStorage`) and detached subtrees (`XMLDetachedStorage`).
private protocol XMLTreeStorage: AnyObject {
    var docPtr: xmlDocPtr? { get }
    var docStorage: XMLDocStorage? { get }
    func wrapNode(_ ptr: xmlNodePtr) -> XMLTreeNode
    func wrapElement(_ ptr: xmlNodePtr) -> XMLTreeElement
    func detachSubtree(rootedAt ptr: xmlNodePtr) -> XMLDetachedStorage
    func adoptDetached(_ detached: XMLDetachedStorage, rootPtr: xmlNodePtr) -> xmlNodePtr
    func registerMigrated(_ wrapper: XMLTreeNode, for ptr: xmlNodePtr)
    func removeCachedSubtree(rootedAt ptr: xmlNodePtr) -> [XMLTreeNode]
    func hasCachedWrappers(inSubtreeRootedAt ptr: xmlNodePtr) -> Bool
}

/// Owns a live `xmlDocPtr` and maintains the canonical `[xmlNodePtr: XMLTreeNode]` cache for `ObjectIdentifier` stability.
private final class XMLDocStorage: XMLTreeStorage {
    let docPtr: xmlDocPtr?
    private let ownedDoc: xmlDocPtr
    private let lock = NSLock()
    private var weakCache: [UnsafeMutableRawPointer: WeakNodeBox] = [:]
    weak var pinPool: XMLWrapperPinPool?

    init(docPtr: xmlDocPtr) {
        self.docPtr = docPtr
        self.ownedDoc = docPtr
    }

    deinit {
        xmlFreeDoc(ownedDoc)
    }

    var docStorage: XMLDocStorage? { self }

    func wrapNode(_ ptr: xmlNodePtr) -> XMLTreeNode {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache[key]?.value {
            return existing
        }
        let created: XMLTreeNode = ptr.pointee.type == XML_ELEMENT_NODE
            ? XMLTreeElement(nodePtr: ptr, storage: self)
            : XMLTreeNode(nodePtr: ptr, storage: self)
        weakCache[key] = WeakNodeBox(created)
        pinPool?.nodes[key] = created
        return created
    }

    func wrapElement(_ ptr: xmlNodePtr) -> XMLTreeElement {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache[key]?.value as? XMLTreeElement {
            return existing
        }
        let created = XMLTreeElement(nodePtr: ptr, storage: self)
        weakCache[key] = WeakNodeBox(created)
        pinPool?.nodes[key] = created
        return created
    }

    func registerMigrated(_ wrapper: XMLTreeNode, for ptr: xmlNodePtr) {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        wrapper.storage = self
        weakCache[key] = WeakNodeBox(wrapper)
        pinPool?.nodes[key] = wrapper
    }

    func removeCachedSubtree(rootedAt ptr: xmlNodePtr) -> [XMLTreeNode] {
        var collected: [XMLTreeNode] = []
        lock.lock()
        defer { lock.unlock() }
        collectAndRemoveSubtree(ptr, into: &collected)
        return collected
    }

    private func collectAndRemoveSubtree(_ ptr: xmlNodePtr, into collected: inout [XMLTreeNode]) {
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache.removeValue(forKey: key)?.value {
            collected.append(existing)
        }
        pinPool?.nodes.removeValue(forKey: key)
        var child = ptr.pointee.children
        while let current = child {
            collectAndRemoveSubtree(current, into: &collected)
            child = current.pointee.next
        }
    }

    func hasCachedWrappers(inSubtreeRootedAt ptr: xmlNodePtr) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return containsLiveWrapper(in: ptr)
    }

    private func containsLiveWrapper(in ptr: xmlNodePtr) -> Bool {
        let key = UnsafeMutableRawPointer(ptr)
        if weakCache[key]?.value != nil {
            return true
        }
        var child = ptr.pointee.children
        while let current = child {
            if containsLiveWrapper(in: current) {
                return true
            }
            child = current.pointee.next
        }
        return false
    }

    func detachSubtree(rootedAt ptr: xmlNodePtr) -> XMLDetachedStorage {
        let migrated = removeCachedSubtree(rootedAt: ptr)
        xmlUnlinkNode(ptr)
        let detached = XMLDetachedStorage(rootNodePtr: ptr, backingDoc: self)
        for wrapper in migrated {
            if let nodePtr = wrapper.rawNodePtr {
                detached.registerMigrated(wrapper, for: nodePtr)
            }
        }
        return detached
    }

    func adoptDetached(_ detached: XMLDetachedStorage, rootPtr: xmlNodePtr) -> xmlNodePtr {
        let migrated = detached.takeAllCachedWrappers()
        // If the subtree still references strings interned in a DIFFERENT document's dictionary,
        // clone it into this document so `xmlFreeDoc` never frees another document's interned string.
        if let sourceDoc = detached.backingDoc, sourceDoc !== self {
            guard let cloned = xmlDocCopyNode(rootPtr, ownedDoc, 1) else {
                fatalError("libxml2 failed to copy detached node across documents")
            }
            let mapping = buildPointerMap(from: rootPtr, to: cloned)
            detached.releaseAndFreeRoot()
            for wrapper in migrated {
                if let oldPtr = wrapper.rawNodePtr, let newPtr = mapping[UnsafeMutableRawPointer(oldPtr)] {
                    wrapper.rawNodePtr = newPtr
                    registerMigrated(wrapper, for: newPtr)
                }
            }
            return cloned
        }
        detached.relinquishRootWithoutFreeing()
        if detached.backingDoc == nil {
            xmlSetTreeDoc(rootPtr, ownedDoc)
        }
        for wrapper in migrated {
            if let nodePtr = wrapper.rawNodePtr {
                registerMigrated(wrapper, for: nodePtr)
            }
        }
        return rootPtr
    }
}

/// Owns a detached `xmlNodePtr` subtree (newly constructed, copied, or unlinked from a document).
/// Retains `backingDoc` when unlinked from a parsed document so `doc->dict` stays valid until `xmlFreeNode` runs.
private final class XMLDetachedStorage: XMLTreeStorage {
    private var rootNodePtr: xmlNodePtr?
    let backingDoc: XMLDocStorage?
    private let lock = NSLock()
    private var weakCache: [UnsafeMutableRawPointer: WeakNodeBox] = [:]

    init(rootNodePtr: xmlNodePtr, backingDoc: XMLDocStorage?) {
        self.rootNodePtr = rootNodePtr
        self.backingDoc = backingDoc
    }

    deinit {
        // Free the node BEFORE ARC releases `backingDoc`, so `xmlFreeNode` can safely inspect `doc->dict`.
        if let ptr = rootNodePtr {
            xmlFreeNode(ptr)
        }
    }

    var docPtr: xmlDocPtr? { backingDoc?.docPtr }
    var docStorage: XMLDocStorage? { backingDoc }

    func wrapNode(_ ptr: xmlNodePtr) -> XMLTreeNode {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache[key]?.value {
            return existing
        }
        let created: XMLTreeNode = ptr.pointee.type == XML_ELEMENT_NODE
            ? XMLTreeElement(nodePtr: ptr, storage: self)
            : XMLTreeNode(nodePtr: ptr, storage: self)
        weakCache[key] = WeakNodeBox(created)
        return created
    }

    func wrapElement(_ ptr: xmlNodePtr) -> XMLTreeElement {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache[key]?.value as? XMLTreeElement {
            return existing
        }
        let created = XMLTreeElement(nodePtr: ptr, storage: self)
        weakCache[key] = WeakNodeBox(created)
        return created
    }

    func registerMigrated(_ wrapper: XMLTreeNode, for ptr: xmlNodePtr) {
        lock.lock()
        defer { lock.unlock() }
        wrapper.storage = self
        weakCache[UnsafeMutableRawPointer(ptr)] = WeakNodeBox(wrapper)
    }

    func removeCachedSubtree(rootedAt ptr: xmlNodePtr) -> [XMLTreeNode] {
        var collected: [XMLTreeNode] = []
        lock.lock()
        defer { lock.unlock() }
        collectAndRemoveSubtree(ptr, into: &collected)
        return collected
    }

    private func collectAndRemoveSubtree(_ ptr: xmlNodePtr, into collected: inout [XMLTreeNode]) {
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache.removeValue(forKey: key)?.value {
            collected.append(existing)
        }
        var child = ptr.pointee.children
        while let current = child {
            collectAndRemoveSubtree(current, into: &collected)
            child = current.pointee.next
        }
    }

    func hasCachedWrappers(inSubtreeRootedAt ptr: xmlNodePtr) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return containsLiveWrapper(in: ptr)
    }

    private func containsLiveWrapper(in ptr: xmlNodePtr) -> Bool {
        if weakCache[UnsafeMutableRawPointer(ptr)]?.value != nil {
            return true
        }
        var child = ptr.pointee.children
        while let current = child {
            if containsLiveWrapper(in: current) {
                return true
            }
            child = current.pointee.next
        }
        return false
    }

    func takeAllCachedWrappers() -> [XMLTreeNode] {
        lock.lock()
        defer { lock.unlock() }
        let wrappers = weakCache.values.compactMap(\.value)
        weakCache.removeAll()
        return wrappers
    }

    func relinquishRootWithoutFreeing() {
        rootNodePtr = nil
    }

    func releaseAndFreeRoot() {
        if let ptr = rootNodePtr {
            rootNodePtr = nil
            xmlFreeNode(ptr)
        }
    }

    func detachSubtree(rootedAt ptr: xmlNodePtr) -> XMLDetachedStorage {
        if ptr == rootNodePtr {
            return self
        }
        let migrated = removeCachedSubtree(rootedAt: ptr)
        xmlUnlinkNode(ptr)
        let detached = XMLDetachedStorage(rootNodePtr: ptr, backingDoc: backingDoc)
        for wrapper in migrated {
            if let nodePtr = wrapper.rawNodePtr {
                detached.registerMigrated(wrapper, for: nodePtr)
            }
        }
        return detached
    }

    func adoptDetached(_ detached: XMLDetachedStorage, rootPtr: xmlNodePtr) -> xmlNodePtr {
        let migrated = detached.takeAllCachedWrappers()
        if let sourceDoc = detached.backingDoc, sourceDoc !== backingDoc {
            guard let cloned = xmlDocCopyNode(rootPtr, docPtr, 1) else {
                fatalError("libxml2 failed to copy detached node across detached subtrees")
            }
            let mapping = buildPointerMap(from: rootPtr, to: cloned)
            detached.releaseAndFreeRoot()
            for wrapper in migrated {
                if let oldPtr = wrapper.rawNodePtr, let newPtr = mapping[UnsafeMutableRawPointer(oldPtr)] {
                    wrapper.rawNodePtr = newPtr
                    registerMigrated(wrapper, for: newPtr)
                }
            }
            return cloned
        }
        detached.relinquishRootWithoutFreeing()
        if detached.backingDoc == nil, let targetDoc = docPtr {
            xmlSetTreeDoc(rootPtr, targetDoc)
        }
        for wrapper in migrated {
            if let nodePtr = wrapper.rawNodePtr {
                registerMigrated(wrapper, for: nodePtr)
            }
        }
        return rootPtr
    }
}

private func buildPointerMap(from oldRoot: xmlNodePtr, to newRoot: xmlNodePtr) -> [UnsafeMutableRawPointer: xmlNodePtr] {
    var map: [UnsafeMutableRawPointer: xmlNodePtr] = [:]
    func walk(_ old: xmlNodePtr, _ new: xmlNodePtr) {
        map[UnsafeMutableRawPointer(old)] = new
        var oldChild = old.pointee.children
        var newChild = new.pointee.children
        while let o = oldChild, let n = newChild {
            walk(o, n)
            oldChild = o.pointee.next
            newChild = n.pointee.next
        }
    }
    walk(oldRoot, newRoot)
    return map
}

// MARK: - XMLTreeDocument

/// Security-hardened libxml2 XML document wrapper portable across macOS and iOS.
///
/// Security invariants:
/// - Parses strictly with `XML_PARSE_NONET` only (never `NOENT`, `DTDLOAD`, `DTDATTR`, or `HUGE`).
/// - Disables external entity loading via a one-time `xmlSetExternalEntityLoader` returning `NULL`.
/// - Rejects any document containing a `<!DOCTYPE>` (`xmlGetIntSubset(doc) != nil`).
final class XMLTreeDocument: @unchecked Sendable {
    fileprivate let storage: XMLDocStorage
    private let pinPool: XMLWrapperPinPool

    init(data: Data) throws {
        _ = initializeLibXMLOnce
        guard !data.isEmpty else {
            throw XMLTreeError.parseFailed("XML document is empty.")
        }
        guard data.count <= Int(Int32.max) else {
            throw XMLTreeError.parseFailed("XML document is too large.")
        }
        guard let ctxt = xmlNewParserCtxt() else {
            throw XMLTreeError.parseFailed("Could not allocate XML parser context.")
        }
        defer { xmlFreeParserCtxt(ctxt) }

        let previousHandler = __xmlStructuredError().pointee
        let previousContext = __xmlStructuredErrorContext().pointee
        let collector = XMLParseErrorCollector()
        let collectorPtr = Unmanaged.passUnretained(collector).toOpaque()
        xmlSetStructuredErrorFunc(collectorPtr, xmlTreeStructuredErrorCallback)
        defer { xmlSetStructuredErrorFunc(previousContext, previousHandler) }

        // Strictly XML_PARSE_NONET ONLY: never NOENT, DTDLOAD, DTDATTR, or HUGE.
        let parseOptions = Int32(XML_PARSE_NONET.rawValue)
        let parsedDoc: xmlDocPtr? = data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return nil }
            return xmlCtxtReadMemory(
                ctxt,
                base.assumingMemoryBound(to: CChar.self),
                Int32(rawBuffer.count),
                nil,
                nil,
                parseOptions
            )
        }

        guard let doc = parsedDoc, ctxt.pointee.wellFormed != 0 else {
            if let doc = parsedDoc {
                xmlFreeDoc(doc)
            }
            if !collector.messages.isEmpty {
                throw XMLTreeError.parseFailed(collector.messages.joined(separator: "; "))
            }
            if let lastError = xmlCtxtGetLastError(ctxt), let msg = lastError.pointee.message {
                let text = String(cString: msg).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    throw XMLTreeError.parseFailed(text)
                }
            }
            throw XMLTreeError.parseFailed("The XML document could not be parsed.")
        }

        // Reject any DOCTYPE declaration outright (blocks XXE & Billion Laughs DTD payloads).
        if xmlGetIntSubset(doc) != nil {
            xmlFreeDoc(doc)
            throw XMLTreeError.doctypeNotAllowed
        }

        let storage = XMLDocStorage(docPtr: doc)
        let pool = XMLWrapperPinPool()
        storage.pinPool = pool
        self.storage = storage
        self.pinPool = pool
    }

    convenience init(xmlString: String) throws {
        try self.init(data: Data(xmlString.utf8))
    }

    private init(docPtr: xmlDocPtr) {
        let storage = XMLDocStorage(docPtr: docPtr)
        let pool = XMLWrapperPinPool()
        storage.pinPool = pool
        self.storage = storage
        self.pinPool = pool
    }

    func rootElement() -> XMLTreeElement? {
        guard let docPtr = storage.docPtr, let root = xmlDocGetRootElement(docPtr) else { return nil }
        return storage.wrapElement(root)
    }

    func copyDocument() throws -> XMLTreeDocument {
        guard let docPtr = storage.docPtr, let copied = xmlCopyDoc(docPtr, 1) else {
            throw XMLTreeError.copyFailed
        }
        return XMLTreeDocument(docPtr: copied)
    }

    func xmlData() -> Data {
        guard let docPtr = storage.docPtr, let buffer = xmlBufferCreate() else { return Data() }
        defer { xmlBufferFree(buffer) }
        guard let saveCtxt = xmlSaveToBuffer(buffer, "UTF-8", 0) else { return Data() }
        _ = xmlSaveDoc(saveCtxt, docPtr)
        _ = xmlSaveClose(saveCtxt)
        let length = Int(xmlBufferLength(buffer))
        guard length > 0, let content = xmlBufferContent(buffer) else { return Data() }
        return Data(bytes: content, count: length)
    }

    var xmlString: String {
        String(decoding: xmlData(), as: UTF8.self)
    }

    func nodes(forXPath expression: String) throws -> [XMLTreeNode] {
        guard let docPtr = storage.docPtr, let xpathCtx = xmlXPathNewContext(docPtr) else {
            throw XMLTreeError.invalidXPath(expression)
        }
        defer { xmlXPathFreeContext(xpathCtx) }

        let previousHandler = __xmlStructuredError().pointee
        let previousContext = __xmlStructuredErrorContext().pointee
        let collector = XMLParseErrorCollector()
        let collectorPtr = Unmanaged.passUnretained(collector).toOpaque()
        xmlSetStructuredErrorFunc(collectorPtr, xmlTreeStructuredErrorCallback)
        defer { xmlSetStructuredErrorFunc(previousContext, previousHandler) }

        guard let result = xmlXPathEvalExpression(expression, xpathCtx) else {
            throw XMLTreeError.invalidXPath(expression)
        }
        defer { xmlXPathFreeObject(result) }

        guard let nodeSet = result.pointee.nodesetval, nodeSet.pointee.nodeNr > 0, let table = nodeSet.pointee.nodeTab else {
            return []
        }
        var found: [XMLTreeNode] = []
        found.reserveCapacity(Int(nodeSet.pointee.nodeNr))
        for i in 0..<Int(nodeSet.pointee.nodeNr) {
            guard let ptr = table[i] else { continue }
            if ptr.pointee.type == XML_ATTRIBUTE_NODE {
                let attrPtr = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: xmlAttr.self)
                if let parentPtr = attrPtr.pointee.parent, let rawName = attrPtr.pointee.name {
                    let parentElement = storage.wrapElement(parentPtr)
                    found.append(XMLTreeNode(attachedAttributeName: String(cString: rawName), element: parentElement))
                }
            } else {
                found.append(storage.wrapNode(ptr))
            }
        }
        return found
    }
}

// MARK: - XMLTreeNode

class XMLTreeNode: Equatable, @unchecked Sendable {
    static func == (lhs: XMLTreeNode, rhs: XMLTreeNode) -> Bool {
        lhs === rhs
    }
    enum Kind: Equatable, Sendable {
        case element
        case text
        case comment
        case attribute
        case processingInstruction
        case other
    }

    fileprivate var rawNodePtr: xmlNodePtr?
    fileprivate var storage: (any XMLTreeStorage)?

    // Attribute-only storage (attached to an element, or detached before `addAttribute`).
    fileprivate var isAttributeNode: Bool = false
    fileprivate weak var attributeOwnerElement: XMLTreeElement?
    fileprivate var attributeNameStorage: String?
    fileprivate var detachedAttributeValue: String?

    fileprivate init(nodePtr: xmlNodePtr, storage: any XMLTreeStorage) {
        self.rawNodePtr = nodePtr
        self.storage = storage
    }

    fileprivate init(attachedAttributeName name: String, element: XMLTreeElement) {
        self.isAttributeNode = true
        self.attributeOwnerElement = element
        self.attributeNameStorage = name
    }

    fileprivate init(detachedAttributeName name: String, value: String) {
        self.isAttributeNode = true
        self.attributeNameStorage = name
        self.detachedAttributeValue = value
    }

    static func attribute(withName name: String, stringValue: String) -> XMLTreeNode {
        XMLTreeNode(detachedAttributeName: name, value: stringValue)
    }

    var kind: Kind {
        if isAttributeNode { return .attribute }
        guard let ptr = rawNodePtr else { return .other }
        switch ptr.pointee.type {
        case XML_ELEMENT_NODE:
            return .element
        case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
            // Matches Foundation.XMLNode where CDATA sections report `.text` while preserving `<![CDATA[...]]>` on disk.
            return .text
        case XML_COMMENT_NODE:
            return .comment
        case XML_ATTRIBUTE_NODE:
            return .attribute
        case XML_PI_NODE:
            return .processingInstruction
        default:
            return .other
        }
    }

    var name: String? {
        if isAttributeNode { return attributeNameStorage }
        guard let ptr = rawNodePtr else { return nil }
        switch ptr.pointee.type {
        case XML_ELEMENT_NODE, XML_PI_NODE, XML_ATTRIBUTE_NODE:
            guard let cName = ptr.pointee.name else { return nil }
            return String(cString: cName)
        default:
            return nil
        }
    }

    var stringValue: String? {
        get {
            if isAttributeNode {
                if let owner = attributeOwnerElement, let attrName = attributeNameStorage, let elemPtr = owner.rawNodePtr {
                    guard let prop = findAttribute(named: attrName, on: elemPtr) else { return "" }
                    guard let valuePtr = xmlNodeListGetString(elemPtr.pointee.doc, prop.pointee.children, 1) else { return "" }
                    defer { xmlFree(valuePtr) }
                    return String(cString: valuePtr)
                }
                return detachedAttributeValue ?? ""
            }
            guard let ptr = rawNodePtr else { return nil }
            guard let content = xmlNodeGetContent(ptr) else { return "" }
            defer { xmlFree(content) }
            return String(cString: content)
        }
        set {
            let text = newValue ?? ""
            if isAttributeNode {
                if let owner = attributeOwnerElement, let attrName = attributeNameStorage, let elemPtr = owner.rawNodePtr {
                    if let prop = findAttribute(named: attrName, on: elemPtr), let ns = prop.pointee.ns, let localName = prop.pointee.name {
                        _ = xmlSetNsProp(elemPtr, ns, localName, text)
                    } else {
                        _ = xmlSetProp(elemPtr, attrName, text)
                    }
                } else {
                    detachedAttributeValue = text
                }
                return
            }
            guard let ptr = rawNodePtr, let currentStorage = storage else { return }
            if ptr.pointee.type == XML_ELEMENT_NODE {
                removeAllChildren(of: ptr, in: currentStorage)
                if !text.isEmpty, let textNode = xmlNewDocText(ptr.pointee.doc, text) {
                    _ = xmlAddChild(ptr, textNode)
                }
            } else {
                // On text/comment/CDATA nodes, xmlNodeSetContent sets literal UTF-8 content without entity parsing.
                xmlNodeSetContent(ptr, text)
            }
        }
    }

    var parent: XMLTreeNode? {
        if isAttributeNode { return attributeOwnerElement }
        guard let ptr = rawNodePtr,
              let parentPtr = ptr.pointee.parent,
              parentPtr.pointee.type != XML_DOCUMENT_NODE,
              let currentStorage = storage else { return nil }
        return currentStorage.wrapNode(parentPtr)
    }

    var index: Int {
        guard let ptr = rawNodePtr else { return 0 }
        var count = 0
        var prev = ptr.pointee.prev
        while let current = prev {
            count += 1
            prev = current.pointee.prev
        }
        return count
    }

    var children: [XMLTreeNode]? {
        guard let ptr = rawNodePtr, let currentStorage = storage else { return nil }
        var result: [XMLTreeNode] = []
        var child = ptr.pointee.children
        while let current = child {
            result.append(currentStorage.wrapNode(current))
            child = current.pointee.next
        }
        return result
    }

    var childCount: Int {
        guard let ptr = rawNodePtr else { return 0 }
        var count = 0
        var child = ptr.pointee.children
        while let current = child {
            count += 1
            child = current.pointee.next
        }
        return count
    }

    func detach() {
        if isAttributeNode {
            if let owner = attributeOwnerElement, let attrName = attributeNameStorage, let elemPtr = owner.rawNodePtr {
                detachedAttributeValue = stringValue
                _ = xmlUnsetProp(elemPtr, attrName)
                attributeOwnerElement = nil
            }
            return
        }
        guard let ptr = rawNodePtr, ptr.pointee.parent != nil, let currentStorage = storage else { return }
        _ = currentStorage.detachSubtree(rootedAt: ptr)
    }

    var xmlString: String {
        guard let ptr = rawNodePtr, let buffer = xmlBufferCreate() else { return "" }
        defer { xmlBufferFree(buffer) }
        guard let saveCtxt = xmlSaveToBuffer(buffer, "UTF-8", 0) else { return "" }
        _ = xmlSaveTree(saveCtxt, ptr)
        _ = xmlSaveClose(saveCtxt)
        let length = Int(xmlBufferLength(buffer))
        guard length > 0, let content = xmlBufferContent(buffer) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: content, count: length), as: UTF8.self)
    }
}

private func attributeQualifiedName(_ prop: xmlAttrPtr) -> String? {
    guard let rawName = prop.pointee.name else { return nil }
    let localName = String(cString: rawName)
    if let ns = prop.pointee.ns, let rawPrefix = ns.pointee.prefix {
        return "\(String(cString: rawPrefix)):\(localName)"
    }
    return localName
}

private func findAttribute(named name: String, on elementPtr: xmlNodePtr) -> xmlAttrPtr? {
    var prop = elementPtr.pointee.properties
    while let current = prop {
        if attributeQualifiedName(current) == name {
            return current
        }
        prop = current.pointee.next
    }
    return nil
}

private func removeAllChildren(of elementPtr: xmlNodePtr, in storage: any XMLTreeStorage) {
    var child = elementPtr.pointee.children
    while let current = child {
        let next = current.pointee.next
        if storage.hasCachedWrappers(inSubtreeRootedAt: current) {
            _ = storage.detachSubtree(rootedAt: current)
        } else {
            xmlUnlinkNode(current)
            xmlFreeNode(current)
        }
        child = next
    }
}

// MARK: - XMLTreeElement

final class XMLTreeElement: XMLTreeNode, @unchecked Sendable {
    init(name: String) {
        _ = initializeLibXMLOnce
        guard let ptr = xmlNewNode(nil, name) else {
            fatalError("libxml2 failed to allocate element '\(name)'")
        }
        let storage = XMLDetachedStorage(rootNodePtr: ptr, backingDoc: nil)
        super.init(nodePtr: ptr, storage: storage)
        storage.registerMigrated(self, for: ptr)
    }

    fileprivate override init(nodePtr: xmlNodePtr, storage: any XMLTreeStorage) {
        super.init(nodePtr: nodePtr, storage: storage)
    }

    static func parse(xmlString: String) throws -> XMLTreeElement {
        let doc = try XMLTreeDocument(xmlString: xmlString)
        guard let root = doc.rootElement(), let copied = root.copy() else {
            throw XMLTreeError.parseFailed("Could not parse XML element.")
        }
        return copied
    }

    func copy() -> XMLTreeElement? {
        guard let ptr = rawNodePtr, let copied = xmlCopyNode(ptr, 1) else { return nil }
        let detached = XMLDetachedStorage(rootNodePtr: copied, backingDoc: nil)
        return detached.wrapElement(copied)
    }

    var attributes: [XMLTreeNode]? {
        guard let ptr = rawNodePtr else { return nil }
        var result: [XMLTreeNode] = []
        var prop = ptr.pointee.properties
        while let current = prop {
            if let name = attributeQualifiedName(current) {
                result.append(XMLTreeNode(attachedAttributeName: name, element: self))
            }
            prop = current.pointee.next
        }
        return result
    }

    func attribute(forName name: String) -> XMLTreeNode? {
        guard let ptr = rawNodePtr, findAttribute(named: name, on: ptr) != nil else { return nil }
        return XMLTreeNode(attachedAttributeName: name, element: self)
    }

    func addAttribute(_ attribute: XMLTreeNode) {
        guard let ptr = rawNodePtr, attribute.isAttributeNode, let attrName = attribute.attributeNameStorage else { return }
        let value = attribute.stringValue ?? ""
        _ = xmlSetProp(ptr, attrName, value)
        attribute.attributeOwnerElement = self
        attribute.detachedAttributeValue = nil
    }

    func removeAttribute(forName name: String) {
        guard let ptr = rawNodePtr else { return }
        _ = xmlUnsetProp(ptr, name)
    }

    func elements(forName name: String) -> [XMLTreeElement] {
        guard let ptr = rawNodePtr, let currentStorage = storage else { return [] }
        var result: [XMLTreeElement] = []
        var child = ptr.pointee.children
        while let current = child {
            if current.pointee.type == XML_ELEMENT_NODE,
               let rawName = current.pointee.name,
               String(cString: rawName) == name {
                result.append(currentStorage.wrapElement(current))
            }
            child = current.pointee.next
        }
        return result
    }

    func addChild(_ child: XMLTreeNode) {
        guard let parentPtr = rawNodePtr, let childPtr = prepareForInsertion(child) else { return }
        _ = xmlAddChild(parentPtr, childPtr)
    }

    func insertChild(_ child: XMLTreeNode, at index: Int) {
        guard let parentPtr = rawNodePtr, let childPtr = prepareForInsertion(child) else { return }
        if index <= 0 {
            if let first = parentPtr.pointee.children {
                _ = xmlAddPrevSibling(first, childPtr)
            } else {
                _ = xmlAddChild(parentPtr, childPtr)
            }
            return
        }
        var current = parentPtr.pointee.children
        var i = 0
        while let node = current, i < index {
            current = node.pointee.next
            i += 1
        }
        if let target = current {
            _ = xmlAddPrevSibling(target, childPtr)
        } else {
            _ = xmlAddChild(parentPtr, childPtr)
        }
    }

    func removeChild(at index: Int) {
        guard let parentPtr = rawNodePtr, let currentStorage = storage, index >= 0 else { return }
        var current = parentPtr.pointee.children
        var i = 0
        while let node = current, i < index {
            current = node.pointee.next
            i += 1
        }
        guard let target = current else { return }
        if currentStorage.hasCachedWrappers(inSubtreeRootedAt: target) {
            _ = currentStorage.detachSubtree(rootedAt: target)
        } else {
            xmlUnlinkNode(target)
            xmlFreeNode(target)
        }
    }

    func replaceChild(at index: Int, with node: XMLTreeNode) {
        guard let parentPtr = rawNodePtr, let currentStorage = storage, index >= 0 else { return }
        var current = parentPtr.pointee.children
        var i = 0
        while let candidate = current, i < index {
            current = candidate.pointee.next
            i += 1
        }
        guard let oldPtr = current, let newPtr = prepareForInsertion(node) else { return }
        if currentStorage.hasCachedWrappers(inSubtreeRootedAt: oldPtr) {
            // Migrate cached wrappers of `oldPtr` to a detached owner before unlinking via `xmlReplaceNode`.
            let migrated = currentStorage.removeCachedSubtree(rootedAt: oldPtr)
            _ = xmlReplaceNode(oldPtr, newPtr)
            let detached = XMLDetachedStorage(rootNodePtr: oldPtr, backingDoc: currentStorage.docStorage)
            for wrapper in migrated {
                if let ptr = wrapper.rawNodePtr {
                    detached.registerMigrated(wrapper, for: ptr)
                }
            }
        } else {
            _ = xmlReplaceNode(oldPtr, newPtr)
            xmlFreeNode(oldPtr)
        }
    }

    /// Ensures `child` is unlinked from any previous parent and adopts its ownership into `self.storage`.
    private func prepareForInsertion(_ child: XMLTreeNode) -> xmlNodePtr? {
        guard let targetStorage = storage, let childPtr = child.rawNodePtr else { return nil }
        if childPtr.pointee.parent != nil {
            child.detach()
        }
        guard let updatedPtr = child.rawNodePtr else { return nil }
        if let detached = child.storage as? XMLDetachedStorage {
            return targetStorage.adoptDetached(detached, rootPtr: updatedPtr)
        }
        return updatedPtr
    }
}
