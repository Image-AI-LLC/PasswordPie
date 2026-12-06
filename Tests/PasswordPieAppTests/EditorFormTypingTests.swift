import AppKit
import PasswordPieCore
import SwiftUI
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

    func testWhatIsTypedInACardReachesItsForm() throws {
        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.newEntry(.creditCard)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: EditorView(session: session))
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
        window.close()
    }
}
