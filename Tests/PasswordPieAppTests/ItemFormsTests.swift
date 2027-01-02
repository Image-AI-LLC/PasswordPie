import AppKit
@testable import PasswordPieCore
import Foundation
import SwiftUI
import XCTest
@testable import PasswordPie

/// docs/UX.md, "A form for each kind of item".
@MainActor
final class ItemFormsTests: XCTestCase {
    func testWindowTitleNamesTheKind() {
        XCTAssertEqual(editorWindowTitle(choosesKind: true, category: .creditCard), "New Item")
        XCTAssertEqual(editorWindowTitle(choosesKind: false, category: .login), "Edit Login", "a Chrome login being saved")
        XCTAssertEqual(editorWindowTitle(choosesKind: false, category: .identity), "Edit Identity")
        XCTAssertEqual(editorWindowTitle(choosesKind: false, category: .secureNote), "Edit Secure Note")
    }

    func testADocumentOpensAsASecureNote() {
        XCTAssertEqual(editorCategory(of: VaultEntry()), .secureNote)
        var card = VaultEntry()
        card.setValue("4111111111111111", for: "Card number")
        XCTAssertEqual(editorCategory(of: card), .creditCard)
    }

    func testOnlyALoginHasWebsitesAndMerging() {
        func flags(_ category: ItemCategory) -> [Bool] {
            let sections = EditorSections(category)
            return [sections.loginRows, sections.websites, sections.reminder, sections.merge, sections.tallNotes]
        }
        XCTAssertEqual(flags(.login), [true, true, true, true, false])
        XCTAssertEqual(flags(.password), [false, false, true, false, false])
        XCTAssertEqual(flags(.creditCard), [false, false, false, false, false])
        XCTAssertEqual(flags(.identity), [false, false, false, false, false])
        XCTAssertEqual(flags(.secureNote), [false, false, false, false, true])
    }

    // MARK: Save

    /// Typed in the Login form, then switched to Credit Card: the username and password are not saved out of sight.
    func testANewCardDropsWhatTheLoginFormHeld() {
        var entry = VaultEntry()
        entry.username = "ada"
        entry.password = "typed before switching"
        entry.url = "https://example.com"
        var form = TemplateForm.read(VaultEntry(), as: .creditCard)
        form.set("card.number", to: "4111 1111 1111 1111")
        let saved = editorSave(entry, category: .creditCard, form: form, websites: [EditableField(value: "https://b.example")], custom: [], isNew: true)
        XCTAssertEqual(saved.username, "")
        XCTAssertEqual(saved.password, "")
        XCTAssertEqual(saved.url, "")
        XCTAssertTrue(EntryMerge.otherWebsites(saved).isEmpty)
        XCTAssertEqual(saved.title, "Visa •••• 1111")
        XCTAssertEqual(saved.category, .creditCard)
    }

    func testANewPasswordSavesTheFormsPassword() {
        var entry = VaultEntry()
        entry.title = "Wi-Fi"
        entry.password = "from the login form"
        var form = TemplateForm.read(VaultEntry(), as: .password)
        form.set("password.password", to: "correct horse")
        let saved = editorSave(entry, category: .password, form: form, websites: [], custom: [], isNew: true)
        XCTAssertEqual(saved.password, "correct horse")
        XCTAssertEqual(saved.title, "Wi-Fi", "a typed title is kept")
        XCTAssertEqual(saved.category, .password)
    }

    func testANewIdentityIsTitledByTheName() {
        var form = TemplateForm.read(VaultEntry(), as: .identity)
        form.set("identity.first", to: "Ada")
        form.set("identity.email", to: "ada@example.com")
        let saved = editorSave(VaultEntry(), category: .identity, form: form, websites: [], custom: [], isNew: true)
        XCTAssertEqual(saved.title, "Ada")
        XCTAssertEqual(saved.category, .identity)
    }

    /// Editing an existing card keeps its username and password: they are rows of its form.
    func testEditingKeepsTheStandardFields() {
        var entry = VaultEntry()
        entry.title = "Bank card"
        entry.username = "ada"
        entry.setValue("4111111111111111", for: "Card number")
        var form = TemplateForm.read(entry, as: .creditCard)
        form.set("card.cvv", to: "123")
        let saved = editorSave(entry, category: .creditCard, form: form, websites: [], custom: [], isNew: false)
        XCTAssertEqual(saved.username, "ada")
        XCTAssertEqual(saved.value(for: "CVV"), "123")
        XCTAssertEqual(saved.value(for: "Card number"), "4111111111111111")
    }

    func testOtherFieldsOfACardSurviveAndDoNotTakeItsFields() {
        var entry = VaultEntry()
        entry.setValue("4111111111111111", for: "card_number")
        entry.setValue("Example Bank", for: "Bank")
        let form = TemplateForm.read(entry, as: .creditCard)
        let others = EntryFields.custom(of: entry, excluding: form.boundKeys)
        XCTAssertEqual(others.map(\.key), ["Bank"])
        let saved = editorSave(entry, category: .creditCard, form: form, websites: [], custom: others, isNew: false)
        XCTAssertEqual(saved, entry, "saving without a change leaves the card as it was")
    }

    // MARK: Details

    /// DESIGN.md, "Details of a card": the number, then expiry, CVV and PIN side by side, then the cardholder.
    func testACardsDetailsFollowTheDesign() {
        var entry = VaultEntry()
        entry.title = "Visa"
        entry.setValue("Ada", for: "card_cardholderName")
        entry.setValue("4111111111111111", for: "card_number")
        entry.setValue("8", for: "card_expMonth")
        entry.setValue("2029", for: "card_expYear")
        entry.setValue("123", for: "card_code", protected: true)
        entry.setValue("1234", for: "PIN", protected: true)
        entry.setValue("Example Bank", for: "Bank")
        entry.setValue("+1 800 555 0199", for: "Support")
        entry.notes = "Travel card"
        let fields = DetailsModel.detailFields(of: entry)
        XCTAssertEqual(fields.map(\.label), ["card number", "expires", "cvv", "pin", "cardholder", "bank", "support", "notes"])
        let number = fields[0]
        XCTAssertEqual(number.value, "4111111111111111", "Copy copies digits")
        XCTAssertEqual(number.display, "4111 1111 1111 1111")
        XCTAssertEqual(number.masked, "•••• •••• •••• 1111")
        XCTAssertTrue(number.secret && number.prominent)
        XCTAssertEqual(fields[1].value, "08/29")
        XCTAssertEqual(fields[1].kind, .shown)
        XCTAssertTrue(fields[2].secret)
        XCTAssertEqual(fields[2].kind, .custom("card_code"))
        XCTAssertTrue(fields[6].mono, "a phone number in fixed width")
        XCTAssertTrue(fields[7].quiet)
        XCTAssertEqual(DetailsModel.detailLines(fields).map { $0.map(\.label) }, [
            ["card number"], ["expires", "cvv", "pin"], ["cardholder"], ["bank", "support"], ["notes"],
        ])
    }

    func testAProtonCardsCVVInThePasswordIsLabelledCVV() {
        var entry = VaultEntry()
        entry.username = "4111 1111 1111 1111"
        entry.password = "123"
        entry.setValue("Ada", for: "card_cardholderName")
        let fields = DetailsModel.detailFields(of: entry)
        XCTAssertEqual(fields.map(\.label), ["card number", "cvv", "cardholder"])
        XCTAssertEqual(fields[0].value, "4111111111111111")
        XCTAssertEqual(fields[1].kind, .password)
        XCTAssertNil(fieldCopyHint(fields[1], menuShortcut: .default), "CVV must not reserve width for an account password shortcut")
    }

    /// DESIGN.md, "Details of an identity": the email, phone and birthday side by side, the address as an envelope has it.
    func testAnIdentityShowsItsAddressAsOneField() {
        var entry = VaultEntry()
        entry.title = "Emily Chen"
        entry.setValue("San Francisco", for: "City")
        entry.setValue("emily@chen.studio", for: "Email")
        entry.setValue("Chen", for: "Last name")
        entry.setValue("Emily", for: "First name")
        entry.setValue("1 Market Street, Apt 4", for: "Street")
        entry.setValue("CA", for: "State")
        entry.setValue("94105", for: "Postal code")
        entry.setValue("United States", for: "Country")
        entry.setValue("+1 415 555 0142", for: "Phone")
        entry.setValue("1991-03-14", for: "Birthday")
        let fields = DetailsModel.detailFields(of: entry)
        XCTAssertEqual(fields.map(\.label), ["email", "phone", "birthday", "address"], "the name is the title already")
        XCTAssertEqual(fields[3].value, "1 Market Street, Apt 4\nSan Francisco, CA 94105\nUnited States")
        XCTAssertEqual(fields[2].value, "1991-03-14", "Copy copies what is stored")
        XCTAssertNotNil(fields[2].display)
        XCTAssertTrue(fields[0].prominent)
        XCTAssertEqual(DetailsModel.detailLines(fields).map(\.count), [1, 2, 1])
        entry.title = "Personal"
        XCTAssertEqual(DetailsModel.detailFields(of: entry).first?.value, "Emily Chen", "a name the title does not say")
    }

    func testABirthdayIsWrittenAsADate() {
        XCTAssertNotNil(birthdayDisplay("1991-03-14"))
        XCTAssertNil(birthdayDisplay("14 March"), "anything else as typed")
    }

    func testASecureNoteShowsTheNoteFirst() {
        var entry = VaultEntry()
        entry.notes = "codes"
        entry.setValue("x", for: "Serial")
        XCTAssertEqual(DetailsModel.detailFields(of: entry).map(\.kind), [.notes, .custom("Serial")])
    }

    /// docs/UX.md, "A form for each kind of item": the note shows its secrets as dots, and each copies on its own.
    func testANotesSecretsAreHiddenInTheDetails() {
        var entry = VaultEntry()
        entry.notes = "Guests:\npassword {S:Secret 1}\nThanks"
        entry.setValue("tall-river-38", for: "Secret 1", protected: true)
        let fields = DetailsModel.detailFields(of: entry)
        XCTAssertEqual(fields.map(\.label), ["note", "password"])
        XCTAssertEqual(fields[0].value, "Guests:\npassword tall-river-38\nThanks", "Copy copies the note as written")
        XCTAssertEqual(fields[0].display, "Guests:\npassword ••••••\nThanks")
        XCTAssertEqual(fields[1].kind, .custom("Secret 1"))
        XCTAssertTrue(fields[1].secret)
    }

    /// Two secrets on one line: the second is labelled "secret", never with the first secret's value.
    func testANoteSecretIsNeverAnotherSecretsLabel() {
        var entry = VaultEntry()
        entry.notes = "admin {S:Secret 1} {S:Secret 2}"
        entry.setValue("root", for: "Secret 1", protected: true)
        entry.setValue("hunter2", for: "Secret 2", protected: true)
        XCTAssertEqual(DetailsModel.detailFields(of: entry).map(\.label), ["note", "admin", "secret"])
    }

    /// A hidden field is never paired: its dots would sit beside a value shown in the clear.
    func testAHiddenFieldOfACardHasALineOfItsOwn() {
        var entry = VaultEntry()
        entry.title = "Visa"
        entry.setValue("4111111111111111", for: "Card number")
        entry.setValue("Example Bank", for: "Bank")
        entry.setValue("hunter2", for: "Online banking", protected: true)
        let lines = DetailsModel.detailLines(DetailsModel.detailFields(of: entry)).map { $0.map(\.label) }
        XCTAssertEqual(lines.last, ["online banking"])
    }

    /// An import's empty address ("\n,  \n") is no address: the parts show, and the details compose them.
    func testABlankImportedAddressIsEmpty() {
        var entry = VaultEntry()
        entry.setValue("Ada", for: "identity_firstName")
        entry.setValue("\n,  \n", for: "identity_address")
        entry.setValue("London", for: "identity_city")
        let form = TemplateForm.read(entry, as: .identity)
        XCTAssertFalse(form.visibleRows.contains { $0.field.id == "identity.address" })
        XCTAssertTrue(form.visibleRows.contains { $0.field.id == "identity.city" })
        XCTAssertEqual(DetailsModel.identityAddress(form), "London")
    }

    func testSavingANoteKeepsItsSecretsAsHiddenFields() {
        var entry = VaultEntry()
        entry.title = "Wi-Fi"
        let text = "name pinecone-guest\npassword tall-river-38"
        let spans = [NoteSecrets.Span(range: NSRange(location: 29, length: 13))]
        let saved = editorSave(entry, category: .secureNote, form: TemplateForm.read(entry, as: .secureNote), websites: [], custom: [],
                               isNew: true, note: (text, spans))
        XCTAssertEqual(saved.notes, "name pinecone-guest\npassword {S:Secret 1}")
        XCTAssertEqual(saved.value(for: "Secret 1"), "tall-river-38")
        XCTAssertEqual(saved.fields.first { $0.key == "Secret 1" }?.protected, true)
        XCTAssertEqual(saved.category, .secureNote)
        entry = saved
        let again = editorSave(entry, category: .secureNote, form: TemplateForm.read(entry, as: .secureNote), websites: [],
                               custom: EntryFields.custom(of: entry, excluding: NoteSecrets.keys(in: entry)), isNew: false, note: NoteSecrets.read(entry))
        XCTAssertEqual(again, entry, "saving without a change leaves the note as it was")
    }

    func testALoginsDetailsAreUnchanged() {
        var entry = VaultEntry()
        entry.username = "ada"
        entry.password = "p"
        entry.url = "https://example.com"
        entry.setValue("a@b.c", for: "Email")
        entry.notes = "n"
        XCTAssertEqual(DetailsModel.detailFields(of: entry).map(\.kind), [.username, .password, .url, .custom("Email"), .notes])
    }

    func testEditorReminderValidationAndTooltipFormatting() {
        // Categories without a reminder section never block saving even if stale custom state exists.
        XCTAssertNil(EditorReminderValidation.issue(reminderVisible: false, changeEvery: -1, customDays: ""))
        XCTAssertFalse(EditorReminderValidation.showsInvalid(reminderVisible: false, changeEvery: -1, customDays: "abc", revealed: true))

        // Preset and Never intervals are always valid.
        XCTAssertNil(EditorReminderValidation.issue(reminderVisible: true, changeEvery: 0, customDays: ""))
        XCTAssertNil(EditorReminderValidation.issue(reminderVisible: true, changeEvery: 90, customDays: "bad"))

        // Empty custom days: tooltip reports issue immediately, field only turns red after Save click.
        let emptyIssue = EditorReminderValidation.issue(reminderVisible: true, changeEvery: -1, customDays: "   ")
        XCTAssertEqual(emptyIssue, "Enter custom reminder days (1–\(PasswordRotation.longestPeriod))")
        XCTAssertFalse(EditorReminderValidation.showsInvalid(reminderVisible: true, changeEvery: -1, customDays: "", revealed: false))
        XCTAssertTrue(EditorReminderValidation.showsInvalid(reminderVisible: true, changeEvery: -1, customDays: "", revealed: true))

        // Non-empty invalid custom days: turns red immediately even before Save click.
        for bad in ["0", "-5", "abc", String(PasswordRotation.longestPeriod + 1)] {
            XCTAssertNotNil(EditorReminderValidation.issue(reminderVisible: true, changeEvery: -1, customDays: bad), bad)
            XCTAssertTrue(EditorReminderValidation.showsInvalid(reminderVisible: true, changeEvery: -1, customDays: bad, revealed: false), bad)
        }

        // Valid custom days clear both issue and red highlight.
        for good in ["1", "90", " \(PasswordRotation.longestPeriod) "] {
            XCTAssertNil(EditorReminderValidation.issue(reminderVisible: true, changeEvery: -1, customDays: good), good)
            XCTAssertFalse(EditorReminderValidation.showsInvalid(reminderVisible: true, changeEvery: -1, customDays: good, revealed: true), good)
        }

        XCTAssertNil(formValidationTooltipText(messages: []))
        XCTAssertEqual(
            formValidationTooltipText(messages: ["First", "Second"]),
            "Complete before saving:\n• First\n• Second"
        )
    }

    private func renderEditorWindow(
        session: VaultSession, dark: Bool, preview: (days: String, tooltip: Bool)
    ) throws -> (NSWindow, NSHostingView<EditorView>) {
        let host = NSHostingView(rootView: EditorView(session: session, previewCustomReminder: preview))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.applyWarmTitlebar()
        window.contentView = host
        for _ in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let size = host.fittingSize
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
        }
        return (window, host)
    }

    func testItemEditorValidationBlocksInvalidSaveAndClearsReminderOnKindSwitch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("item-editor-commit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("test.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        defer {
            unsetenv("PASSWORDPIE_DB")
            unsetenv("PASSWORDPIE_USAGE")
            try? FileManager.default.removeItem(at: directory)
        }

        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()
        session.newEntry(.login)
        session.editing?.title = "GitHub"
        if var draft = session.editing {
            PasswordRotation.setPeriod(30, on: &draft)
            PasswordRotation.setResetLink("https://example.com/reset", on: &draft)
            session.editing = draft
        }

        let (window, _) = try renderEditorWindow(session: session, dark: false, preview: (days: "", tooltip: false))
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let enter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        XCTAssertTrue(window.performKeyEquivalent(with: enter), "Return invokes Save")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNotNil(session.editing, "Invalid custom reminder must block Save")
        XCTAssertTrue(session.entries.isEmpty)

        // Switching to Credit Card (no reminder section) unblocks Save and clears reminder fields on a new item.
        session.editingCategory = .creditCard
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertTrue(window.performKeyEquivalent(with: enter), "Return invokes Save on Card")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertNil(session.editing, "Switching to Card must allow Save")
        let saved = try XCTUnwrap(session.entries.first)
        XCTAssertEqual(saved.title, "GitHub")
        XCTAssertNil(PasswordRotation.period(of: saved))
        XCTAssertTrue(PasswordRotation.resetLink(of: saved).isEmpty)
    }

    func testItemEditorValidationTooltipRendersWithoutResizing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("item-editor-validation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("PASSWORDPIE_DB", directory.appendingPathComponent("test.kdbx").path, 1)
        setenv("PASSWORDPIE_USAGE", directory.appendingPathComponent("usage.json").path, 1)
        defer {
            unsetenv("PASSWORDPIE_DB")
            unsetenv("PASSWORDPIE_USAGE")
            try? FileManager.default.removeItem(at: directory)
        }

        let session = VaultSession(writes: .inline)
        session.restore()
        session.passwordDraft = "pw"
        session.confirmDraft = "pw"
        session.unlock()

        let cases: [(ItemCategory, Bool, String, String)] = [
            (.login, false, "", "login-light"),
            (.login, true, "abc", "login-dark"),
            (.password, false, "", "password-light"),
        ]
        var loginWithTooltip: CGSize?
        var loginWithoutTooltip: CGSize?
        for (category, dark, days, name) in cases {
            session.newEntry(category)
            session.editing?.title = category == .login ? "GitHub" : "Database Root"

            let (window, host) = try renderEditorWindow(session: session, dark: dark, preview: (days: days, tooltip: true))
            XCTAssertEqual(host.bounds.width, 450, accuracy: 0.5)
            XCTAssertGreaterThan(host.bounds.height, 300)

            if name == "login-light" {
                loginWithTooltip = host.bounds.size
                let (plainWindow, plainHost) = try renderEditorWindow(session: session, dark: false, preview: (days: days, tooltip: false))
                loginWithoutTooltip = plainHost.bounds.size
                plainWindow.close()
            }

            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            window.close()
            if let directory = ProcessInfo.processInfo.environment["PP_TEST_DUMP"] {
                let output = URL(fileURLWithPath: directory).appendingPathComponent("item-editor-\(name).png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
            }
        }
        XCTAssertEqual(loginWithTooltip?.width ?? 0, loginWithoutTooltip?.width ?? -1, accuracy: 0.5)
        XCTAssertEqual(loginWithTooltip?.height ?? 0, loginWithoutTooltip?.height ?? -1, accuracy: 0.5)
    }
}
