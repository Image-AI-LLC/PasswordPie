import Foundation
import PasswordPieCore

// What the editor and the details need to know about an item's kind. docs/UX.md, "A form for each kind of item".

/// The form an existing item opens in. A Document has no form of its own and opens as a Secure Note.
func editorCategory(of entry: VaultEntry) -> ItemCategory {
    let category = entry.category
    return category == .document ? .secureNote : category
}

/// "New Item" while New Item's kinds are on show; "Edit Identity" otherwise, the kind and not the title, which is in
/// the window already. A Chrome login being saved is new to the database but has no kinds to choose from.
func editorWindowTitle(choosesKind: Bool, category: ItemCategory) -> String {
    choosesKind ? "New Item" : "Edit \(category.singularName)"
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
    _ entry: VaultEntry, category: ItemCategory, form: TemplateForm?, websites: [EditableField], custom: [EditableField], isNew: Bool,
    note: (text: String, spans: [NoteSecrets.Span])? = nil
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
    // A secure note's secrets are fields the note holds, not Other fields.
    let noteKeys = note == nil ? [] : NoteSecrets.keys(in: entry)
    EntryFields.apply(websites: websites, custom: custom, excluding: (form?.boundKeys ?? []).union(noteKeys), to: &entry)
    if let note { NoteSecrets.write(text: note.text, spans: note.spans, into: &entry) }
    if isNew, entry.title.trimmingCharacters(in: .whitespaces).isEmpty, let title = form?.suggestedTitle {
        entry.title = title
    }
    return entry
}

/// "Mar 14, 1991" for a birthday kept as 1991-03-14. Nil for anything else, which is shown as it was typed.
func birthdayDisplay(_ value: String) -> String? {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(identifier: "UTC")
    parser.dateFormat = "yyyy-MM-dd"
    guard let date = parser.date(from: value.trimmingCharacters(in: .whitespaces)) else { return nil }
    let shown = DateFormatter()
    shown.timeZone = TimeZone(identifier: "UTC")
    shown.dateStyle = .medium
    return shown.string(from: date)
}

/// Validation for the generic item editor's custom password-reminder interval.
enum EditorReminderValidation {
    static func issue(reminderVisible: Bool, changeEvery: Int, customDays: String) -> String? {
        guard reminderVisible, changeEvery == -1 else { return nil }
        let trimmed = customDays.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return "Enter custom reminder days (1–\(PasswordRotation.longestPeriod))"
        }
        guard let days = Int(trimmed), (1...PasswordRotation.longestPeriod).contains(days) else {
            return "Custom reminder must be a whole number of days from 1 to \(PasswordRotation.longestPeriod)"
        }
        return nil
    }

    static func showsInvalid(reminderVisible: Bool, changeEvery: Int, customDays: String, revealed: Bool) -> Bool {
        guard issue(reminderVisible: reminderVisible, changeEvery: changeEvery, customDays: customDays) != nil else {
            return false
        }
        return revealed || !customDays.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
