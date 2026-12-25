import AppKit
import PasswordPieCore
import XCTest
@testable import PasswordPie

/// What is typed in a card's form reaches the item that is saved (docs/UX.md, "A form for each kind of item").
@MainActor
final class EditorFormTypingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("editor-typing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("test.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("PASSWORDPIE_DB")
        unsetenv("PASSWORDPIE_USAGE")
        try? FileManager.default.removeItem(at: directory)
    }

    private func fields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? [] } + view.subviews.flatMap { fields(in: $0) }
    }

    private func spin(_ seconds: TimeInterval = 0.3) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func textViews(in view: NSView) -> [NSTextView] {
        view.subviews.flatMap { ($0 as? NSTextView).map { [$0] } ?? [] } + view.subviews.flatMap { textViews(in: $0) }
    }

    func testEditorFloatsWithoutHidingItsUpgradeWindow() {
        let window = AppDelegate.makeEditorWindow(session: VaultSession(writes: .inline))
        defer { window.close() }
        XCTAssertEqual(window.level, .floating)
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertEqual(AppDelegate.paywallLevel(overApproval: false, editor: window), .floating)
        XCTAssertEqual(AppDelegate.paywallLevel(overApproval: false, editor: nil), .normal)
        XCTAssertEqual(AppDelegate.paywallLevel(overApproval: true, editor: window), .modalPanel)
    }

    /// An existing note opens with its text, its secrets in place; saving it unchanged loses nothing.
    func testANoteOpensWithItsTextAndSecrets() throws {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        var note = VaultEntry()
        note.title = "Wi-Fi"
        note.notes = "password {S:Secret 1}"
        note.setValue("tall-river-38", for: "Secret 1", protected: true)
        session.entries = [note]
        session.edit(note.id)
        XCTAssertEqual(session.editingCategory, .secureNote)
        let window = AppDelegate.makeEditorWindow(session: session)
        window.makeKeyAndOrderFront(nil)
        spin()
        let text = try XCTUnwrap(textViews(in: window.contentView!).first { $0 is SecretNoteTextView })
        XCTAssertEqual(text.string, "password tall-river-38")
        let (_, spans) = SecretNoteModel.spans(of: try XCTUnwrap(text.textStorage))
        XCTAssertEqual(spans, [NoteSecrets.Span(range: NSRange(location: 9, length: 13), key: "Secret 1")])
        window.close()
    }

    func testWhatIsTypedInACardReachesItsForm() throws {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.newEntry(.creditCard)
        let window = AppDelegate.makeEditorWindow(session: session)
        window.makeKeyAndOrderFront(nil)
        spin()
        let number = try XCTUnwrap(fields(in: window.contentView!).first { $0.placeholderString == "1234 5678 9012 3456" })
        XCTAssertTrue(window.makeFirstResponder(number))
        let editor = try XCTUnwrap(number.currentEditor() as? NSTextView)
        editor.insertText("4242424242424242", replacementRange: editor.selectedRange())
        spin()
        window.makeFirstResponder(nil)
        spin()
        XCTAssertEqual(number.stringValue, "4242 4242 4242 4242", "the number is grouped as it is typed")
        let expires = try XCTUnwrap(fields(in: window.contentView!).first { $0.placeholderString == "MM/YY" })
        XCTAssertTrue(window.makeFirstResponder(expires))
        let expiryEditor = try XCTUnwrap(expires.currentEditor() as? NSTextView)
        expiryEditor.insertText("0829", replacementRange: expiryEditor.selectedRange())
        spin()
        window.makeFirstResponder(nil)
        spin()
        XCTAssertEqual(expires.stringValue, "08/29")
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(window.performKeyEquivalent(with: enter), "Return saves")
        spin(1)
        let saved = try XCTUnwrap(session.entries.first { !$0.value(for: "Card number").isEmpty }, "the card is saved with its number")
        XCTAssertEqual(saved.value(for: "Card number"), "4242424242424242")
        XCTAssertEqual(saved.value(for: "Expires"), "08/29")
        window.close()
    }
}
