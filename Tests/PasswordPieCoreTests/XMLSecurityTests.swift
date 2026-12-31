import CryptoKit
import libxml2
import XCTest
@testable import PasswordPieCore

final class XMLSecurityTests: XCTestCase {
    // MARK: - XXE & DOCTYPE Rejection

    func testXXEDoctypePayloadIsRejectedByXMLTreeAndKDBX() throws {
        let xxe = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE KeePassFile [
          <!ENTITY xxe SYSTEM "file:///etc/passwd">
        ]>
        <KeePassFile>
          <Meta><DatabaseName>&xxe;</DatabaseName></Meta>
          <Root><Group><UUID>\(base64UUID(UUID()))</UUID><Name>Root</Name></Group></Root>
        </KeePassFile>
        """
        XCTAssertThrowsError(try XMLTreeDocument(xmlString: xxe)) { error in
            XCTAssertEqual(error as? XMLTreeError, .doctypeNotAllowed)
        }
        XCTAssertThrowsError(try parseKDBXDocument(Data(xxe.utf8))) { error in
            guard case KDBXError.xml(let message) = error else {
                return XCTFail("Expected KDBXError.xml, got \(error)")
            }
            XCTAssertFalse(message.isEmpty)
        }

        // End-to-end inside an encrypted KDBX container (both strict and recovering paths must reject it).
        let streamKey = Data(repeating: 0x42, count: 64)
        let kdbx = try KDBX.testingDatabase(rawXML: Data(xxe.utf8), streamKey: streamKey, password: "pw")
        XCTAssertThrowsError(try KDBX.load(data: kdbx, password: "pw")) { error in
            guard case KDBXError.xml = error else {
                return XCTFail("Expected KDBXError.xml, got \(error)")
            }
        }
        XCTAssertThrowsError(try KDBX.loadRecovering(data: kdbx, password: "pw")) { error in
            guard case KDBXError.xml = error else {
                return XCTFail("Expected KDBXError.xml, got \(error)")
            }
        }
    }

    func testXXEInKeyFileIsNotParsedAsXMLAndDoesNotExpandEntities() throws {
        let xxeKeyFile = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE KeyFile [
          <!ENTITY xxe SYSTEM "file:///etc/passwd">
        ]>
        <KeyFile>
          <Meta><Version>1.00</Version></Meta>
          <Key><Data>&xxe;</Data></Key>
        </KeyFile>
        """.utf8)
        // Rejected by XMLTreeDocument -> KeyFile treats it as opaque non-XML bytes (SHA-256 of raw file), never disclosing /etc/passwd.
        let key = try KeyFile.key(from: xxeKeyFile)
        XCTAssertEqual(key, Data(SHA256.hash(data: xxeKeyFile)))
    }

    func testExternalDTDNetworkPayloadIsRejected() {
        let externalDTD = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE KeePassFile SYSTEM "http://127.0.0.1:1/evil.dtd">
        <KeePassFile><Meta/><Root/></KeePassFile>
        """
        XCTAssertThrowsError(try XMLTreeDocument(xmlString: externalDTD)) { error in
            XCTAssertEqual(error as? XMLTreeError, .doctypeNotAllowed)
        }
    }

    // MARK: - Billion Laughs Entity Expansion Protection

    func testBillionLaughsIsRejectedWithoutMemoryBlowup() {
        let billionLaughs = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE lolz [
          <!ENTITY lol "lol">
          <!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
          <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">
          <!ENTITY lol4 "&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;">
          <!ENTITY lol5 "&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;&lol4;">
          <!ENTITY lol6 "&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;&lol5;">
          <!ENTITY lol7 "&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;&lol6;">
          <!ENTITY lol8 "&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;&lol7;">
          <!ENTITY lol9 "&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;&lol8;">
        ]>
        <lolz>&lol9;</lolz>
        """
        let start = Date()
        XCTAssertThrowsError(try XMLTreeDocument(xmlString: billionLaughs))
        XCTAssertThrowsError(try parseKDBXDocument(Data(billionLaughs.utf8))) { error in
            guard case KDBXError.xml = error else {
                return XCTFail("Expected KDBXError.xml, got \(error)")
            }
        }
        // Must reject almost instantaneously without expanding entities.
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
    }

    // MARK: - Standard XML Entities & Round-Trip Fidelity

    func testStandardXMLEntitiesDecodeAndRoundTripIdentically() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Root attr="a&amp;b&lt;c&gt;&quot;d&quot;&apos;e&apos;">
          <Value>&amp;&lt;&gt;&quot;&apos;&#13;&#x0D;\n</Value>
          <Mixed>Tom &amp; Jerry &lt;3 &quot;cheese&quot; &apos;now&apos;&#13;\nline 2&#x0D;\n</Mixed>
        </Root>
        """
        let doc = try XMLTreeDocument(xmlString: xml)
        let root = try XCTUnwrap(doc.rootElement())
        XCTAssertEqual(root.attribute(forName: "attr")?.stringValue, "a&b<c>\"d\"'e'")

        let value = try XCTUnwrap(direct(root, "Value").first)
        XCTAssertEqual(value.stringValue, "&<>\"'\r\r\n")

        let mixed = try XCTUnwrap(direct(root, "Mixed").first)
        XCTAssertEqual(mixed.stringValue, "Tom & Jerry <3 \"cheese\" 'now'\r\nline 2\r\n")

        // Round-trip through xmlData() + escapingCarriageReturns() and re-parse.
        let serialized = escapingCarriageReturns(doc.xmlData())
        let reparsed = try XMLTreeDocument(data: serialized)
        let reparsedRoot = try XCTUnwrap(reparsed.rootElement())
        XCTAssertEqual(reparsedRoot.attribute(forName: "attr")?.stringValue, "a&b<c>\"d\"'e'")
        XCTAssertEqual(direct(reparsedRoot, "Value").first?.stringValue, "&<>\"'\r\r\n")
        XCTAssertEqual(direct(reparsedRoot, "Mixed").first?.stringValue, "Tom & Jerry <3 \"cheese\" 'now'\r\nline 2\r\n")
    }

    func testFidelityPreservesOrderAttributesCommentsWhitespaceCDATAAndEmptyTags() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <KeePassFile>
          <!-- keep comment -->
          <Meta first="1" second="2" third="3">
            <Empty/>
            <Notes><![CDATA[raw <tag> & text]]></Notes>
          </Meta>
        </KeePassFile>
        """
        let doc = try XMLTreeDocument(xmlString: xml)
        let root = try XCTUnwrap(doc.rootElement())
        let meta = try XCTUnwrap(direct(root, "Meta").first)
        XCTAssertEqual((meta.attributes ?? []).compactMap(\.name), ["first", "second", "third"])
        XCTAssertEqual((meta.attributes ?? []).compactMap(\.stringValue), ["1", "2", "3"])

        let comment = (root.children ?? []).first { $0.kind == .comment }
        XCTAssertEqual(comment?.stringValue, " keep comment ")

        let notes = try XCTUnwrap(direct(meta, "Notes").first)
        XCTAssertEqual(notes.stringValue, "raw <tag> & text")
        XCTAssertEqual(notes.children?.first?.kind, .text)

        let serialized = String(decoding: doc.xmlData(), as: UTF8.self)
        XCTAssertTrue(serialized.contains("<!-- keep comment -->"))
        XCTAssertTrue(serialized.contains("first=\"1\" second=\"2\" third=\"3\""))
        XCTAssertTrue(serialized.contains("<![CDATA[raw <tag> & text]]>"))
        XCTAssertTrue(serialized.contains("<Empty/>"))
    }

    // MARK: - ObjectIdentifier Identity & isolatedCopy Independence

    func testObjectIdentifierStabilityAcrossRepeatedLookupsAndSameDocMove() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <KeePassFile>
          <Root>
            <Group>
              <Name>A</Name>
              <Entry><UUID>AQEBAQEBAQEBAQEBAQEBAQ==</UUID></Entry>
            </Group>
            <Group>
              <Name>B</Name>
            </Group>
          </Root>
        </KeePassFile>
        """
        let doc = try XMLTreeDocument(xmlString: xml)

        // Repeated root lookups without holding an intermediate variable keep identical ObjectIdentifier.
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(doc.rootElement())), ObjectIdentifier(try XCTUnwrap(doc.rootElement())))

        let root = try XCTUnwrap(doc.rootElement())
        let groups1 = direct(try XCTUnwrap(direct(root, "Root").first), "Group")
        let groups2 = direct(try XCTUnwrap(direct(root, "Root").first), "Group")
        XCTAssertEqual(groups1.count, 2)
        XCTAssertTrue(groups1[0] === groups2[0])
        XCTAssertEqual(ObjectIdentifier(groups1[0]), ObjectIdentifier(groups2[0]))

        let entry = try XCTUnwrap(direct(groups1[0], "Entry").first)
        let entryID = ObjectIdentifier(entry)
        XCTAssertTrue(entry.parent === groups1[0])

        // XPath returns the exact same wrapper instance too.
        let xpathEntry = try XCTUnwrap(doc.nodes(forXPath: "//Entry").first as? XMLTreeElement)
        XCTAssertTrue(xpathEntry === entry)
        XCTAssertEqual(ObjectIdentifier(xpathEntry), entryID)

        // Moving within the same document preserves identity.
        entry.detach()
        groups1[1].addChild(entry)
        let movedEntry = try XCTUnwrap(direct(groups1[1], "Entry").first)
        XCTAssertTrue(movedEntry === entry)
        XCTAssertEqual(ObjectIdentifier(movedEntry), entryID)
        XCTAssertTrue(movedEntry.parent === groups1[1])
    }

    func testIsolatedCopyIsCompletelyIndependentAndDetachedNodesOutliveDocument() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <KeePassFile>
          <Meta><DatabaseName>Original</DatabaseName></Meta>
          <Root><Group><UUID>\(base64UUID(UUID()))</UUID><Name>Root</Name></Group></Root>
        </KeePassFile>
        """
        let original = try XMLTreeDocument(xmlString: xml)
        let originalRoot = try XCTUnwrap(original.rootElement())
        let originalName = try XCTUnwrap(direct(try XCTUnwrap(direct(originalRoot, "Meta").first), "DatabaseName").first)

        let copied = try original.copyDocument()
        let copiedRoot = try XCTUnwrap(copied.rootElement())
        let copiedName = try XCTUnwrap(direct(try XCTUnwrap(direct(copiedRoot, "Meta").first), "DatabaseName").first)

        // Distinct object identities.
        XCTAssertNotEqual(ObjectIdentifier(originalRoot), ObjectIdentifier(copiedRoot))
        XCTAssertNotEqual(ObjectIdentifier(originalName), ObjectIdentifier(copiedName))

        // Mutating copy does not affect original.
        copiedName.stringValue = "Modified & <Changed>"
        let extra = XMLTreeElement(name: "Extra")
        extra.stringValue = "Added"
        copiedRoot.addChild(extra)

        XCTAssertEqual(originalName.stringValue, "Original")
        XCTAssertEqual(copiedName.stringValue, "Modified & <Changed>")
        XCTAssertTrue(direct(originalRoot, "Extra").isEmpty)
        XCTAssertEqual(direct(copiedRoot, "Extra").first?.stringValue, "Added")

        // A detached element and a copied element both remain valid after their source document is released.
        let (detachedSurvivor, copiedSurvivor): (XMLTreeElement, XMLTreeElement) = try {
            let ephemeral = try XMLTreeDocument(xmlString: xml)
            let meta = try XCTUnwrap(ephemeral.rootElement().flatMap { direct($0, "Meta").first })
            let cloned = try XCTUnwrap(meta.copy())
            meta.detach()
            return (meta, cloned)
        }()
        XCTAssertEqual(direct(detachedSurvivor, "DatabaseName").first?.stringValue, "Original")
        XCTAssertEqual(direct(copiedSurvivor, "DatabaseName").first?.stringValue, "Original")
    }

    // MARK: - Round 1 Review Regressions

    func testEmbeddedNulInProtectedValueRoundTripsThroughKDBXAndCopies() throws {
        let secret = "p\u{0}w"
        var vault = Vault(name: "NulTest")
        vault.entries = [
            VaultEntry(
                fields: [
                    VaultField(key: "Title", value: "EmbeddedNul", protected: false),
                    VaultField(key: "UserName", value: "ada", protected: false),
                    VaultField(key: "Password", value: secret, protected: true),
                    VaultField(key: "URL", value: "https://example.com", protected: false),
                    VaultField(key: "Notes", value: "", protected: false)
                ]
            )
        ]
        let saved = try KDBX.save(vault: &vault, password: "master-password")
        let loaded = try KDBX.load(data: saved, password: "master-password")
        XCTAssertEqual(loaded.entries.first?.password, secret)

        // Isolated copy and element copy (used by save and history) must retain embedded NULs.
        let preserve = try XCTUnwrap(loaded.preserve)
        let copiedPreserve = try preserve.isolatedCopy()
        let copiedEntry = try XCTUnwrap(
            copiedPreserve.document.rootElement()
                .flatMap { direct($0, "Root").first }
                .flatMap { direct($0, "Group").first }
                .flatMap { direct($0, "Entry").first }
                .flatMap { $0.copy() }
        )
        let copiedPassword = direct(copiedEntry, "String")
            .first { direct($0, "Key").first?.stringValue == "Password" }
            .flatMap { direct($0, "Value").first }
        XCTAssertEqual(copiedPassword?.stringValue, secret)

        var reloaded = loaded
        let resaved = try KDBX.save(vault: &reloaded, password: "master-password")
        let final = try KDBX.load(data: resaved, password: "master-password")
        XCTAssertEqual(final.entries.first?.password, secret)
    }

    func testInvalidXPathAndEmbeddedNulXPathThrowWithoutCrash() throws {
        let doc = try XMLTreeDocument(xmlString: "<Root><Entry/></Root>")
        XCTAssertThrowsError(try doc.nodes(forXPath: "///invalid[[[")) { error in
            XCTAssertEqual(error as? XMLTreeError, .invalidXPath("///invalid[[["))
        }
        XCTAssertThrowsError(try doc.nodes(forXPath: "//Entry\0ignored")) { error in
            XCTAssertEqual(error as? XMLTreeError, .invalidXPath("//Entry\0ignored"))
        }
        XCTAssertTrue(try doc.nodes(forXPath: "//namespace::*").isEmpty)
        XCTAssertTrue(try doc.nodes(forXPath: "/").isEmpty)
    }

    func testTextNodeCoalescingInvalidatesMergedWrapperSafely() throws {
        let appendTargetDoc = try XMLTreeDocument(xmlString: "<Root>a</Root>")
        let appendTarget = try XCTUnwrap(appendTargetDoc.rootElement())
        let donorDoc1 = try XMLTreeDocument(xmlString: "<Donor>b</Donor>")
        let donorText1 = try XCTUnwrap(donorDoc1.rootElement()?.children?.first)
        donorText1.detach()
        appendTarget.addChild(donorText1)
        XCTAssertEqual(appendTarget.stringValue, "ab")
        XCTAssertNil(donorText1.stringValue)

        let insertTargetDoc = try XMLTreeDocument(xmlString: "<Root>z</Root>")
        let insertTarget = try XCTUnwrap(insertTargetDoc.rootElement())
        let donorDoc2 = try XMLTreeDocument(xmlString: "<Donor>x</Donor>")
        let donorText2 = try XCTUnwrap(donorDoc2.rootElement()?.children?.first)
        donorText2.detach()
        insertTarget.insertChild(donorText2, at: 0)
        XCTAssertEqual(insertTarget.stringValue, "xz")
        XCTAssertNil(donorText2.stringValue)

        // Coalescing when an exact-text override (embedded NUL) is involved preserves every byte.
        let nulTarget = XMLTreeElement(name: "Root")
        nulTarget.stringValue = "a\u{0}b"
        let nulDonor = XMLTreeElement(name: "Donor")
        nulDonor.stringValue = "c\u{0}d"
        let nulText = try XCTUnwrap(nulDonor.children?.first)
        nulText.detach()
        nulTarget.addChild(nulText)
        XCTAssertEqual(nulTarget.stringValue, "a\u{0}bc\u{0}d")
        XCTAssertNil(nulText.stringValue)
    }

    func testCyclePreventionAndSelfReplaceAreNoOps() throws {
        let root = XMLTreeElement(name: "Root")
        let child = XMLTreeElement(name: "Child")
        let grandchild = XMLTreeElement(name: "Grandchild")
        child.addChild(grandchild)
        root.addChild(child)

        root.addChild(root)
        grandchild.addChild(root)
        child.insertChild(root, at: 0)
        root.replaceChild(at: 0, with: child)
        root.replaceChild(at: 0, with: root)

        XCTAssertEqual(root.children?.count, 1)
        XCTAssertTrue(root.children?.first === child)
        XCTAssertEqual(child.children?.count, 1)
        XCTAssertTrue(child.children?.first === grandchild)

        let doc = try XMLTreeDocument(xmlString: "<Root><Child><Leaf/></Child></Root>")
        let docRoot = try XCTUnwrap(doc.rootElement())
        let docChild = try XCTUnwrap(direct(docRoot, "Child").first)
        let docLeaf = try XCTUnwrap(direct(docChild, "Leaf").first)
        docRoot.addChild(docRoot)
        docLeaf.addChild(docRoot)
        docRoot.replaceChild(at: 0, with: docChild)
        docRoot.replaceChild(at: 0, with: docRoot)
        XCTAssertEqual(direct(docRoot, "Child").count, 1)
        XCTAssertEqual(direct(docChild, "Leaf").count, 1)
    }

    func testQualifiedElementNamesRemainDistinctAndOpaque() throws {
        let groupID = base64UUID(UUID())
        let entryID = base64UUID(UUID())
        let streamKey = Data(repeating: 0x33, count: 64)
        let parts = sha512SplitKey(protectedStreamKey: streamKey)
        var encryptStream = ChaCha20(key: parts.key, nonce: parts.nonce, counter: 0)
        let realPasswordCipher = encryptStream.xor(Data("real-pass".utf8)).base64EncodedString()

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <KeePassFile xmlns:ext="urn:addon">
          <Meta><DatabaseName>NS</DatabaseName></Meta>
          <Root>
            <Group>
              <UUID>\(groupID)</UUID>
              <Name>Root</Name>
              <ext:Entry>
                <UUID>\(base64UUID(UUID()))</UUID>
                <String><Key>Title</Key><Value>Fake</Value></String>
              </ext:Entry>
              <Entry>
                <UUID>\(entryID)</UUID>
                <ext:Value Protected="True">not-base64-must-stay-opaque</ext:Value>
                <String><Key>Title</Key><Value>Real</Value></String>
                <String><Key>Password</Key><Value Protected="True">\(realPasswordCipher)</Value></String>
              </Entry>
            </Group>
          </Root>
        </KeePassFile>
        """
        let kdbx = try KDBX.testingDatabase(rawXML: Data(xml.utf8), streamKey: streamKey, password: "pw")
        let loaded = try KDBX.load(data: kdbx, password: "pw")
        XCTAssertEqual(loaded.entries.map(\.title), ["Real"])
        XCTAssertEqual(loaded.entries.first?.password, "real-pass")

        let doc = try XMLTreeDocument(xmlString: xml)
        let group = try XCTUnwrap(doc.rootElement().flatMap { direct($0, "Root").first }.flatMap { direct($0, "Group").first })
        XCTAssertEqual(group.elements(forName: "Entry").count, 1)
        XCTAssertEqual(group.elements(forName: "ext:Entry").count, 1)
        XCTAssertEqual(group.elements(forName: "ext:Entry").first?.name, "ext:Entry")
    }

    func testGlobalExternalEntityLoaderRemainsUntouchedForHostLibxml2() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pp-xml-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("sample.xml")
        try Data("<Sample><Ok>1</Ok></Sample>".utf8).write(to: fileURL)

        let before = xmlReadFile(fileURL.path, nil, 0)
        XCTAssertNotNil(before)
        if let before { xmlFreeDoc(before) }

        let parameterEntity = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE KeePassFile [
          <!ENTITY % pe SYSTEM "file:///etc/passwd">
          %pe;
        ]>
        <KeePassFile><Meta/><Root/></KeePassFile>
        """
        XCTAssertThrowsError(try XMLTreeDocument(xmlString: parameterEntity)) { error in
            XCTAssertEqual(error as? XMLTreeError, .doctypeNotAllowed)
        }
        let xxe = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE KeePassFile [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <KeePassFile><Meta><DatabaseName>&xxe;</DatabaseName></Meta><Root/></KeePassFile>
        """
        XCTAssertThrowsError(try XMLTreeDocument(xmlString: xxe)) { error in
            XCTAssertEqual(error as? XMLTreeError, .doctypeNotAllowed)
        }
        let valid = try XMLTreeDocument(xmlString: "<KeePassFile><Meta/></KeePassFile>")
        XCTAssertEqual(try valid.xmlDataChecked(), valid.xmlData())

        let after = xmlReadFile(fileURL.path, nil, 0)
        XCTAssertNotNil(after, "XMLTreeDocument must not disable libxml2's global entity loader for host callers")
        if let after { xmlFreeDoc(after) }
    }

    func testUnchangedWhitespaceOnlyFieldsAndTagsDoNotCreateHistory() throws {
        let groupID = base64UUID(UUID())
        let entryID = base64UUID(UUID())
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <KeePassFile>
          <Meta><DatabaseName>WS</DatabaseName></Meta>
          <Root>
            <Group>
              <UUID>\(groupID)</UUID>
              <Name>Root</Name>
              <Entry>
                <UUID>\(entryID)</UUID>
                <Tags>   </Tags>
                <String><Key>Title</Key><Value>Spaces</Value></String>
                <String><Key>Notes</Key><Value>   </Value></String>
              </Entry>
            </Group>
          </Root>
        </KeePassFile>
        """
        let kdbx = try KDBX.testingDatabase(rawXML: Data(xml.utf8), streamKey: Data(repeating: 0x55, count: 64), password: "pw")
        var loaded = try KDBX.load(data: kdbx, password: "pw")
        XCTAssertEqual(loaded.entries.first?.notes, "")
        XCTAssertEqual(loaded.entries.first?.tags, "")

        let resaved = try KDBX.save(vault: &loaded, password: "pw")
        let reopened = try KDBX.load(data: resaved, password: "pw")
        let entry = try XCTUnwrap(reopened.entries.first)
        XCTAssertEqual(reopened.preserve?.versions(of: entry.id).count, 0)
        XCTAssertEqual(entry.notes, "")
        XCTAssertEqual(entry.tags, "")
    }

    func testNamespacedAttributesAndReparenting() throws {
        let doc = try XMLTreeDocument(xmlString: "<Root xmlns:ext=\"urn:ext\" ext:foo=\"bar\" plain=\"1\"/>")
        let root = try XCTUnwrap(doc.rootElement())
        let xpathAttr = try XCTUnwrap(doc.nodes(forXPath: "//@ext:foo").first)
        XCTAssertEqual(xpathAttr.name, "ext:foo")
        XCTAssertEqual(xpathAttr.stringValue, "bar")

        let other = XMLTreeElement(name: "Other")
        other.addAttribute(xpathAttr)
        XCTAssertNil(root.attribute(forName: "ext:foo"))
        XCTAssertEqual(other.attribute(forName: "ext:foo")?.stringValue, "bar")

        let doc2 = try XMLTreeDocument(xmlString: "<Root xmlns:ext=\"urn:ext\"><Item ext:k=\"v\" ext:m=\"w\"/></Root>")
        let item = try XCTUnwrap(doc2.rootElement().flatMap { direct($0, "Item").first })
        item.removeAttribute(forName: "ext:k")
        XCTAssertNil(item.attribute(forName: "ext:k"))
        let mAttr = try XCTUnwrap(item.attribute(forName: "ext:m"))
        mAttr.detach()
        XCTAssertNil(item.attribute(forName: "ext:m"))
        XCTAssertEqual(mAttr.stringValue, "w")
        XCTAssertFalse(doc2.xmlString.contains("ext:k="))
        XCTAssertFalse(doc2.xmlString.contains("ext:m="))
    }

    func testAttachedAttributeRetainsOwnerWrapperOnDetachedCopy() throws {
        let doc = try XMLTreeDocument(xmlString: "<Root><Value Protected=\"True\">secret</Value></Root>")
        let copied = try XCTUnwrap(doc.rootElement()?.copy())
        let detachedAttr: XMLTreeNode = try {
            let value = try XCTUnwrap(direct(copied, "Value").first)
            return try XCTUnwrap(value.attribute(forName: "Protected"))
        }()
        XCTAssertEqual(detachedAttr.stringValue, "True")
    }
}
