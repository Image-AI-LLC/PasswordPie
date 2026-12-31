import CryptoKit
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
}
