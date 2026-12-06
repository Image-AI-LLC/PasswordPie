@testable import PasswordPieCore
import XCTest
@testable import PasswordPie

/// docs/UX.md, "A form for each kind of item".
@MainActor
final class ItemFormsTests: XCTestCase {
    func testWindowTitleNamesTheKind() {
        XCTAssertEqual(editorWindowTitle(isNew: true, title: "", category: .creditCard), "New Credit Card")
        XCTAssertEqual(editorWindowTitle(isNew: true, title: "", category: .login), "New Login")
        XCTAssertEqual(editorWindowTitle(isNew: true, title: "github.com", category: .login), "Edit github.com", "a Chrome login being saved")
        XCTAssertEqual(editorWindowTitle(isNew: false, title: "Visa", category: .creditCard), "Edit Visa")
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

    func testACardsDetailsFollowTheForm() {
        var entry = VaultEntry()
        entry.title = "Visa"
        entry.setValue("Ada", for: "card_cardholderName")
        entry.setValue("4111111111111111", for: "card_number")
        entry.setValue("8", for: "card_expMonth")
        entry.setValue("2029", for: "card_expYear")
        entry.setValue("123", for: "card_code", protected: true)
        entry.setValue("Example Bank", for: "Bank")
        entry.notes = "Travel card"
        let fields = DetailsModel.detailFields(of: entry)
        XCTAssertEqual(fields.map(\.label), ["cardholder name", "card number", "expires", "CVV", "Bank", "notes"])
        let number = fields[1]
        XCTAssertEqual(number.value, "4111111111111111", "Copy copies digits")
        XCTAssertEqual(number.display, "4111 1111 1111 1111")
        XCTAssertEqual(fields[2].value, "08/29")
        XCTAssertEqual(fields[2].kind, .shown)
        XCTAssertTrue(fields[3].secret)
        XCTAssertEqual(fields[3].kind, .custom("card_code"))
    }

    func testAProtonCardsCVVInThePasswordIsLabelledCVV() {
        var entry = VaultEntry()
        entry.username = "4111 1111 1111 1111"
        entry.password = "123"
        entry.setValue("Ada", for: "card_cardholderName")
        let fields = DetailsModel.detailFields(of: entry)
        XCTAssertEqual(fields.map(\.label), ["cardholder name", "card number", "CVV"])
        XCTAssertEqual(fields[1].value, "4111111111111111")
        XCTAssertEqual(fields[2].kind, .password)
    }

    func testAnIdentityListsItsFieldsInFormOrder() {
        var entry = VaultEntry()
        entry.setValue("London", for: "City")
        entry.setValue("ada@example.com", for: "Email")
        entry.setValue("Lovelace", for: "Last name")
        entry.setValue("Ada", for: "First name")
        XCTAssertEqual(DetailsModel.detailFields(of: entry).map(\.label), ["first name", "last name", "email", "city"])
    }

    func testASecureNoteShowsTheNoteFirst() {
        var entry = VaultEntry()
        entry.notes = "codes"
        entry.setValue("x", for: "Serial")
        XCTAssertEqual(DetailsModel.detailFields(of: entry).map(\.kind), [.notes, .custom("Serial")])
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
}
