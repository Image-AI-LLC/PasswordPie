import Foundation
import libxml2

/// Errors thrown when parsing, validating, copying, or querying an XML document.
enum XMLTreeError: Error, LocalizedError, Equatable {
    case parseFailed(String)
    case doctypeNotAllowed
    case copyFailed
    case saveFailed
    case invalidXPath(String)

    var errorDescription: String? {
        switch self {
        case .parseFailed(let reason):
            return reason
        case .doctypeNotAllowed:
            return "XML DOCTYPE declarations are not allowed."
        case .copyFailed:
            return "Could not copy the XML document."
        case .saveFailed:
            return "Could not serialize the XML document."
        case .invalidXPath(let expression):
            return "Invalid XPath expression: \(expression)"
        }
    }
}

/// One-time thread-safe libxml2 initialization without altering the host process's global external entity loader.
private let initializeLibXMLOnce: Void = {
    xmlInitParser()
}()

/// Collects structured parser errors and DOCTYPE detection for a single parse invocation.
private final class XMLParseErrorCollector {
    var messages: [String] = []
    var sawDoctype = false
}

private func xmlTreeStructuredErrorCallback(_ userData: UnsafeMutableRawPointer?, _ error: xmlErrorPtr?) {
    guard let userData, let error, let rawMessage = error.pointee.message else { return }
    let message = String(cString: rawMessage).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { return }
    let collector = Unmanaged<XMLParseErrorCollector>.fromOpaque(userData).takeUnretainedValue()
    collector.messages.append(message)
}

private func xmlTreeIgnoreStructuredErrorCallback(_ userData: UnsafeMutableRawPointer?, _ error: xmlErrorPtr?) {}

private func xmlTreeRejectDoctypeCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ name: UnsafePointer<xmlChar>?,
    _ externalID: UnsafePointer<xmlChar>?,
    _ systemID: UnsafePointer<xmlChar>?
) {
    guard let ctx else { return }
    let ctxt = ctx.assumingMemoryBound(to: xmlParserCtxt.self)
    if let statePtr = ctxt.pointee._private {
        let state = Unmanaged<XMLParseErrorCollector>.fromOpaque(statePtr).takeUnretainedValue()
        state.sawDoctype = true
    }
    xmlStopParser(ctxt)
}

private func xmlTreeNullEntityLoaderCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ publicID: UnsafePointer<xmlChar>?,
    _ systemID: UnsafePointer<xmlChar>?
) -> xmlParserInputPtr? {
    nil
}

private func xmlTreeNullParameterEntityCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ name: UnsafePointer<xmlChar>?
) -> xmlEntityPtr? {
    nil
}

private func xmlTreeIgnoreEntityDeclCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ name: UnsafePointer<xmlChar>?,
    _ type: Int32,
    _ publicID: UnsafePointer<xmlChar>?,
    _ systemID: UnsafePointer<xmlChar>?,
    _ content: UnsafeMutablePointer<xmlChar>?
) {}

private func xmlTreeIgnoreUnparsedEntityDeclCallback(
    _ ctx: UnsafeMutableRawPointer?,
    _ name: UnsafePointer<xmlChar>?,
    _ publicID: UnsafePointer<xmlChar>?,
    _ systemID: UnsafePointer<xmlChar>?,
    _ notationName: UnsafePointer<xmlChar>?
) {}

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
    func removeCachedSubtree(rootedAt ptr: xmlNodePtr) -> ([XMLTreeNode], [UnsafeMutableRawPointer: String])
    func evictCachedNode(for ptr: xmlNodePtr)
    func hasCachedWrappers(inSubtreeRootedAt ptr: xmlNodePtr) -> Bool
    func exactText(for ptr: xmlNodePtr) -> String?
    func setExactText(_ text: String?, for ptr: xmlNodePtr)
    func hasExactTextOverrides(inSubtreeRootedAt ptr: xmlNodePtr) -> Bool
    func snapshotExactTextOverrides(inSubtreeRootedAt ptr: xmlNodePtr) -> [UnsafeMutableRawPointer: String]
}

/// Owns a live `xmlDocPtr` and maintains the canonical `[xmlNodePtr: XMLTreeNode]` cache for `ObjectIdentifier` stability.
private final class XMLDocStorage: XMLTreeStorage {
    let docPtr: xmlDocPtr?
    private let ownedDoc: xmlDocPtr
    private let lock = NSLock()
    private var weakCache: [UnsafeMutableRawPointer: WeakNodeBox] = [:]
    private var exactTextOverrides: [UnsafeMutableRawPointer: String] = [:]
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

    func evictCachedNode(for ptr: xmlNodePtr) {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        weakCache.removeValue(forKey: key)
        pinPool?.nodes.removeValue(forKey: key)
        exactTextOverrides.removeValue(forKey: key)
    }

    func exactText(for ptr: xmlNodePtr) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return exactTextOverrides[UnsafeMutableRawPointer(ptr)]
    }

    func setExactText(_ text: String?, for ptr: xmlNodePtr) {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        if let text {
            exactTextOverrides[key] = text
        } else {
            exactTextOverrides.removeValue(forKey: key)
        }
    }

    func hasExactTextOverrides(inSubtreeRootedAt ptr: xmlNodePtr) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !exactTextOverrides.isEmpty else { return false }
        return containsExactTextOverride(in: ptr, overrides: exactTextOverrides)
    }

    func snapshotExactTextOverrides(inSubtreeRootedAt ptr: xmlNodePtr) -> [UnsafeMutableRawPointer: String] {
        var snapshot: [UnsafeMutableRawPointer: String] = [:]
        lock.lock()
        defer { lock.unlock() }
        guard !exactTextOverrides.isEmpty else { return snapshot }
        collectExactTextOverrides(in: ptr, from: exactTextOverrides, into: &snapshot)
        return snapshot
    }

    func removeCachedSubtree(rootedAt ptr: xmlNodePtr) -> ([XMLTreeNode], [UnsafeMutableRawPointer: String]) {
        var collected: [XMLTreeNode] = []
        var overrides: [UnsafeMutableRawPointer: String] = [:]
        lock.lock()
        defer { lock.unlock() }
        collectAndRemoveSubtree(ptr, into: &collected, overrides: &overrides)
        return (collected, overrides)
    }

    private func collectAndRemoveSubtree(
        _ ptr: xmlNodePtr,
        into collected: inout [XMLTreeNode],
        overrides: inout [UnsafeMutableRawPointer: String]
    ) {
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache.removeValue(forKey: key)?.value {
            collected.append(existing)
        }
        if let exact = exactTextOverrides.removeValue(forKey: key) {
            overrides[key] = exact
        }
        pinPool?.nodes.removeValue(forKey: key)
        var child = ptr.pointee.children
        while let current = child {
            collectAndRemoveSubtree(current, into: &collected, overrides: &overrides)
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
        if weakCache[key]?.value != nil || exactTextOverrides[key] != nil {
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
        let (migrated, overrides) = removeCachedSubtree(rootedAt: ptr)
        xmlUnlinkNode(ptr)
        rebindExternalNamespaces(in: ptr)
        let detached = XMLDetachedStorage(rootNodePtr: ptr, backingDoc: self)
        for wrapper in migrated {
            if let nodePtr = wrapper.rawNodePtr {
                detached.registerMigrated(wrapper, for: nodePtr)
            }
        }
        for (rawPtr, text) in overrides {
            detached.setExactText(text, for: rawPtr.assumingMemoryBound(to: xmlNode.self))
        }
        return detached
    }

    func adoptDetached(_ detached: XMLDetachedStorage, rootPtr: xmlNodePtr) -> xmlNodePtr {
        let (migrated, overrides) = detached.takeAllState()
        // If the subtree still references strings interned in a DIFFERENT document's dictionary,
        // clone it into this document so `xmlFreeDoc` never frees another document's interned string.
        if let sourceDoc = detached.backingDoc, sourceDoc !== self {
            guard let cloned = xmlDocCopyNode(rootPtr, ownedDoc, 1) else {
                fatalError("libxml2 failed to copy detached node across documents")
            }
            let mapping = mapClonedNode(from: rootPtr, to: cloned, oldOverrides: overrides)
            detached.releaseAndFreeRoot()
            for wrapper in migrated {
                if let oldPtr = wrapper.rawNodePtr, let newPtr = mapping.wrappers[UnsafeMutableRawPointer(oldPtr)] {
                    wrapper.rawNodePtr = newPtr
                    registerMigrated(wrapper, for: newPtr)
                } else {
                    wrapper.rawNodePtr = nil
                    wrapper.storage = nil
                }
            }
            for (newPtr, text) in mapping.exactTextOverrides {
                setExactText(text, for: newPtr)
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
        for (rawPtr, text) in overrides {
            setExactText(text, for: rawPtr.assumingMemoryBound(to: xmlNode.self))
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
    private var exactTextOverrides: [UnsafeMutableRawPointer: String] = [:]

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

    func evictCachedNode(for ptr: xmlNodePtr) {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        weakCache.removeValue(forKey: key)
        exactTextOverrides.removeValue(forKey: key)
    }

    func exactText(for ptr: xmlNodePtr) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return exactTextOverrides[UnsafeMutableRawPointer(ptr)]
    }

    func setExactText(_ text: String?, for ptr: xmlNodePtr) {
        lock.lock()
        defer { lock.unlock() }
        let key = UnsafeMutableRawPointer(ptr)
        if let text {
            exactTextOverrides[key] = text
        } else {
            exactTextOverrides.removeValue(forKey: key)
        }
    }

    func hasExactTextOverrides(inSubtreeRootedAt ptr: xmlNodePtr) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !exactTextOverrides.isEmpty else { return false }
        return containsExactTextOverride(in: ptr, overrides: exactTextOverrides)
    }

    func snapshotExactTextOverrides(inSubtreeRootedAt ptr: xmlNodePtr) -> [UnsafeMutableRawPointer: String] {
        var snapshot: [UnsafeMutableRawPointer: String] = [:]
        lock.lock()
        defer { lock.unlock() }
        guard !exactTextOverrides.isEmpty else { return snapshot }
        collectExactTextOverrides(in: ptr, from: exactTextOverrides, into: &snapshot)
        return snapshot
    }

    func removeCachedSubtree(rootedAt ptr: xmlNodePtr) -> ([XMLTreeNode], [UnsafeMutableRawPointer: String]) {
        var collected: [XMLTreeNode] = []
        var overrides: [UnsafeMutableRawPointer: String] = [:]
        lock.lock()
        defer { lock.unlock() }
        collectAndRemoveSubtree(ptr, into: &collected, overrides: &overrides)
        return (collected, overrides)
    }

    private func collectAndRemoveSubtree(
        _ ptr: xmlNodePtr,
        into collected: inout [XMLTreeNode],
        overrides: inout [UnsafeMutableRawPointer: String]
    ) {
        let key = UnsafeMutableRawPointer(ptr)
        if let existing = weakCache.removeValue(forKey: key)?.value {
            collected.append(existing)
        }
        if let exact = exactTextOverrides.removeValue(forKey: key) {
            overrides[key] = exact
        }
        var child = ptr.pointee.children
        while let current = child {
            collectAndRemoveSubtree(current, into: &collected, overrides: &overrides)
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
        if weakCache[key]?.value != nil || exactTextOverrides[key] != nil {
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

    func takeAllState() -> ([XMLTreeNode], [UnsafeMutableRawPointer: String]) {
        lock.lock()
        defer { lock.unlock() }
        let wrappers = weakCache.values.compactMap(\.value)
        let overrides = exactTextOverrides
        weakCache.removeAll()
        exactTextOverrides.removeAll()
        return (wrappers, overrides)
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
        let (migrated, overrides) = removeCachedSubtree(rootedAt: ptr)
        xmlUnlinkNode(ptr)
        rebindExternalNamespaces(in: ptr)
        let detached = XMLDetachedStorage(rootNodePtr: ptr, backingDoc: backingDoc)
        for wrapper in migrated {
            if let nodePtr = wrapper.rawNodePtr {
                detached.registerMigrated(wrapper, for: nodePtr)
            }
        }
        for (rawPtr, text) in overrides {
            detached.setExactText(text, for: rawPtr.assumingMemoryBound(to: xmlNode.self))
        }
        return detached
    }

    func adoptDetached(_ detached: XMLDetachedStorage, rootPtr: xmlNodePtr) -> xmlNodePtr {
        guard detached !== self else { return rootPtr }
        let (migrated, overrides) = detached.takeAllState()
        if let sourceDoc = detached.backingDoc, sourceDoc !== backingDoc {
            guard let cloned = xmlDocCopyNode(rootPtr, docPtr, 1) else {
                fatalError("libxml2 failed to copy detached node across detached subtrees")
            }
            let mapping = mapClonedNode(from: rootPtr, to: cloned, oldOverrides: overrides)
            detached.releaseAndFreeRoot()
            for wrapper in migrated {
                if let oldPtr = wrapper.rawNodePtr, let newPtr = mapping.wrappers[UnsafeMutableRawPointer(oldPtr)] {
                    wrapper.rawNodePtr = newPtr
                    registerMigrated(wrapper, for: newPtr)
                } else {
                    wrapper.rawNodePtr = nil
                    wrapper.storage = nil
                }
            }
            for (newPtr, text) in mapping.exactTextOverrides {
                setExactText(text, for: newPtr)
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
        for (rawPtr, text) in overrides {
            setExactText(text, for: rawPtr.assumingMemoryBound(to: xmlNode.self))
        }
        return rootPtr
    }
}

private func containsExactTextOverride(in ptr: xmlNodePtr, overrides: [UnsafeMutableRawPointer: String]) -> Bool {
    if overrides[UnsafeMutableRawPointer(ptr)] != nil {
        return true
    }
    var child = ptr.pointee.children
    while let current = child {
        if containsExactTextOverride(in: current, overrides: overrides) {
            return true
        }
        child = current.pointee.next
    }
    return false
}

private func collectExactTextOverrides(
    in ptr: xmlNodePtr,
    from source: [UnsafeMutableRawPointer: String],
    into destination: inout [UnsafeMutableRawPointer: String]
) {
    let key = UnsafeMutableRawPointer(ptr)
    if let exact = source[key] {
        destination[key] = exact
    }
    var child = ptr.pointee.children
    while let current = child {
        collectExactTextOverrides(in: current, from: source, into: &destination)
        child = current.pointee.next
    }
}

private func rebindExternalNamespaces(in root: xmlNodePtr) {
    guard root.pointee.type == XML_ELEMENT_NODE else { return }
    var localDefs = Set<UnsafeMutableRawPointer>()
    var usedPrefixes = Set<String>()
    var nextSyntheticIndex = 1

    func collectDefs(_ node: xmlNodePtr) {
        guard node.pointee.type == XML_ELEMENT_NODE else { return }
        var nsDef = node.pointee.nsDef
        while let current = nsDef {
            localDefs.insert(UnsafeMutableRawPointer(current))
            if let rawPrefix = current.pointee.prefix {
                usedPrefixes.insert(String(cString: rawPrefix))
            }
            nsDef = current.pointee.next
        }
        var child = node.pointee.children
        while let current = child {
            collectDefs(current)
            child = current.pointee.next
        }
    }
    collectDefs(root)

    var rebound: [UnsafeMutableRawPointer: UnsafeMutablePointer<xmlNs>] = [:]
    var rootHasDefault = false
    var rootDef = root.pointee.nsDef
    while let current = rootDef {
        if current.pointee.prefix == nil {
            rootHasDefault = true
            break
        }
        rootDef = current.pointee.next
    }

    func resolve(_ externalNs: UnsafeMutablePointer<xmlNs>?) -> UnsafeMutablePointer<xmlNs>? {
        guard let externalNs else { return nil }
        let key = UnsafeMutableRawPointer(externalNs)
        if localDefs.contains(key) {
            return externalNs
        }
        let prefix = externalNs.pointee.prefix.map { String(cString: $0) }
        if prefix == "xml" {
            return externalNs
        }
        if let existing = rebound[key] {
            return existing
        }
        guard let href = externalNs.pointee.href else { return externalNs }
        let hrefString = String(cString: href)

        // Reuse an identical declaration already present on root.
        var candidate = root.pointee.nsDef
        while let current = candidate {
            let currentPrefix = current.pointee.prefix.map { String(cString: $0) }
            let currentHref = current.pointee.href.map { String(cString: $0) }
            if currentPrefix == prefix && currentHref == hrefString {
                rebound[key] = current
                return current
            }
            candidate = current.pointee.next
        }

        let chosenPrefix: String?
        if let prefix {
            if !usedPrefixes.contains(prefix) {
                chosenPrefix = prefix
                usedPrefixes.insert(prefix)
            } else {
                var fresh = "ns\(nextSyntheticIndex)"
                nextSyntheticIndex += 1
                while usedPrefixes.contains(fresh) {
                    fresh = "ns\(nextSyntheticIndex)"
                    nextSyntheticIndex += 1
                }
                usedPrefixes.insert(fresh)
                chosenPrefix = fresh
            }
        } else if !rootHasDefault {
            chosenPrefix = nil
            rootHasDefault = true
        } else {
            var fresh = "ns\(nextSyntheticIndex)"
            nextSyntheticIndex += 1
            while usedPrefixes.contains(fresh) {
                fresh = "ns\(nextSyntheticIndex)"
                nextSyntheticIndex += 1
            }
            usedPrefixes.insert(fresh)
            chosenPrefix = fresh
        }

        let created: UnsafeMutablePointer<xmlNs>?
        if let chosenPrefix {
            created = xmlNewNs(root, href, chosenPrefix)
        } else {
            created = xmlNewNs(root, href, nil)
        }
        if let created {
            localDefs.insert(UnsafeMutableRawPointer(created))
            rebound[key] = created
            return created
        }
        return externalNs
    }

    func rewrite(_ node: xmlNodePtr) {
        guard node.pointee.type == XML_ELEMENT_NODE else { return }
        if let ns = node.pointee.ns, let replacement = resolve(ns) {
            node.pointee.ns = replacement
        }
        var prop = node.pointee.properties
        while let current = prop {
            if let ns = current.pointee.ns, let replacement = resolve(ns) {
                current.pointee.ns = replacement
            }
            prop = current.pointee.next
        }
        var child = node.pointee.children
        while let current = child {
            rewrite(current)
            child = current.pointee.next
        }
    }
    rewrite(root)
}

private func containsIllegalNulCodeUnit(in rawBuffer: UnsafeRawBufferPointer) -> Bool {
    guard let base = rawBuffer.baseAddress, rawBuffer.count > 0 else { return false }
    let bytes = base.assumingMemoryBound(to: UInt8.self)
    let detected: xmlCharEncoding = rawBuffer.count >= 4
        ? xmlDetectCharEncoding(bytes, 4)
        : XML_CHAR_ENCODING_UTF8
    switch detected {
    case XML_CHAR_ENCODING_ERROR:
        return false
    case XML_CHAR_ENCODING_UTF16LE, XML_CHAR_ENCODING_UTF16BE, XML_CHAR_ENCODING_UCS2:
        if rawBuffer.count % 2 != 0 { return true }
        var i = 0
        while i < rawBuffer.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 { return true }
            i += 2
        }
        return false
    case XML_CHAR_ENCODING_UCS4LE, XML_CHAR_ENCODING_UCS4BE, XML_CHAR_ENCODING_UCS4_2143, XML_CHAR_ENCODING_UCS4_3412:
        if rawBuffer.count % 4 != 0 { return true }
        var i = 0
        while i < rawBuffer.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 0 { return true }
            i += 4
        }
        return false
    default:
        return rawBuffer.contains(0)
    }
}

private func isAncestorOrSelf(_ candidate: xmlNodePtr, of node: xmlNodePtr) -> Bool {
    var current: xmlNodePtr? = node
    while let ptr = current {
        if ptr == candidate {
            return true
        }
        guard let parent = ptr.pointee.parent, parent.pointee.type != XML_DOCUMENT_NODE else {
            break
        }
        current = parent
    }
    return false
}

private struct ClonedSubtreeMapping {
    /// 1-to-1 pointer map safe for remapping live `XMLTreeNode` wrappers without aliasing coalesced text nodes.
    var wrappers: [UnsafeMutableRawPointer: xmlNodePtr] = [:]
    /// Remapped `exactTextOverrides` for the copied tree (merges exact text across any coalesced text-node runs).
    var exactTextOverrides: [(xmlNodePtr, String)] = []
}

private func mapClonedSiblings(
    oldStart: xmlNodePtr?,
    newStart: xmlNodePtr?,
    oldOverrides: [UnsafeMutableRawPointer: String],
    into result: inout ClonedSubtreeMapping
) {
    var oldChild = oldStart
    var newChild = newStart
    while let o = oldChild, let n = newChild {
        if o.pointee.type == XML_TEXT_NODE && n.pointee.type == XML_TEXT_NODE {
            var oldRun: [xmlNodePtr] = []
            var cursor: xmlNodePtr? = o
            while let current = cursor, current.pointee.type == XML_TEXT_NODE {
                oldRun.append(current)
                cursor = current.pointee.next
            }
            if oldRun.count == 1 {
                result.wrappers[UnsafeMutableRawPointer(o)] = n
            }
            if oldRun.contains(where: { oldOverrides[UnsafeMutableRawPointer($0)] != nil }) {
                let merged = oldRun.map { oldOverrides[UnsafeMutableRawPointer($0)] ?? rawNodeContent($0) }.joined()
                result.exactTextOverrides.append((n, merged))
            }
            oldChild = cursor
            newChild = n.pointee.next
        } else {
            result.wrappers[UnsafeMutableRawPointer(o)] = n
            mapClonedSiblings(
                oldStart: o.pointee.children,
                newStart: n.pointee.children,
                oldOverrides: oldOverrides,
                into: &result
            )
            oldChild = o.pointee.next
            newChild = n.pointee.next
        }
    }
}

private func mapClonedNode(
    from oldRoot: xmlNodePtr,
    to newRoot: xmlNodePtr,
    oldOverrides: [UnsafeMutableRawPointer: String]
) -> ClonedSubtreeMapping {
    var result = ClonedSubtreeMapping()
    result.wrappers[UnsafeMutableRawPointer(oldRoot)] = newRoot
    if let exact = oldOverrides[UnsafeMutableRawPointer(oldRoot)] {
        result.exactTextOverrides.append((newRoot, exact))
    }
    mapClonedSiblings(
        oldStart: oldRoot.pointee.children,
        newStart: newRoot.pointee.children,
        oldOverrides: oldOverrides,
        into: &result
    )
    return result
}

private func mapClonedDocument(
    from oldDoc: xmlDocPtr,
    to newDoc: xmlDocPtr,
    oldOverrides: [UnsafeMutableRawPointer: String]
) -> ClonedSubtreeMapping {
    var result = ClonedSubtreeMapping()
    mapClonedSiblings(
        oldStart: oldDoc.pointee.children,
        newStart: newDoc.pointee.children,
        oldOverrides: oldOverrides,
        into: &result
    )
    return result
}

// MARK: - XMLTreeDocument

/// Security-hardened libxml2 XML document wrapper portable across macOS and iOS.
///
/// Security invariants:
/// - Parses strictly with `XML_PARSE_NONET` only (never `NOENT`, `DTDLOAD`, `DTDATTR`, or `HUGE`).
/// - Installs per-context `ctxt->sax` callbacks disabling external entities, parameter entities, and DTD subsets
///   without mutating the host process's global external entity loader.
/// - Rejects any document containing a `<!DOCTYPE>` (both in `internalSubset`/`externalSubset` and `xmlGetIntSubset(doc) != nil`).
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
        ctxt.pointee._private = collectorPtr
        defer { ctxt.pointee._private = nil }
        if let sax = ctxt.pointee.sax {
            sax.pointee.internalSubset = xmlTreeRejectDoctypeCallback
            sax.pointee.externalSubset = xmlTreeRejectDoctypeCallback
            sax.pointee.resolveEntity = xmlTreeNullEntityLoaderCallback
            sax.pointee.getParameterEntity = xmlTreeNullParameterEntityCallback
            sax.pointee.entityDecl = xmlTreeIgnoreEntityDeclCallback
            sax.pointee.unparsedEntityDecl = xmlTreeIgnoreUnparsedEntityDeclCallback
        }
        xmlSetStructuredErrorFunc(collectorPtr, xmlTreeStructuredErrorCallback)
        defer { xmlSetStructuredErrorFunc(previousContext, previousHandler) }

        // Strictly XML_PARSE_NONET ONLY: never NOENT, DTDLOAD, DTDATTR, or HUGE.
        let parseOptions = Int32(XML_PARSE_NONET.rawValue)
        var hasIllegalNul = false
        let parsedDoc: xmlDocPtr? = withExtendedLifetime(collector) {
            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return nil }
                if containsIllegalNulCodeUnit(in: rawBuffer) {
                    hasIllegalNul = true
                    return nil
                }
                return xmlCtxtReadMemory(
                    ctxt,
                    base.assumingMemoryBound(to: CChar.self),
                    Int32(rawBuffer.count),
                    nil,
                    nil,
                    parseOptions
                )
            }
        }

        if hasIllegalNul {
            throw XMLTreeError.parseFailed("Char 0x0 out of allowed range")
        }

        if collector.sawDoctype {
            if let doc = parsedDoc {
                xmlFreeDoc(doc)
            }
            throw XMLTreeError.doctypeNotAllowed
        }

        guard let doc = parsedDoc, ctxt.pointee.wellFormed != 0, ctxt.pointee.nsWellFormed != 0 else {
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

        // Defense-in-depth: reject any DOCTYPE declaration outright (blocks XXE & Billion Laughs DTD payloads).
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
        let copyDoc = XMLTreeDocument(docPtr: copied)
        if let root = xmlDocGetRootElement(docPtr) {
            let overrides = storage.snapshotExactTextOverrides(inSubtreeRootedAt: root)
            if !overrides.isEmpty {
                let mapping = mapClonedDocument(from: docPtr, to: copied, oldOverrides: overrides)
                for (newPtr, text) in mapping.exactTextOverrides {
                    copyDoc.storage.setExactText(text, for: newPtr)
                }
            }
        }
        return copyDoc
    }

    func xmlDataChecked() throws -> Data {
        guard let docPtr = storage.docPtr, let buffer = xmlBufferCreate() else {
            throw XMLTreeError.saveFailed
        }
        if let root = xmlDocGetRootElement(docPtr), storage.hasExactTextOverrides(inSubtreeRootedAt: root) {
            throw XMLTreeError.saveFailed
        }
        defer { xmlBufferFree(buffer) }
        guard let saveCtxt = xmlSaveToBuffer(buffer, "UTF-8", 0) else {
            throw XMLTreeError.saveFailed
        }
        let saved = xmlSaveDoc(saveCtxt, docPtr)
        let closed = xmlSaveClose(saveCtxt)
        guard saved >= 0, closed >= 0 else {
            throw XMLTreeError.saveFailed
        }
        let length = Int(xmlBufferLength(buffer))
        guard length > 0, let content = xmlBufferContent(buffer) else {
            throw XMLTreeError.saveFailed
        }
        return Data(bytes: content, count: length)
    }

    func xmlData() -> Data {
        (try? xmlDataChecked()) ?? Data()
    }

    var xmlString: String {
        String(decoding: xmlData(), as: UTF8.self)
    }

    func nodes(forXPath expression: String) throws -> [XMLTreeNode] {
        guard !expression.utf8.contains(0) else {
            throw XMLTreeError.invalidXPath(expression)
        }
        guard let docPtr = storage.docPtr, let xpathCtx = xmlXPathNewContext(docPtr) else {
            throw XMLTreeError.invalidXPath(expression)
        }
        defer { xmlXPathFreeContext(xpathCtx) }

        if let root = xmlDocGetRootElement(docPtr) {
            var ns = root.pointee.nsDef
            while let current = ns {
                if let prefix = current.pointee.prefix, let href = current.pointee.href {
                    _ = xmlXPathRegisterNs(xpathCtx, prefix, href)
                }
                ns = current.pointee.next
            }
        }

        let previousHandler = __xmlStructuredError().pointee
        let previousContext = __xmlStructuredErrorContext().pointee
        xmlSetStructuredErrorFunc(nil, xmlTreeIgnoreStructuredErrorCallback)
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
            switch ptr.pointee.type {
            case XML_ATTRIBUTE_NODE:
                let attrPtr = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: xmlAttr.self)
                if let parentPtr = attrPtr.pointee.parent, let name = attributeQualifiedName(attrPtr) {
                    let parentElement = storage.wrapElement(parentPtr)
                    found.append(XMLTreeNode(attachedAttributeName: name, element: parentElement))
                }
            case XML_ELEMENT_NODE, XML_TEXT_NODE, XML_CDATA_SECTION_NODE, XML_COMMENT_NODE, XML_PI_NODE:
                found.append(storage.wrapNode(ptr))
            default:
                // Skip unsupported XPath node kinds such as XML_NAMESPACE_DECL (xmlNs) and XML_DOCUMENT_NODE (xmlDoc).
                continue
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
    // Strong while attached so attributes vended from temporary wrappers of copied/detached trees keep their value.
    // Elements do not cache attribute wrappers, so this creates no retain cycle.
    fileprivate var attributeOwnerElement: XMLTreeElement?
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
        case XML_ELEMENT_NODE, XML_ATTRIBUTE_NODE:
            return nodeQualifiedName(ptr)
        case XML_PI_NODE:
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
            if let currentStorage = storage {
                if ptr.pointee.type == XML_TEXT_NODE, let exact = currentStorage.exactText(for: ptr) {
                    return exact
                }
                if ptr.pointee.type == XML_ELEMENT_NODE, currentStorage.hasExactTextOverrides(inSubtreeRootedAt: ptr) {
                    return exactElementStringValue(ptr, in: currentStorage)
                }
            }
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
                if !text.isEmpty {
                    if text.utf8.contains(0), let textNode = xmlNewDocText(ptr.pointee.doc, "") {
                        if let added = xmlAddChild(ptr, textNode) {
                            currentStorage.setExactText(text, for: added)
                        } else {
                            xmlFreeNode(textNode)
                        }
                    } else if let textNode = xmlNewDocText(ptr.pointee.doc, text) {
                        if xmlAddChild(ptr, textNode) == nil {
                            xmlFreeNode(textNode)
                        }
                    }
                }
            } else if ptr.pointee.type == XML_TEXT_NODE, text.utf8.contains(0) {
                xmlNodeSetContent(ptr, "")
                currentStorage.setExactText(text, for: ptr)
            } else {
                currentStorage.setExactText(nil, for: ptr)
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
                unsetAttribute(named: attrName, from: elemPtr)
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
        let saved = xmlSaveTree(saveCtxt, ptr)
        let closed = xmlSaveClose(saveCtxt)
        guard saved >= 0, closed >= 0 else { return "" }
        let length = Int(xmlBufferLength(buffer))
        guard length > 0, let content = xmlBufferContent(buffer) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: content, count: length), as: UTF8.self)
    }
}

private func qualifiedName(localName: UnsafePointer<xmlChar>?, ns: UnsafePointer<xmlNs>?) -> String? {
    guard let localName else { return nil }
    let local = String(cString: localName)
    if let ns, let rawPrefix = ns.pointee.prefix {
        return "\(String(cString: rawPrefix)):\(local)"
    }
    return local
}

private func nodeQualifiedName(_ ptr: xmlNodePtr) -> String? {
    qualifiedName(localName: ptr.pointee.name, ns: ptr.pointee.ns)
}

private func attributeQualifiedName(_ prop: xmlAttrPtr) -> String? {
    qualifiedName(localName: prop.pointee.name, ns: prop.pointee.ns)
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

private func unsetAttribute(named name: String, from elementPtr: xmlNodePtr) {
    guard let prop = findAttribute(named: name, on: elementPtr) else { return }
    if let ns = prop.pointee.ns, let localName = prop.pointee.name {
        _ = xmlUnsetNsProp(elementPtr, ns, localName)
    } else {
        _ = xmlUnsetProp(elementPtr, name)
    }
}

private func rawNodeContent(_ ptr: xmlNodePtr) -> String {
    guard let content = xmlNodeGetContent(ptr) else { return "" }
    defer { xmlFree(content) }
    return String(cString: content)
}

private func exactElementStringValue(_ elementPtr: xmlNodePtr, in storage: any XMLTreeStorage) -> String {
    var result = ""
    var child = elementPtr.pointee.children
    while let current = child {
        switch current.pointee.type {
        case XML_TEXT_NODE:
            result += storage.exactText(for: current) ?? rawNodeContent(current)
        case XML_CDATA_SECTION_NODE:
            result += rawNodeContent(current)
        case XML_ELEMENT_NODE:
            result += exactElementStringValue(current, in: storage)
        default:
            break
        }
        child = current.pointee.next
    }
    return result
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
        rebindExternalNamespaces(in: copied)
        let detached = XMLDetachedStorage(rootNodePtr: copied, backingDoc: nil)
        if let sourceStorage = storage {
            let overrides = sourceStorage.snapshotExactTextOverrides(inSubtreeRootedAt: ptr)
            if !overrides.isEmpty {
                let mapping = mapClonedNode(from: ptr, to: copied, oldOverrides: overrides)
                for (newPtr, text) in mapping.exactTextOverrides {
                    detached.setExactText(text, for: newPtr)
                }
            }
        }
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
        if let previousOwner = attribute.attributeOwnerElement, previousOwner !== self {
            attribute.detach()
        }
        let value = attribute.stringValue ?? ""
        if let prop = findAttribute(named: attrName, on: ptr), let ns = prop.pointee.ns, let localName = prop.pointee.name {
            _ = xmlSetNsProp(ptr, ns, localName, value)
        } else {
            _ = xmlSetProp(ptr, attrName, value)
        }
        attribute.attributeOwnerElement = self
        attribute.detachedAttributeValue = nil
    }

    func removeAttribute(forName name: String) {
        guard let ptr = rawNodePtr else { return }
        unsetAttribute(named: name, from: ptr)
    }

    func elements(forName name: String) -> [XMLTreeElement] {
        guard let ptr = rawNodePtr, let currentStorage = storage else { return [] }
        var result: [XMLTreeElement] = []
        var child = ptr.pointee.children
        while let current = child {
            if current.pointee.type == XML_ELEMENT_NODE,
               nodeQualifiedName(current) == name {
                result.append(currentStorage.wrapElement(current))
            }
            child = current.pointee.next
        }
        return result
    }

    func addChild(_ child: XMLTreeNode) {
        guard let parentPtr = rawNodePtr, let targetStorage = storage,
              let childPtr = prepareForInsertion(child, into: parentPtr, targetStorage: targetStorage) else { return }
        let isText = childPtr.pointee.type == XML_TEXT_NODE
        let childExact = isText ? targetStorage.exactText(for: childPtr) : nil
        let childText = isText ? (childExact ?? rawNodeContent(childPtr)) : nil
        let lastPtr = parentPtr.pointee.last
        let lastExact = (isText && lastPtr?.pointee.type == XML_TEXT_NODE) ? lastPtr.flatMap { targetStorage.exactText(for: $0) } : nil
        let lastText = (isText && lastPtr?.pointee.type == XML_TEXT_NODE) ? lastPtr.map { lastExact ?? rawNodeContent($0) } : nil
        let added = xmlAddChild(parentPtr, childPtr)
        finalizeInsertedChild(
            child,
            childPtr: childPtr,
            returned: added,
            targetStorage: targetStorage,
            mergedOverride: { surviving in
                guard isText, childExact != nil || lastExact != nil,
                      let lastPtr, surviving == lastPtr,
                      let prefix = lastText, let suffix = childText else { return nil }
                return prefix + suffix
            }
        )
    }

    func insertChild(_ child: XMLTreeNode, at index: Int) {
        guard let parentPtr = rawNodePtr, let targetStorage = storage,
              let childPtr = prepareForInsertion(child, into: parentPtr, targetStorage: targetStorage) else { return }
        let target: xmlNodePtr?
        if index <= 0 {
            target = parentPtr.pointee.children
        } else {
            var current = parentPtr.pointee.children
            var i = 0
            while let node = current, i < index {
                current = node.pointee.next
                i += 1
            }
            target = current
        }

        let isText = childPtr.pointee.type == XML_TEXT_NODE
        let childExact = isText ? targetStorage.exactText(for: childPtr) : nil
        let childText = isText ? (childExact ?? rawNodeContent(childPtr)) : nil

        if let target {
            let prevPtr = target.pointee.prev
            let prevExact = (isText && prevPtr?.pointee.type == XML_TEXT_NODE) ? prevPtr.flatMap { targetStorage.exactText(for: $0) } : nil
            let prevText = (isText && prevPtr?.pointee.type == XML_TEXT_NODE) ? prevPtr.map { prevExact ?? rawNodeContent($0) } : nil
            let targetExact = (isText && target.pointee.type == XML_TEXT_NODE) ? targetStorage.exactText(for: target) : nil
            let targetText = (isText && target.pointee.type == XML_TEXT_NODE) ? (targetExact ?? rawNodeContent(target)) : nil
            let added = xmlAddPrevSibling(target, childPtr)
            finalizeInsertedChild(
                child,
                childPtr: childPtr,
                returned: added,
                targetStorage: targetStorage,
                mergedOverride: { surviving in
                    guard isText, let suffix = childText else { return nil }
                    if let prevPtr, surviving == prevPtr, childExact != nil || prevExact != nil, let prefix = prevText {
                        return prefix + suffix
                    }
                    if surviving == target, childExact != nil || targetExact != nil, let right = targetText {
                        return suffix + right
                    }
                    return nil
                }
            )
        } else {
            let lastPtr = parentPtr.pointee.last
            let lastExact = (isText && lastPtr?.pointee.type == XML_TEXT_NODE) ? lastPtr.flatMap { targetStorage.exactText(for: $0) } : nil
            let lastText = (isText && lastPtr?.pointee.type == XML_TEXT_NODE) ? lastPtr.map { lastExact ?? rawNodeContent($0) } : nil
            let added = xmlAddChild(parentPtr, childPtr)
            finalizeInsertedChild(
                child,
                childPtr: childPtr,
                returned: added,
                targetStorage: targetStorage,
                mergedOverride: { surviving in
                    guard isText, childExact != nil || lastExact != nil,
                          let lastPtr, surviving == lastPtr,
                          let prefix = lastText, let suffix = childText else { return nil }
                    return prefix + suffix
                }
            )
        }
    }

    private func finalizeInsertedChild(
        _ child: XMLTreeNode,
        childPtr: xmlNodePtr,
        returned: xmlNodePtr?,
        targetStorage: any XMLTreeStorage,
        mergedOverride: (xmlNodePtr) -> String?
    ) {
        guard let returned else {
            let (migrated, _) = targetStorage.removeCachedSubtree(rootedAt: childPtr)
            if childPtr.pointee.parent == nil {
                xmlFreeNode(childPtr)
            }
            for wrapper in migrated {
                wrapper.rawNodePtr = nil
                wrapper.storage = nil
            }
            child.rawNodePtr = nil
            child.storage = nil
            return
        }
        if returned != childPtr {
            if let merged = mergedOverride(returned) {
                targetStorage.setExactText(merged, for: returned)
            }
            targetStorage.evictCachedNode(for: childPtr)
            child.rawNodePtr = nil
            child.storage = nil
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
        guard let oldPtr = current, let nodePtr = node.rawNodePtr else { return }
        if oldPtr == nodePtr { return }
        if isAncestorOrSelf(nodePtr, of: parentPtr) { return }
        guard let newPtr = prepareForInsertion(node, into: parentPtr, targetStorage: currentStorage) else { return }
        if currentStorage.hasCachedWrappers(inSubtreeRootedAt: oldPtr) {
            // Migrate cached wrappers and exact-text overrides of `oldPtr` to a detached owner before unlinking.
            let (migrated, overrides) = currentStorage.removeCachedSubtree(rootedAt: oldPtr)
            _ = xmlReplaceNode(oldPtr, newPtr)
            rebindExternalNamespaces(in: oldPtr)
            let detached = XMLDetachedStorage(rootNodePtr: oldPtr, backingDoc: currentStorage.docStorage)
            for wrapper in migrated {
                if let ptr = wrapper.rawNodePtr {
                    detached.registerMigrated(wrapper, for: ptr)
                }
            }
            for (rawPtr, text) in overrides {
                detached.setExactText(text, for: rawPtr.assumingMemoryBound(to: xmlNode.self))
            }
        } else {
            _ = xmlReplaceNode(oldPtr, newPtr)
            xmlFreeNode(oldPtr)
        }
    }

    /// Ensures `child` is not `self`/an ancestor, unlinks it from any previous parent, and adopts ownership into `targetStorage`.
    private func prepareForInsertion(
        _ child: XMLTreeNode,
        into parentPtr: xmlNodePtr,
        targetStorage: any XMLTreeStorage
    ) -> xmlNodePtr? {
        guard let childPtr = child.rawNodePtr else { return nil }
        if isAncestorOrSelf(childPtr, of: parentPtr) {
            return nil
        }
        if childPtr.pointee.parent != nil {
            child.detach()
        }
        guard let updatedPtr = child.rawNodePtr else { return nil }
        if let detached = child.storage as? XMLDetachedStorage {
            if let targetDetached = targetStorage as? XMLDetachedStorage, detached === targetDetached {
                return nil
            }
            return targetStorage.adoptDetached(detached, rootPtr: updatedPtr)
        }
        return updatedPtr
    }
}
