import PasswordPieCore

// What the editor and the details need to know about an item's kind. docs/UX.md, "A form for each kind of item".

/// The form an existing item opens in. A Document has no form of its own and opens as a Secure Note.
func editorCategory(of entry: VaultEntry) -> ItemCategory {
    let category = entry.category
    return category == .document ? .secureNote : category
}

/// "New Credit Card" for a new item still without a title; "Edit Visa" once it has one. A Chrome login being saved is
/// new to the database but already has a name.
func editorWindowTitle(isNew: Bool, title: String, category: ItemCategory) -> String {
    isNew && title.isEmpty ? "New \(category.singularName)" : "Edit \(title)"
}

/// The SF Symbol of a kind, as the menu shows it.
func categorySymbol(_ category: ItemCategory) -> String {
    switch category {
    case .login: return "lock.square.fill"
    case .secureNote: return "note.text"
    case .creditCard: return "creditcard.fill"
    case .identity: return "person.crop.rectangle.fill"
    case .password: return "key.fill"
    case .document: return "doc.fill"
    }
}

/// Which of the editor's shared groups a kind's form has.
struct EditorSections: Equatable {
    var loginRows: Bool
    var websites: Bool
    var reminder: Bool
    var merge: Bool
    var tallNotes: Bool

    init(_ category: ItemCategory) {
        loginRows = category == .login
        websites = category == .login
        reminder = category == .login || category == .password
        merge = category == .login
        tallNotes = category == .secureNote || category == .document
    }
}

/// The item the editor saves: the form's rows first, then the websites and Other fields, which leave the form's fields
/// alone and cannot take their names. A new item keeps only the username, password and website its form shows, so what
/// was typed in the Login form before switching to Credit Card is not saved out of sight. A new card or identity saved
/// without a title is named from the form.
func editorSave(
    _ entry: VaultEntry, category: ItemCategory, form: TemplateForm?, websites: [EditableField], custom: [EditableField], isNew: Bool
) -> VaultEntry {
    var entry = entry
    var websites = websites
    if isNew, category != .login {
        entry.username = ""
        entry.url = ""
        entry.password = ""
        websites = []
    }
    form?.write(into: &entry)
    EntryFields.apply(websites: websites, custom: custom, excluding: form?.boundKeys ?? [], to: &entry)
    if isNew, entry.title.trimmingCharacters(in: .whitespaces).isEmpty, let title = form?.suggestedTitle {
        entry.title = title
    }
    return entry
}
