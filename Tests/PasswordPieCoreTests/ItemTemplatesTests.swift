@testable import PasswordPieCore
import XCTest

/// docs/UX.md, "A form for each kind of item".
final class CardNumberTests: XCTestCase {
    func testGroupsOfFourAndAmexFourSixFive() {
        XCTAssertEqual(CardNumber.formatted("4111111111111111"), "4111 1111 1111 1111")
        XCTAssertEqual(CardNumber.formatted("4111 1111-1111 1111"), "4111 1111 1111 1111")
        XCTAssertEqual(CardNumber.formatted("411111"), "4111 11")
        XCTAssertEqual(CardNumber.formatted("378282246310005"), "3782 822463 10005")
        XCTAssertEqual(CardNumber.formatted("30569309025904"), "3056 930902 5904", "Diners Club 14 digits: 4-6-4")
        XCTAssertEqual(CardNumber.formatted(""), "")
    }

    func testDigitsDropEverythingElse() {
        XCTAssertEqual(CardNumber.digits("4111 1111-1111 1111"), "4111111111111111")
        XCTAssertEqual(CardNumber.digits("abc"), "")
    }

    func testNetworks() {
        XCTAssertEqual(CardNetwork.detect("4111111111111111"), .visa)
        XCTAssertEqual(CardNetwork.detect("4"), .visa)
        XCTAssertEqual(CardNetwork.detect("5555555555554444"), .mastercard)
        XCTAssertEqual(CardNetwork.detect("2223003122003222"), .mastercard)
        XCTAssertEqual(CardNetwork.detect("378282246310005"), .amex)
        XCTAssertEqual(CardNetwork.detect("341111111111111"), .amex)
        XCTAssertEqual(CardNetwork.detect("6011111111111117"), .discover)
        XCTAssertEqual(CardNetwork.detect("6445644564456445"), .discover)
        XCTAssertEqual(CardNetwork.detect("3530111333300000"), .jcb)
        XCTAssertEqual(CardNetwork.detect("30569309025904"), .diners)
        XCTAssertEqual(CardNetwork.detect("36227206271667"), .diners)
        XCTAssertEqual(CardNetwork.detect("6200000000000005"), .unionPay)
        XCTAssertEqual(CardNetwork.detect("6759649826438453"), .maestro)
        XCTAssertNil(CardNetwork.detect(""))
        XCTAssertNil(CardNetwork.detect("9999"))
        XCTAssertEqual(CardNetwork.visa.name, "Visa")
        XCTAssertEqual(CardNetwork.amex.name, "American Express")
    }

    func testLuhn() {
        XCTAssertTrue(CardNumber.passesLuhn("4111111111111111"))
        XCTAssertTrue(CardNumber.passesLuhn("378282246310005"))
        XCTAssertFalse(CardNumber.passesLuhn("4111111111111112"))
        XCTAssertFalse(CardNumber.passesLuhn(""))
    }

    /// The hint waits for a number of a full length, so it does not nag while the number is typed.
    func testLooksMistypedOnlyAtFullLength() {
        XCTAssertFalse(CardNumber.looksMistyped("4111 1111 1111 1111"))
        XCTAssertTrue(CardNumber.looksMistyped("4111 1111 1111 1112"))
        XCTAssertFalse(CardNumber.looksMistyped("4111 1111 1111 111"), "still typing")
        XCTAssertTrue(CardNumber.looksMistyped("378282246310006"), "an Amex is complete at 15")
        XCTAssertFalse(CardNumber.looksMistyped(""))
    }

    func testLastFour() {
        XCTAssertEqual(CardNumber.lastFour("4111 1111 1111 1234"), "1234")
        XCTAssertEqual(CardNumber.lastFour("12"), "12")
    }
}

final class CardExpiryTests: XCTestCase {
    func testTypingPutsInTheSlash() {
        XCTAssertEqual(CardExpiry.typed("0"), "0")
        XCTAssertEqual(CardExpiry.typed("08"), "08")
        XCTAssertEqual(CardExpiry.typed("082"), "08/2")
        XCTAssertEqual(CardExpiry.typed("0829"), "08/29")
        XCTAssertEqual(CardExpiry.typed("08/29"), "08/29")
        XCTAssertEqual(CardExpiry.typed("08/2"), "08/2", "deleting the last digit")
        XCTAssertEqual(CardExpiry.typed("08/"), "08", "deleting back to the slash")
        XCTAssertEqual(CardExpiry.typed("082999"), "08/29")
    }

    func testOnePasswordMonthYear() {
        XCTAssertEqual(CardExpiry.display("202206"), "06/22")
        XCTAssertEqual(CardExpiry.display("062022"), "06/22")
    }

    func testStoredFormsShowAsMonthAndYear() {
        XCTAssertEqual(CardExpiry.display("08/29"), "08/29")
        XCTAssertEqual(CardExpiry.display("8/29"), "08/29")
        XCTAssertEqual(CardExpiry.display("08/2029"), "08/29")
        XCTAssertEqual(CardExpiry.display("2029-08"), "08/29", "Proton Pass")
        XCTAssertEqual(CardExpiry.display("0829"), "08/29")
        XCTAssertEqual(CardExpiry.display("soon"), "soon", "what it cannot read is shown as it is")
        XCTAssertEqual(CardExpiry.display(month: "8", year: "2029"), "08/29")
        XCTAssertEqual(CardExpiry.display(month: "12", year: "29"), "12/29")
        XCTAssertEqual(CardExpiry.display(month: "", year: ""), "")
    }

    func testSplitBack() {
        XCTAssertEqual(CardExpiry.split("08/29")?.month, "8")
        XCTAssertEqual(CardExpiry.split("08/29")?.year, "2029")
        XCTAssertNil(CardExpiry.split("13/29"))
        XCTAssertNil(CardExpiry.split("soon"))
    }
}

final class ItemTemplateTests: XCTestCase {
    private func entry(_ fields: [String: String] = [:], username: String = "", password: String = "", url: String = "") -> VaultEntry {
        var entry = VaultEntry()
        entry.title = "T"
        entry.username = username
        entry.password = password
        entry.url = url
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) { entry.setValue(value, for: key) }
        return entry
    }

    private func value(_ form: TemplateForm, _ id: String) -> String? {
        form.rows.first { $0.field.id == id }?.value
    }

    // MARK: The templates and the inference agree

    /// Every row a new item can fill, filled alone, sorts the item under the kind it was made as.
    func testEachFormRowAloneKeepsItsKind() {
        for category in [ItemCategory.creditCard, .identity] {
            for field in ItemTemplate.of(category).fields where !field.fillOnly {
                guard case .custom = field.source else { continue }
                var form = TemplateForm.read(VaultEntry(), as: category)
                form.set(field.id, to: field.kind == .expiry ? "08/29" : "4111111111111111")
                var item = VaultEntry()
                form.write(into: &item)
                XCTAssertEqual(item.category, category, "\(field.label) alone")
            }
        }
    }

    /// Two fields of one name: the form edits the first; saving it or clearing it leaves the second alone.
    func testASecondFieldOfTheSameNameIsKept() {
        var card = VaultEntry()
        card.fields = [VaultField(key: "Card number", value: "4111111111111111"), VaultField(key: "Brand", value: "Visa"),
                       VaultField(key: "Brand", value: "Amex")]
        var form = TemplateForm.read(card, as: .creditCard)
        form.set("card.brand", to: "")
        form.write(into: &card)
        EntryFields.apply(websites: [], custom: EntryFields.custom(of: card, excluding: form.boundKeys), excluding: form.boundKeys, to: &card)
        XCTAssertEqual(card.fields.filter { $0.key == "Brand" }.map(\.value), ["Amex"])
    }

    /// A shop's login keeps a ZIP code or a CVV: its website still makes it a login. A card number decides anyway.
    func testALoginWithAWebsiteStaysALogin() {
        XCTAssertEqual(entry(["ZIP code": "94105", "Street": "1 Market"], username: "ada", url: "https://shop.example").category, .login)
        XCTAssertEqual(entry(["CVV": "123"], url: "https://shop.example").category, .login)
        XCTAssertEqual(entry(["Card number": "4111111111111111"], url: "https://bank.example").category, .creditCard)
        XCTAssertEqual(entry(["CVV": "123"], username: "ada").category, .creditCard, "no website: the CVV decides")
    }

    func testNewItemsOfEachKindAreSortedAsThatKind() {
        var password = TemplateForm.read(VaultEntry(), as: .password)
        password.set("password.password", to: "hunter2")
        var item = VaultEntry()
        item.title = "Wi-Fi"
        password.write(into: &item)
        XCTAssertEqual(item.category, .password)

        var note = VaultEntry()
        note.title = "Recovery codes"
        note.notes = "1234 5678"
        XCTAssertEqual(note.category, .secureNote)
    }

    // MARK: Field names a new item saves

    func testANewCardSavesNamedFieldsAndProtectsTheSecrets() {
        var form = TemplateForm.read(VaultEntry(), as: .creditCard)
        form.set("card.holder", to: "Ada Lovelace")
        form.set("card.number", to: "4111 1111 1111 1111")
        form.set("card.expires", to: "08/29")
        form.set("card.cvv", to: "123")
        form.set("card.pin", to: "0000")
        var item = VaultEntry()
        form.write(into: &item)
        XCTAssertEqual(item.value(for: "Cardholder name"), "Ada Lovelace")
        XCTAssertEqual(item.value(for: "Card number"), "4111111111111111", "saved as digits")
        XCTAssertEqual(item.value(for: "Expires"), "08/29")
        XCTAssertEqual(item.fields.first { $0.key == "CVV" }?.protected, true)
        XCTAssertEqual(item.fields.first { $0.key == "PIN" }?.protected, true)
        XCTAssertEqual(item.fields.first { $0.key == "Card number" }?.protected, false)
        XCTAssertTrue(item.username.isEmpty)
        XCTAssertTrue(item.password.isEmpty)
        XCTAssertEqual(item.category, .creditCard)
    }

    func testANewIdentitySavesNamedFields() {
        var form = TemplateForm.read(VaultEntry(), as: .identity)
        let values = [
            "identity.first": "Ada", "identity.last": "Lovelace", "identity.email": "ada@example.com",
            "identity.phone": "+44 20 7946 0000", "identity.company": "Analytical", "identity.birthday": "1815-12-10",
            "identity.street": "12 St James's Sq", "identity.city": "London", "identity.state": "Greater London",
            "identity.postal": "SW1Y 4JH", "identity.country": "UK",
        ]
        for (id, value) in values { form.set(id, to: value) }
        var item = VaultEntry()
        form.write(into: &item)
        XCTAssertEqual(
            Set(item.fields.map(\.key)),
            ["First name", "Last name", "Email", "Phone", "Company", "Birthday", "Street", "City", "State", "Postal code", "Country"]
        )
        XCTAssertEqual(item.category, .identity)
    }

    func testOnlyChangedRowsAreWritten() {
        let original = entry(["card_expirationDate": "2029-08", "card_cardholderName": "Ada"], username: "4111111111111111", password: "123")
        var form = TemplateForm.read(original, as: .creditCard)
        XCTAssertEqual(value(form, "card.expires"), "08/29")
        var saved = original
        form.write(into: &saved)
        XCTAssertEqual(saved, original, "an untouched form leaves the item as it was")
        form.set("card.holder", to: "Ada L")
        form.write(into: &saved)
        XCTAssertEqual(saved.value(for: "card_cardholderName"), "Ada L", "an edit keeps the name the field had")
        XCTAssertEqual(saved.value(for: "card_expirationDate"), "2029-08")
    }

    func testClearingARowRemovesItsField() {
        let original = entry(["Card number": "4111111111111111", "PIN": "1234"])
        var form = TemplateForm.read(original, as: .creditCard)
        form.set("card.pin", to: "")
        var saved = original
        form.write(into: &saved)
        XCTAssertFalse(saved.fields.contains { $0.key == "PIN" })
    }

    // MARK: Imports land in the forms

    /// Bitwarden (and KeePassXC's Bitwarden import) splits the expiry and names everything card_….
    func testBitwardenCard() {
        let original = entry([
            "card_cardholderName": "Ada", "card_brand": "Visa", "card_number": "4111111111111111",
            "card_expMonth": "8", "card_expYear": "2029", "card_code": "123",
        ])
        XCTAssertEqual(original.category, .creditCard)
        var form = TemplateForm.read(original, as: .creditCard)
        XCTAssertEqual(value(form, "card.holder"), "Ada")
        XCTAssertEqual(value(form, "card.number"), "4111111111111111")
        XCTAssertEqual(value(form, "card.expires"), "08/29")
        XCTAssertEqual(value(form, "card.cvv"), "123")
        XCTAssertEqual(value(form, "card.brand"), "Visa")
        XCTAssertTrue(form.boundKeys.isSuperset(of: ["card_cardholderName", "card_brand", "card_number", "card_expMonth", "card_expYear", "card_code"]))
        XCTAssertTrue(form.boundKeys.contains("PIN"), "an empty row's name is kept for it")
        XCTAssertTrue(EntryFields.custom(of: original, excluding: form.boundKeys).isEmpty, "nothing left for Other fields")

        form.set("card.expires", to: "11/31")
        var saved = original
        form.write(into: &saved)
        XCTAssertEqual(saved.value(for: "card_expMonth"), "11")
        XCTAssertEqual(saved.value(for: "card_expYear"), "2031")
        XCTAssertFalse(saved.fields.contains { $0.key == "Expires" })
    }

    /// Proton Pass keeps the number in the username and the CVV in the password.
    func testProtonPassCard() {
        let original = entry(
            ["card_cardholderName": "Ada", "card_pin": "0000", "card_expirationDate": "2029-08"],
            username: "4111 1111 1111 1111", password: "123"
        )
        XCTAssertEqual(original.category, .creditCard)
        var form = TemplateForm.read(original, as: .creditCard)
        XCTAssertEqual(value(form, "card.number"), "4111 1111 1111 1111")
        XCTAssertEqual(value(form, "card.cvv"), "123")
        XCTAssertEqual(value(form, "card.pin"), "0000")
        XCTAssertFalse(form.visibleRows.contains { $0.field.id == "extra.username" }, "the username is the number")
        XCTAssertFalse(form.visibleRows.contains { $0.field.id == "extra.password" }, "the password is the CVV")

        form.set("card.number", to: "5555 5555 5555 4444")
        var saved = original
        form.write(into: &saved)
        XCTAssertEqual(saved.username, "5555555555554444", "written back where it was")
        XCTAssertFalse(saved.fields.contains { $0.key == "Card number" })
    }

    /// A card that also has a real login keeps its username and password visible and editable.
    func testUsernameAndPasswordThatAreNotCardFieldsStayRows() {
        let original = entry(["Card number": "4111111111111111"], username: "ada", password: "s3cret!", url: "https://bank.example")
        let form = TemplateForm.read(original, as: .creditCard)
        let ids = form.visibleRows.map(\.field.id)
        XCTAssertTrue(ids.contains("extra.username"))
        XCTAssertTrue(ids.contains("extra.password"))
        XCTAssertTrue(ids.contains("extra.url"))
        XCTAssertEqual(value(form, "card.cvv"), "", "a password that is not 3 or 4 digits is not the CVV")
    }

    func testBitwardenIdentityShowsCombinedRowsInPlaceOfTheirParts() {
        let original = entry([
            "identity_name": "Ada Lovelace", "identity_address": "12 St James's Sq\nLondon, SW1Y 4JH\nUK",
            "identity_email": "ada@example.com", "identity_phone": "123", "identity_ssn": "000-00-0000",
        ])
        XCTAssertEqual(original.category, .identity)
        let form = TemplateForm.read(original, as: .identity)
        let ids = form.visibleRows.map(\.field.id)
        XCTAssertTrue(ids.contains("identity.name"))
        XCTAssertFalse(ids.contains("identity.first"))
        XCTAssertFalse(ids.contains("identity.last"))
        XCTAssertTrue(ids.contains("identity.address"))
        XCTAssertFalse(ids.contains("identity.street"))
        XCTAssertFalse(ids.contains("identity.postal"))
        XCTAssertTrue(ids.contains("identity.ssn"))
        XCTAssertEqual(value(form, "identity.email"), "ada@example.com")
        XCTAssertTrue(EntryFields.custom(of: original, excluding: form.boundKeys).isEmpty)
    }

    func testANewIdentityShowsTheSplitRowsNotTheCombinedOnes() {
        let ids = TemplateForm.read(VaultEntry(), as: .identity).visibleRows.map(\.field.id)
        XCTAssertEqual(ids, [
            "identity.first", "identity.last", "identity.email", "identity.phone", "identity.company", "identity.birthday",
            "identity.street", "identity.city", "identity.state", "identity.postal", "identity.country",
        ])
        XCTAssertEqual(TemplateForm.read(VaultEntry(), as: .creditCard).visibleRows.map(\.field.id), [
            "card.holder", "card.number", "card.expires", "card.cvv", "card.pin",
        ])
        XCTAssertEqual(TemplateForm.read(VaultEntry(), as: .password).visibleRows.map(\.field.id), ["password.password"])
        XCTAssertTrue(TemplateForm.read(VaultEntry(), as: .secureNote).visibleRows.isEmpty)
        XCTAssertTrue(TemplateForm.read(VaultEntry(), as: .login).visibleRows.isEmpty, "Login keeps its own form")
    }

    /// 1Password-style names, matched without regard to case.
    func testOtherAppsNames() {
        let original = entry(["cardholder name": "Ada", "number": "4111111111111111", "expiry date": "08/2029", "verification number": "123"])
        XCTAssertEqual(original.category, .creditCard)
        let form = TemplateForm.read(original, as: .creditCard)
        XCTAssertEqual(value(form, "card.number"), "4111111111111111")
        XCTAssertEqual(value(form, "card.expires"), "08/29")
        XCTAssertEqual(value(form, "card.cvv"), "123")
    }

    func testFieldsTheFormHasNoRowForStayOtherFields() {
        let original = entry(["Card number": "4111111111111111", "Bank": "Example Bank"])
        let form = TemplateForm.read(original, as: .creditCard)
        XCTAssertEqual(EntryFields.custom(of: original, excluding: form.boundKeys).map(\.key), ["Bank"])
    }

    /// The editor writes the form first and then Other fields, which must not take the form's fields away.
    func testOtherFieldsApplyLeavesTheFormsFieldsAlone() {
        var item = VaultEntry()
        var form = TemplateForm.read(item, as: .creditCard)
        form.set("card.number", to: "4111111111111111")
        form.set("card.cvv", to: "123")
        form.write(into: &item)
        EntryFields.apply(websites: [], custom: [EditableField(name: "CVV", value: "999")], excluding: form.boundKeys, to: &item)
        XCTAssertEqual(item.value(for: "Card number"), "4111111111111111")
        XCTAssertEqual(item.value(for: "CVV"), "123")
        XCTAssertEqual(item.value(for: "CVV (2)"), "999", "a name the form has taken gets a number")
    }

    // MARK: Titles

    func testSuggestedTitles() {
        var card = TemplateForm.read(VaultEntry(), as: .creditCard)
        card.set("card.number", to: "4111111111111111")
        XCTAssertEqual(card.suggestedTitle, "Visa •••• 1111")
        card.set("card.number", to: "")
        card.set("card.holder", to: "Ada")
        XCTAssertEqual(card.suggestedTitle, "Credit Card")
        var person = TemplateForm.read(VaultEntry(), as: .identity)
        person.set("identity.first", to: "Ada")
        person.set("identity.last", to: "Lovelace")
        XCTAssertEqual(person.suggestedTitle, "Ada Lovelace")
        XCTAssertNil(TemplateForm.read(VaultEntry(), as: .password).suggestedTitle)
    }

    func testCardFace() {
        let original = entry(["card_cardholderName": "Ada", "card_number": "4111111111111111", "card_expMonth": "8", "card_expYear": "2029"])
        let face = CardFace(TemplateForm.read(original, as: .creditCard))
        XCTAssertEqual(face.network, .visa)
        XCTAssertEqual(face.lastFour, "1111")
        XCTAssertEqual(face.holder, "Ada")
        XCTAssertEqual(face.expires, "08/29")
    }
}

final class CategoryInferenceTests: XCTestCase {
    private func entry(_ fields: [String: String], username: String = "", password: String = "", url: String = "") -> VaultEntry {
        var entry = VaultEntry()
        entry.username = username
        entry.password = password
        entry.url = url
        for (key, value) in fields { entry.setValue(value, for: key) }
        return entry
    }

    func testStrongCardAndIdentityFieldsWinOverALogin() {
        XCTAssertEqual(entry(["card_number": "4111"], username: "ada", url: "https://bank.example").category, .creditCard)
        XCTAssertEqual(entry(["CVV": "123"], username: "ada").category, .creditCard)
        XCTAssertEqual(entry(["identity_email": "a@b.c"], username: "ada").category, .identity)
        XCTAssertEqual(entry(["Postal code": "SW1"], username: "ada").category, .identity)
    }

    /// Fields many logins carry do not turn a login or a password into an identity or a card.
    func testWeakFieldsComeAfterLoginsAndPasswords() {
        XCTAssertEqual(entry(["Email": "a@b.c"], username: "ada").category, .login)
        XCTAssertEqual(entry(["Email": "a@b.c"], password: "p").category, .password)
        XCTAssertEqual(entry(["PIN": "1234"], password: "p").category, .password)
        XCTAssertEqual(entry(["Expires": "08/29"], url: "https://x.test").category, .login)
        XCTAssertEqual(entry(["Email": "a@b.c", "Phone": "1"]).category, .identity)
        XCTAssertEqual(entry(["Expires": "08/29"]).category, .creditCard)
        XCTAssertEqual(entry(["Country": "UK"]).category, .identity)
    }

    /// 1Password exports put a section's name before each field's.
    func testNamesAfterASectionCount() {
        XCTAssertEqual(entry(["Credit Card Fields_cardholder name": "Ada"]).category, .creditCard)
        XCTAssertEqual(entry(["Identification_first name": "Ada"], username: "ada").category, .identity)
        XCTAssertEqual(entry(["Additional Details_PIN": "1"], password: "p").category, .password)
        XCTAssertEqual(entry(["login_email": "a@b.c"], username: "ada").category, .login)
    }

    func testEmptyFieldsDoNotCount() {
        XCTAssertEqual(entry(["Card number": ""], password: "p").category, .password)
    }
}

/// DESIGN.md, "Item editor": which fields sit side by side.
final class TemplateLineTests: XCTestCase {
    func ids(_ form: TemplateForm) -> [[String]] {
        form.lines.map { $0.rows.map(\.field.id) }
    }

    func testACardsLines() {
        XCTAssertEqual(ids(TemplateForm.read(VaultEntry(), as: .creditCard)), [["card.number"], ["card.expires", "card.cvv", "card.pin"], ["card.holder"]])
    }

    func testAnIdentitysLinesAndItsAddressHeading() {
        let form = TemplateForm.read(VaultEntry(), as: .identity)
        XCTAssertEqual(ids(form), [
            ["identity.first", "identity.last"], ["identity.birthday", "identity.phone"], ["identity.email"], ["identity.company"],
            ["identity.street"], ["identity.city", "identity.state", "identity.postal"], ["identity.country"],
        ])
        XCTAssertEqual(form.lines.map(\.section), [nil, nil, nil, nil, "Address", nil, nil])
        XCTAssertEqual(form.lines[5].weights, [1.4, 0.6, 1])
    }

    /// A whole address from Bitwarden takes the street's place, under the same heading; a username kept from a login
    /// comes last on its own.
    func testRowsAnImportFilledFindTheirPlace() {
        var entry = VaultEntry()
        entry.username = "ada"
        entry.setValue("1 Main St\nLondon", for: "identity_address")
        let form = TemplateForm.read(entry, as: .identity)
        XCTAssertEqual(form.lines.first { $0.section == "Address" }?.rows.map(\.field.id), ["identity.address"])
        XCTAssertEqual(form.lines.filter { $0.section == "Address" }.count, 1, "one heading for the address")
        XCTAssertEqual(form.lines.last?.rows.map(\.field.id), ["extra.username"])
    }

    func testTheLabelsTheFormsShow() {
        let card = TemplateForm.read(VaultEntry(), as: .creditCard)
        XCTAssertEqual(card.lines.flatMap(\.rows).map { $0.field.label.lowercased() }, ["card number", "expires", "cvv", "pin", "cardholder"])
        let identity = TemplateForm.read(VaultEntry(), as: .identity)
        XCTAssertEqual(identity.lines[5].rows.map { $0.field.label.lowercased() }, ["city", "state", "zip"])
    }
}

/// docs/UX.md, "A form for each kind of item": secrets inside a secure note.
final class NoteSecretsTests: XCTestCase {
    func note(_ notes: String, _ fields: [String: String] = [:]) -> VaultEntry {
        var entry = VaultEntry()
        entry.notes = notes
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) { entry.setValue(value, for: key, protected: true) }
        return entry
    }

    func testReadingPutsEachSecretInItsPlace() {
        let entry = note("name {S:Secret 1} and {S:Secret 2}.", ["Secret 1": "pinecone", "Secret 2": "tall-river"])
        let (text, spans) = NoteSecrets.read(entry)
        XCTAssertEqual(text, "name pinecone and tall-river.")
        XCTAssertEqual(spans.map { (text as NSString).substring(with: $0.range) }, ["pinecone", "tall-river"])
        XCTAssertEqual(spans.map(\.key), ["Secret 1", "Secret 2"])
        XCTAssertEqual(NoteSecrets.keys(in: entry), ["Secret 1", "Secret 2"])
    }

    /// A placeholder for a field the item does not have, or for a standard field, is only text.
    func testOnlyAFieldOfTheItemIsASecret() {
        let entry = note("{S:Missing} {S:Password} {S:Secret 1}", ["Secret 1": "x"])
        XCTAssertEqual(NoteSecrets.read(entry).text, "{S:Missing} {S:Password} x")
        XCTAssertEqual(NoteSecrets.keys(in: entry), ["Secret 1"])
    }

    /// An empty field has nothing to hide: its placeholder is text, and saving keeps both.
    func testAPlaceholderOfAnEmptyFieldStaysText() {
        var entry = note("code {S:Code}")
        entry.fields.append(VaultField(key: "Code", value: ""))
        let (text, spans) = NoteSecrets.read(entry)
        XCTAssertEqual(text, "code {S:Code}")
        XCTAssertTrue(spans.isEmpty)
        NoteSecrets.write(text: text, spans: spans, into: &entry)
        XCTAssertEqual(entry.notes, "code {S:Code}")
    }

    /// {S:Code} in two places stays one field when saved unchanged.
    func testAFieldUsedTwiceStaysOneField() {
        var entry = note("a {S:Code} b {S:Code}", ["Code": "4821"])
        let (text, spans) = NoteSecrets.read(entry)
        NoteSecrets.write(text: text, spans: spans, into: &entry)
        XCTAssertEqual(entry.notes, "a {S:Code} b {S:Code}")
        XCTAssertEqual(entry.fields.map(\.key).filter { $0 != "Notes" }, ["Code"])
        XCTAssertEqual(entry.value(for: "Code"), "4821")
    }

    /// The label of a secret is the words before it, never the secret before it on the line.
    func testALabelIsNeverAnotherSecret() {
        let entry = note("admin {S:Secret 1} {S:Secret 2}", ["Secret 1": "root", "Secret 2": "hunter2"])
        let (text, spans) = NoteSecrets.read(entry)
        XCTAssertEqual(NoteSecrets.label(of: spans[0], in: text, among: spans), "admin")
        XCTAssertEqual(NoteSecrets.label(of: spans[1], in: text, among: spans), "secret")
    }

    func testWritingNamesNewSecretsAndKeepsOldOnes() {
        var entry = note("old {S:Secret 1}", ["Secret 1": "first"])
        entry.setValue("taken", for: "Secret 2")
        let text = "old first new second"
        let spans = [NoteSecrets.Span(range: NSRange(location: 4, length: 5), key: "Secret 1"), NoteSecrets.Span(range: NSRange(location: 14, length: 6))]
        NoteSecrets.write(text: text, spans: spans, into: &entry)
        XCTAssertEqual(entry.notes, "old {S:Secret 1} new {S:Secret 3}", "Secret 2 is another field's name")
        XCTAssertEqual(entry.value(for: "Secret 3"), "second")
        XCTAssertEqual(entry.value(for: "Secret 2"), "taken")
        XCTAssertEqual(entry.fields.first { $0.key == "Secret 3" }?.protected, true)
    }

    func testASecretTakenOutRemovesItsField() {
        var entry = note("a {S:Secret 1} b {S:Secret 2}", ["Secret 1": "x", "Secret 2": "y"])
        NoteSecrets.write(text: "a x b y", spans: [NoteSecrets.Span(range: NSRange(location: 6, length: 1), key: "Secret 2")], into: &entry)
        XCTAssertEqual(entry.notes, "a x b {S:Secret 2}")
        XCTAssertEqual(entry.value(for: "Secret 1"), "")
        XCTAssertFalse(entry.fields.contains { $0.key == "Secret 1" })
    }

    func testReadThenWriteChangesNothing() {
        let entry = note("Wi-Fi\nname {S:Secret 1}\npassword {S:Secret 2}", ["Secret 1": "pinecone-guest", "Secret 2": "tall-river-38"])
        var written = entry
        let (text, spans) = NoteSecrets.read(entry)
        NoteSecrets.write(text: text, spans: spans, into: &written)
        XCTAssertEqual(written, entry)
    }

    func testTwoSecretsCannotShareAField() {
        var entry = note("{S:Secret 1}", ["Secret 1": "x"])
        let spans = [NoteSecrets.Span(range: NSRange(location: 0, length: 1), key: "Secret 1"), NoteSecrets.Span(range: NSRange(location: 2, length: 1), key: "Secret 1")]
        NoteSecrets.write(text: "x y", spans: spans, into: &entry)
        XCTAssertEqual(entry.notes, "{S:Secret 1} {S:Secret 2}")
        XCTAssertEqual(entry.value(for: "Secret 2"), "y")
    }

    func testMaskedAndLabels() {
        let entry = note("Guests:\nname {S:Secret 1}\nThe code is {S:Secret 2}", ["Secret 1": "pinecone", "Secret 2": "1234"])
        XCTAssertEqual(NoteSecrets.masked(entry), "Guests:\nname ••••••\nThe code is ••••••")
        let (text, spans) = NoteSecrets.read(entry)
        XCTAssertEqual(spans.map { NoteSecrets.label(of: $0, in: text) }, ["name", "secret"], "three words are a sentence, not a label")
    }

    func testANoteWithSecretsIsStillANote() {
        XCTAssertEqual(note("x {S:Secret 1}", ["Secret 1": "y"]).category, .secureNote)
    }
}
