import AppKit
import PasswordPieCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: Editor (detached window)

private struct EditorHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct EditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var session: VaultSession
    var previewCustomReminder: (days: String, revealed: Bool, tooltip: Bool)? = nil
    @State private var showPassword = false
    @State private var otpInput = ""
    /// Why the last scan did not give a code, under the one-time password row.
    @State private var otpScanError = ""
    @State private var tagsInput = ""
    @State private var keepSeparate = false
    @State private var confirmSplit = false
    @State private var loaded = false
    /// The websites after the main one, and the fields with no row of their own, as rows. They go into the item on Save.
    @State private var websites: [EditableField] = []
    @State private var fields: [EditableField] = []
    /// Form inputs an import saved without a name. Listed apart and folded, so they can be removed together.
    @State private var unnamed: [EditableField] = []
    @State private var unnamedOpen = false
    @State private var revealed: Set<UUID> = []
    @State private var confirmRemoveAll = false
    /// Days between password changes: 0 is Never, -1 is Custom with `customDays`.
    @State private var changeEvery = 0
    @State private var customDays = ""
    @State private var validationRevealed = false
    @State private var hoveringSave = false
    @State private var resetLink = ""

    init(session: VaultSession, previewCustomReminder: (days: String, revealed: Bool, tooltip: Bool)? = nil) {
        self.session = session
        self.previewCustomReminder = previewCustomReminder
        if let preview = previewCustomReminder {
            _changeEvery = State(initialValue: -1)
            _customDays = State(initialValue: preview.days)
            _validationRevealed = State(initialValue: preview.revealed)
        }
    }
    /// The row Add Website or Add Field just made, which takes the keyboard.
    @State private var added: UUID?
    /// One form per kind, read from the item when first shown. Switching kinds keeps what was typed in each.
    @State private var forms: [ItemCategory: TemplateForm] = [:]
    /// Secret form rows (CVV, PIN) shown with the eye.
    @State private var revealedRows: Set<String> = []
    /// A secure note's text and its secrets.
    @StateObject private var note = SecretNoteModel()
    /// The form's height, which the window follows.
    @State private var contentHeight: CGFloat = 480
    /// A card, identity or password shows the one-time password once it has one or Add One-Time Password was clicked.
    @State private var showsOneTimePassword = false
    /// Whether the form has the rows a kind has: websites and merging only for a login. docs/UX.md, "A form for each kind of item".
    private var sections: EditorSections { EditorSections(session.editingCategory) }

    private var dark: Bool { colorScheme == .dark }

    private var reminderIssue: String? {
        EditorReminderValidation.issue(reminderVisible: sections.reminder, changeEvery: changeEvery, customDays: customDays)
    }

    private var showsInvalidCustomDays: Bool {
        EditorReminderValidation.showsInvalid(
            reminderVisible: sections.reminder, changeEvery: changeEvery, customDays: customDays, revealed: validationRevealed
        )
    }

    private var validationIssues: [String] {
        reminderIssue.map { [$0] } ?? []
    }

    private var saveTooltipText: String? {
        guard !session.editorSaving else { return nil }
        return formValidationTooltipText(messages: validationIssues)
    }

    private var showingSaveTooltip: Bool {
        (hoveringSave || previewCustomReminder?.tooltip == true) && saveTooltipText != nil
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if session.editingChoosesKind {
                            KindStrip(selection: session.editingCategory, choose: choose).padding(.bottom, 18)
                        }
                        if sections.loginRows { loginBody } else { formBody }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 18)
                    .background(GeometryReader { Color.clear.preference(key: EditorHeightKey.self, value: $0.size.height) })
                }
                // As tall as the form, up to what the screen has room for.
                .frame(height: min(contentHeight, maxBodyHeight))
                // The file is being written: nothing typed now would be in it.
                .disabled(session.editorSaving)
                .opacity(session.editorSaving ? 0.5 : 1)
                footer(proxy: proxy)
            }
            .frame(width: 450)
            .tint(Palette.brandAccent)
            .overlay(alignment: .bottomTrailing) {
                if showingSaveTooltip {
                    FormValidationTooltip(messages: validationIssues)
                        .padding(.trailing, 20)
                        .padding(.bottom, 48)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeOut(duration: 0.12), value: showingSaveTooltip)
            .onChange(of: session.editorSaving) { _, saving in
                if saving { hoveringSave = false }
            }
            .onChange(of: changeEvery) { _, _ in
                if loaded { validationRevealed = false }
            }
            .onPreferenceChange(EditorHeightKey.self) { contentHeight = ceil($0) }
            .alert("Split these accounts?", isPresented: $confirmSplit) {
                Button("Split") { session.splitEditing() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This restores the accounts from before the merge. They will not auto-merge again.")
            }
            .alert("Remove all \(unnamed.count) unnamed form fields?", isPresented: $confirmRemoveAll) {
                Button("Remove All", role: .destructive) { unnamed = [] }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They are removed when you save.")
            }
            .onAppear {
                guard !loaded, let entry = session.editing else { return }
                let category = session.editingCategory
                forms = [category: TemplateForm.read(entry, as: category)]
                if category == .secureNote { note.load(entry) }
                otpInput = entry.otp
                showsOneTimePassword = !entry.otp.isEmpty
                tagsInput = entry.tagList.filter { $0.caseInsensitiveCompare("Favorite") != .orderedSame }.joined(separator: ", ")
                keepSeparate = EntryMerge.keepsSeparate(entry)
                websites = EntryFields.websites(of: entry)
                let noteKeys = category == .secureNote ? NoteSecrets.keys(in: entry) : []
                let custom = EntryFields.custom(of: entry, excluding: (forms[category]?.boundKeys ?? []).union(noteKeys))
                fields = custom.filter { !EntryFields.isUnnamed($0.name) }
                unnamed = custom.filter { EntryFields.isUnnamed($0.name) }
                if previewCustomReminder == nil {
                    let days = PasswordRotation.period(of: entry) ?? 0
                    changeEvery = days == 0 || PasswordRotation.presets.contains(days) ? days : -1
                    customDays = changeEvery == -1 ? String(days) : ""
                }
                resetLink = PasswordRotation.resetLink(of: entry)
                loaded = true
            }
        }
    }

    private var maxBodyHeight: CGFloat {
        min(720, (NSScreen.main?.visibleFrame.height ?? 900) - 160)
    }

    /// A hairline, then Move to Trash on the left and Cancel and Save on the right.
    private func footer(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Palette.text(dark: dark).opacity(0.10)).frame(height: 1).padding(.horizontal, 20)
            HStack(spacing: 10) {
                if !session.editingIsNew {
                    Button("Move to Trash", role: .destructive) { session.deleteEditing() }
                        .buttonStyle(FormQuietButtonStyle())
                }
                if !session.editorError.isEmpty {
                    Text(session.editorError)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.error(dark: dark))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(session.editorError)
                }
                Spacer()
                if session.editorSaving {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
                Button("Cancel") { session.cancelEditing() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(FormQuietButtonStyle())
                Button(session.editorSaving ? "Saving…" : "Save") { commit(proxy: proxy) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(FormPrimaryButtonStyle())
                    .accessibilityHint(saveTooltipText ?? "")
                    .onHover { hoveringSave = $0 }
            }
            .disabled(session.editorSaving)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }

    /// A login's form, as it has always been.
    private var loginBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            identity
            mainCard
            reminderCard
            otherFieldsCard
            if !unnamed.isEmpty { unnamedFieldsCard }
            notesCard
            EditorCard {
                EditorRow(label: "Tags") { EditorField(placeholder: "Comma separated", text: $tagsInput) }
            }
            mergeCard
        }
    }

    // MARK: Sections

    /// The site icon, the title, and the favorite star.
    private var identity: some View {
        HStack(spacing: 4) {
            SiteIconView(host: websiteHost(forWebsite: session.editing?.url ?? ""), title: session.editing?.title ?? "", side: 28)
            EditorField(placeholder: "Title", text: binding(\.title), size: 16, weight: .semibold)
            Button { session.editing?.favorite.toggle() } label: {
                Image(systemName: favoriteBinding.wrappedValue ? "star.fill" : "star")
                    .foregroundStyle(favoriteBinding.wrappedValue ? Palette.favorite : Palette.secondaryText(dark: dark))
            }
            .buttonStyle(.borderless)
            .frame(width: EditorMetrics.action)
            .help(favoriteBinding.wrappedValue ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityLabel("Favorite")
            .accessibilityAddTraits(favoriteBinding.wrappedValue ? .isSelected : [])
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
    }

    private var mainCard: some View {
        EditorCard {
            EditorRow(label: "Username") { EditorField(placeholder: "", text: binding(\.username)) }
            EditorDivider()
            EditorRow(label: "Password") {
                EditorField(placeholder: "", text: binding(\.password), secure: !showPassword, mono: showPassword)
                EditorIconButton(symbol: showPassword ? "eye.slash" : "eye", label: showPassword ? "Hide Password" : "Show Password") {
                    showPassword.toggle()
                }
                Button("Generate") { session.editing?.password = PasswordGenerator.generate(CharacterRecipe()) }
                    .controlSize(.small)
                    .padding(.leading, 6)
            }
            EditorDivider()
            oneTimePasswordRow
            EditorDivider()
            EditorRow(label: "Website") {
                EditorField(placeholder: "https://", text: binding(\.url))
                if !websites.isEmpty {
                    EditorIconButton(symbol: "minus.circle", label: "Remove Website") {
                        session.editing?.url = websites.removeFirst().value
                    }
                }
            }
            ForEach($websites) { $website in
                EditorRow(label: "") {
                    EditorField(placeholder: "https://", text: $website.value, takesKeyboard: added == website.id)
                    EditorIconButton(symbol: "minus.circle", label: "Remove Website") {
                        websites.removeAll { $0.id == website.id }
                    }
                }
            }
            EditorDivider()
            EditorAddRow(title: "Add Website") {
                let row = EditableField()
                added = row.id
                websites.append(row)
            }
        }
    }

    /// How often this password has to change, and where. docs/UX.md, "A reminder to change a password".
    private var reminderCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditorSectionLabel(title: "Password reminder")
            EditorCard {
                EditorRow(label: "Change every") {
                    Picker("Change every", selection: $changeEvery) {
                        Text("Never").tag(0)
                        ForEach(PasswordRotation.presets, id: \.self) { days in
                            Text(days == 365 ? "1 year" : "\(days) days").tag(days)
                        }
                        Text("Custom…").tag(-1)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .padding(.leading, 2)
                    if changeEvery == -1 {
                        EditorField(placeholder: "90", text: $customDays, invalid: showsInvalidCustomDays).frame(width: 56)
                        Text("days")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText(dark: dark))
                            .padding(.leading, 4)
                    }
                    Spacer(minLength: 0)
                }
                if showsInvalidCustomDays, let issue = reminderIssue {
                    Text("\(issue).")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.error(dark: dark))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                }
                if changeEvery != 0 {
                    EditorDivider()
                    EditorRow(label: "Reset link") {
                        EditorField(placeholder: "The page where you change it", text: $resetLink)
                    }
                }
            }
        }
        .id("reminder")
    }

    /// The period the rows say: nil for Never, or for a Custom that is not a number of days.
    private var chosenPeriod: Int? {
        switch changeEvery {
        case 0: return nil
        case -1: return Int(customDays.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        default: return changeEvery
        }
    }

    /// Every field with no row above, except the unnamed form fields.
    private var otherFieldsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditorSectionLabel(title: "Other fields")
            EditorCard {
                ForEach($fields) { $field in
                    fieldRow($field) { fields.removeAll { $0.id == field.id } }
                    EditorDivider()
                }
                EditorAddRow(title: "Add Field") {
                    let row = EditableField()
                    added = row.id
                    fields.append(row)
                }
            }
        }
    }

    /// What an import left behind. One line until opened; Remove All is inside, with the rows it removes.
    private var unnamedFieldsCard: some View {
        EditorCard {
            HStack(spacing: 6) {
                Button { unnamedOpen.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: unnamedOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.secondaryText(dark: dark))
                            .frame(width: 12)
                        Text("Unnamed form fields").font(.system(size: 13))
                        Text("\(unnamed.count)").font(.system(size: 13)).foregroundStyle(Palette.secondaryText(dark: dark).opacity(0.75))
                        Spacer(minLength: 12)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Form inputs that had no name when an import saved them.")
                .accessibilityLabel("Unnamed form fields, \(unnamed.count)")
                .accessibilityValue(unnamedOpen ? "Open" : "Closed")
                if unnamedOpen {
                    Button("Remove All…") { confirmRemoveAll = true }.controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: EditorMetrics.row)
            if unnamedOpen {
                ForEach($unnamed) { $field in
                    EditorDivider()
                    fieldRow($field) { unnamed.removeAll { $0.id == field.id } }
                }
            }
        }
    }

    /// A field's name, its value, the eye of a protected one, and its remove button.
    private func fieldRow(_ field: Binding<EditableField>, remove: @escaping () -> Void) -> some View {
        let id = field.wrappedValue.id
        let protected = field.wrappedValue.protected
        let name = field.wrappedValue.name
        return HStack(spacing: 0) {
            EditorField(placeholder: "Name", text: field.name, size: 12, secondary: true, takesKeyboard: added == id)
                .frame(width: EditorMetrics.label + 6)
            EditorField(placeholder: "Value", text: field.value, secure: protected && !revealed.contains(id), mono: protected)
            if protected {
                EditorIconButton(symbol: revealed.contains(id) ? "eye.slash" : "eye", label: "Show \(name)") {
                    revealed.formSymmetricDifference([id])
                }
            }
            EditorIconButton(symbol: "minus.circle", label: "Remove \(name)", action: remove)
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .frame(height: EditorMetrics.row)
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditorSectionLabel(title: "Notes")
            EditorCard {
                TextEditor(text: binding(\.notes))
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .frame(height: 58)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .accessibilityLabel("Notes")
            }
        }
    }

    /// Where a merged item is split, and whether this item may be merged at all.
    private var mergeCard: some View {
        EditorCard {
            if let entry = session.editing, EntryMerge.partCount(entry) >= 2 {
                EditorRow(label: nil) {
                    Text("Merged from \(EntryMerge.partCount(entry)) accounts")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                    Spacer()
                    Button("Split…") { confirmSplit = true }
                        .controlSize(.small)
                        .help("Restores the accounts from before the merge and keeps them separate.")
                }
                EditorDivider()
            }
            EditorRow(label: nil) {
                Toggle(isOn: Binding(get: { !keepSeparate }, set: { keepSeparate = !$0 })) {
                    Text("Merge with matching accounts")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Accounts with the same website, username and password become one item.")
            }
        }
    }

    // MARK: Kinds and their forms (docs/UX.md, "A form for each kind of item")

    /// Shows a kind's form, read from the item the first time. What was typed in each kind's form stays with it.
    private func choose(_ kind: ItemCategory) {
        guard let entry = session.editing else { return }
        if forms[kind] == nil { forms[kind] = TemplateForm.read(entry, as: kind) }
        if kind == .secureNote, !note.loaded { note.load(entry) }
        validationRevealed = false
        session.editingCategory = kind
    }

    private var form: TemplateForm? { forms[session.editingCategory] }

    private var titlePlaceholder: String {
        switch session.editingCategory {
        case .creditCard: return form?.suggestedTitle ?? "Credit Card"
        case .identity: return form?.suggestedTitle ?? "Name"
        default: return "Title"
        }
    }

    /// A card's, identity's, note's or password's form: labels above white fields (DESIGN.md, "Item editor").
    private var formBody: some View {
        let category = session.editingCategory
        return VStack(alignment: .leading, spacing: 0) {
            FormTitleRow(kind: category, title: binding(\.title), placeholder: titlePlaceholder)
            if category == .secureNote {
                SecretNoteToolbar(model: note).padding(.top, 14)
                VStack(alignment: .leading, spacing: 5) {
                    FormLabel(text: "note")
                    SecretNoteEditor(model: note, height: 268)
                        .modifier(FormBox(focused: note.focused, height: 268))
                }
                .padding(.top, 20)
            } else {
                formLines.padding(.top, 20)
            }
            VStack(alignment: .leading, spacing: FormMetrics.gap) {
                ForEach($fields) { $field in
                    FormCustomField(field: $field, takesKeyboard: added == field.id) { fields.removeAll { $0.id == field.id } }
                }
                if !unnamed.isEmpty { unnamedFieldsCard }
                // A note offers no Add One-Time Password, but one it already has stays editable.
                if showsOneTimePassword || !otpInput.isEmpty { stackedOneTimePassword }
                if category != .secureNote { FormTextArea(label: "notes", text: binding(\.notes)) }
                if category != .secureNote || !tagsInput.isEmpty {
                    FormTextField(label: "tags", placeholder: "Comma separated", text: $tagsInput)
                }
                if sections.reminder { stackedReminder }
            }
            .padding(.top, FormMetrics.gap)
            if category != .secureNote {
                HStack(spacing: 18) {
                    FormAddButton(title: "Add Field") {
                        let row = EditableField()
                        added = row.id
                        fields.append(row)
                    }
                    if !showsOneTimePassword, otpInput.isEmpty {
                        FormAddButton(title: "Add One-Time Password") { showsOneTimePassword = true }
                    }
                }
                .padding(.top, 16)
            }
        }
    }

    /// The template's lines: fields side by side where the template pairs them, a heading where a section starts.
    private var formLines: some View {
        let lines = form?.lines ?? []
        return VStack(alignment: .leading, spacing: FormMetrics.gap) {
            ForEach(Array(lines.enumerated()), id: \.element.rows.first?.id) { index, line in
                VStack(alignment: .leading, spacing: 8) {
                    if let section = line.section { FormSectionLabel(text: section).padding(.top, index == 0 ? 0 : 10) }
                    let widths = formWidths(line.weights)
                    HStack(alignment: .top, spacing: FormMetrics.gap) {
                        ForEach(Array(line.rows.enumerated()), id: \.element.id) { position, row in
                            templateField(row).frame(width: widths[position])
                        }
                    }
                }
            }
        }
    }

    private func formBinding(_ id: String, transform: @escaping (String) -> String = { $0 }) -> Binding<String> {
        Binding(
            get: { form?.value(id) ?? "" },
            set: { forms[session.editingCategory]?.set(id, to: transform($0)) }
        )
    }

    @ViewBuilder
    private func templateField(_ row: TemplateRow) -> some View {
        let id = row.field.id
        let label = row.field.label
        let shown = revealedRows.contains(id)
        switch row.field.kind {
        case .cardNumber:
            let number = form?.value(id) ?? ""
            VStack(alignment: .leading, spacing: 4) {
                FormTextField(
                    label: label,
                    placeholder: "1234 5678 9012 3456",
                    text: Binding(
                        get: { CardNumber.formatted(form?.value(id) ?? "") },
                        set: { forms[session.editingCategory]?.set(id, to: CardNumber.formatted($0)) }
                    ),
                    mono: true
                ) {
                    if let network = CardNetwork.detect(number) { CardNetworkBadge(network: network) }
                }
                if CardNumber.looksMistyped(number) {
                    Text("This number doesn't look like a card number. Check it for typos.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 2)
                }
            }
        case .expiry:
            FormTextField(label: label, placeholder: "MM/YY", text: formBinding(id, transform: CardExpiry.typed), mono: true)
        case .secret:
            FormTextField(label: label, text: formBinding(id), secure: !shown, mono: true) {
                if row.slot == .standard(.password) {
                    EditorIconButton(symbol: "dice", label: "Generate Password") {
                        forms[session.editingCategory]?.set(id, to: PasswordGenerator.generate(CharacterRecipe()))
                        revealedRows.insert(id)
                    }
                }
                FormEyeButton(shown: shown, label: label) { revealedRows.formSymmetricDifference([id]) }
            }
        case .multiline:
            FormTextArea(label: label, text: formBinding(id), height: 68)
        case .date:
            FormTextField(label: label, placeholder: "Mar 14, 1991", text: formBinding(id))
        case .phone:
            FormTextField(label: label, text: formBinding(id), mono: true)
        case .text, .email:
            FormTextField(label: label, text: formBinding(id))
        }
    }

    /// The one-time password as a stacked field.
    private var stackedOneTimePassword: some View {
        VStack(alignment: .leading, spacing: 5) {
            FormLabel(text: "one-time password")
            otpControls
                .padding(.leading, 4)
                .padding(.trailing, 8)
                .modifier(FormBox(focused: false))
            otpNotes.padding(.leading, -10)
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            readDrop(providers)
            return true
        }
        .onChange(of: otpInput) { _, _ in otpScanError = "" }
    }

    /// A password item's reminder, stacked.
    private var stackedReminder: some View {
        VStack(alignment: .leading, spacing: 5) {
            FormLabel(text: "change password every", invalid: showsInvalidCustomDays)
            HStack(spacing: 8) {
                Picker("Change every", selection: $changeEvery) {
                    Text("Never").tag(0)
                    ForEach(PasswordRotation.presets, id: \.self) { days in
                        Text(days == 365 ? "1 year" : "\(days) days").tag(days)
                    }
                    Text("Custom…").tag(-1)
                }
                .labelsHidden()
                .fixedSize()
                if changeEvery == -1 {
                    EditorField(placeholder: "90", text: $customDays, invalid: showsInvalidCustomDays).frame(width: 56)
                    Text("days").font(.system(size: 12)).foregroundStyle(Palette.secondaryText(dark: dark))
                }
                Spacer(minLength: 0)
            }
            if showsInvalidCustomDays, let issue = reminderIssue {
                Text("\(issue).")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.error(dark: dark))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if changeEvery != 0 {
                FormTextField(label: "reset link", placeholder: "The page where you change it", text: $resetLink).padding(.top, 7)
            }
        }
        .id("reminder")
    }

    // MARK: One-time password

    /// The field, its QR button, what went wrong with the last scan, and the current code once there is one.
    private var oneTimePasswordRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            EditorRow(label: "One-time password") { otpControls }
            otpNotes
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            readDrop(providers)
            return true
        }
        .onChange(of: otpInput) { _, _ in otpScanError = "" }
    }

    /// The field and its QR button.
    private var otpControls: some View {
        HStack(spacing: 0) {
            OTPInputField(text: $otpInput, placeholder: "Secret or otpauth:// link") { pasteboard in
                guard OTPInputScanner.holdsOnlyAnImage(pasteboard) else { return false }
                apply(OTPInputScanner.scan(pasteboard: pasteboard))
                return true
            }
            .padding(.horizontal, 6)
            Menu {
                Button("Scan Clipboard") { apply(OTPInputScanner.scan(pasteboard: .general)) }
                Button("Choose Image…") { chooseQRImage() }
            } label: {
                Image(systemName: "qrcode.viewfinder")
            } primaryAction: {
                apply(OTPInputScanner.scan(pasteboard: .general))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Scan a QR code from the clipboard. Take a screenshot of it with ⌃⇧⌘4 first.")
            .accessibilityLabel("Scan QR Code")
        }
    }

    /// What went wrong with the last scan, and the current code once there is one.
    @ViewBuilder
    private var otpNotes: some View {
        if !otpScanError.isEmpty {
            Text(otpScanError)
                .font(.caption)
                .foregroundStyle(Palette.error(dark: colorScheme == .dark))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        if let draft = otpDraft {
            OneTimeCodePreview(session: session, premium: session.premium, draft: draft)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
        }
    }

    /// The item as it would be saved with what the field holds now, for the code preview.
    private var otpDraft: VaultEntry? {
        guard var entry = session.editing else { return nil }
        entry.otp = editorOTPValue(otpInput, title: entry.title, username: entry.username)
        return entry
    }

    /// A scan fills the field, and an empty title or username from the QR code. A failure says why under the row.
    private func apply(_ outcome: OTPScanOutcome) {
        switch outcome {
        case .scanned(let scan):
            otpInput = scan.uri
            if session.editing?.title.isEmpty == true, !scan.issuer.isEmpty { session.editing?.title = scan.issuer }
            if session.editing?.username.isEmpty == true, !scan.account.isEmpty { session.editing?.username = scan.account }
            // After `otpInput` changed, which clears the message.
            DispatchQueue.main.async { otpScanError = "" }
        case .failed(let text):
            DispatchQueue.main.async { otpScanError = text }
        }
    }

    private func chooseQRImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a picture of the QR code"
        let response = AppDelegate.shared?.keepOpen { panel.runModal() } ?? panel.runModal()
        guard response == .OK, let url = panel.url else { return }
        apply(OTPInputScanner.scan(fileURL: url))
    }

    /// An image file from Finder, or an image dragged from another app.
    private func readDrop(_ providers: [NSItemProvider]) {
        guard let provider = providers.first else { return }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async { apply(url.map(OTPInputScanner.scan(fileURL:)) ?? .failed(OTPInputScanner.unreadableImage)) }
            }
        } else if provider.canLoadObject(ofClass: NSImage.self) {
            _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                let image = image as? NSImage
                DispatchQueue.main.async { apply(image.map(OTPInputScanner.scan(image:)) ?? .failed(OTPInputScanner.unreadableImage)) }
            }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<VaultEntry, String>) -> Binding<String> {
        Binding(
            get: { session.editing?[keyPath: keyPath] ?? "" },
            set: { session.editing?[keyPath: keyPath] = $0 }
        )
    }

    private var favoriteBinding: Binding<Bool> {
        Binding(get: { session.editing?.favorite ?? false }, set: { session.editing?.favorite = $0 })
    }

    /// A bare Base32 secret becomes an otpauth URL, the form KeePassXC stores in the `otp` field.
    private func commit(proxy: ScrollViewProxy) {
        guard var entry = session.editing else { return }
        if reminderIssue != nil {
            validationRevealed = true
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo("reminder", anchor: .center)
            }
            return
        }
        validationRevealed = false
        entry.otp = editorOTPValue(otpInput, title: entry.title, username: entry.username)
        let favorite = entry.favorite
        var tags = tagsInput.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        tags.removeAll { $0.caseInsensitiveCompare("Favorite") == .orderedSame }
        entry.tags = tags.joined(separator: ",")
        entry.favorite = favorite
        EntryMerge.setKeepSeparate(keepSeparate, on: &entry)
        entry = editorSave(
            entry, category: session.editingCategory, form: forms[session.editingCategory],
            websites: websites, custom: fields + unnamed, isNew: session.editingIsNew,
            note: session.editingCategory == .secureNote ? note.current : nil
        )
        if sections.reminder {
            PasswordRotation.setPeriod(chosenPeriod, on: &entry)
            PasswordRotation.setResetLink(chosenPeriod == nil ? "" : resetLink, on: &entry)
        } else if session.editingIsNew {
            PasswordRotation.setPeriod(nil, on: &entry)
            PasswordRotation.setResetLink("", on: &entry)
        }
        session.saveEditing(entry)
    }
}

// MARK: Editor rows (DESIGN.md, "Item editor")

enum EditorMetrics {
    static let row: CGFloat = 30
    /// The label column. A value's text starts 6 pt after it, inside its field.
    static let label: CGFloat = 122
    /// One slot of the action column at the end of a row.
    static let action: CGFloat = 20
}

/// The small name over a card that has no label column of its own.
struct EditorSectionLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    var title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.secondaryText(dark: colorScheme == .dark))
            .padding(.leading, 12)
            .accessibilityAddTraits(.isHeader)
    }
}

struct EditorCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.card(dark: colorScheme == .dark)))
    }
}

struct EditorDivider: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.horizontal, 12)
    }
}

/// A label in the label column, then the value and the row's actions. An empty label keeps the column; nil gives it up.
struct EditorRow<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var label: String?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) {
            if let label {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText(dark: colorScheme == .dark))
                    .lineLimit(1)
                    .frame(width: EditorMetrics.label, alignment: .leading)
            }
            content
        }
        .padding(.leading, 12)
        .padding(.trailing, label == nil ? 12 : 8)
        .frame(minHeight: EditorMetrics.row)
    }
}

/// A plain text field that shows the focus outline only while it has the keyboard.
struct EditorField: View {
    @Environment(\.colorScheme) private var colorScheme
    var placeholder: String
    @Binding var text: String
    var secure = false
    var mono = false
    var size: CGFloat = 13
    var weight: Font.Weight = .regular
    var secondary = false
    var invalid = false
    /// True for a row that was just added: it takes the keyboard when it appears.
    var takesKeyboard = false
    @FocusState private var focused: Bool

    var body: some View {
        let dark = colorScheme == .dark
        let stroke = invalid ? Palette.error(dark: dark) : Palette.focus(dark: dark)
        Group {
            if secure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: size, weight: weight, design: mono ? .monospaced : .default))
        .foregroundStyle(secondary ? Palette.secondaryText(dark: dark) : Palette.text(dark: dark))
        .focused($focused)
        .padding(.horizontal, 6)
        .frame(height: size > 13 ? 26 : 22)
        .background(RoundedRectangle(cornerRadius: 5).fill(focused ? Palette.surface(dark: dark) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(stroke, lineWidth: 1.5).opacity(invalid || focused ? 1 : 0))
        .onAppear { if takesKeyboard { focused = true } }
    }
}

/// One slot of a row's action column: show, remove.
struct EditorIconButton: View {
    @Environment(\.colorScheme) private var colorScheme
    var symbol: String
    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText(dark: colorScheme == .dark))
                .frame(width: EditorMetrics.action, height: EditorMetrics.action)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The quiet last row of a list: a plus and what it adds, in the value column.
struct EditorAddRow: View {
    @Environment(\.colorScheme) private var colorScheme
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium))
                Text(title).font(.system(size: 12))
                Spacer()
            }
            .foregroundStyle(Palette.secondaryText(dark: colorScheme == .dark))
            .padding(.leading, 12 + EditorMetrics.label + 6)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The one-time password field. A text field cannot paste a picture, so ⌘V with only an image on the clipboard goes to
/// `pasteImage` instead, while this field is being edited. True from it means the paste was handled.
struct OTPInputField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var pasteImage: (NSPasteboard) -> Bool

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        // Drawn like the editor's other fields: no bezel, no background.
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .left
        field.lineBreakMode = .byTruncatingMiddle
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("One-time password")
        context.coordinator.field = field
        context.coordinator.install()
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        coordinator.remove()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OTPInputField
        weak var field: NSTextField?
        private var monitor: Any?

        init(_ parent: OTPInputField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field else { return }
            parent.text = field.stringValue
        }

        func install() {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let field = self.field, field.currentEditor() != nil, event.window === field.window,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "v" else { return event }
                return self.parent.pasteImage(.general) ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// The code the editor's field would give, under it. Two-step codes are free in both channels.
private struct OneTimeCodePreview: View {
    @ObservedObject var session: VaultSession
    @ObservedObject var premium: PremiumStore
    var draft: VaultEntry

    var body: some View {
        let access = session.oneTimeCodeAccess(for: draft)
        if access != .noCode {
            HStack(spacing: 8) {
                OneTimeCodeView(access: access)
                if access == .locked {
                    SplitActionButton(title: FieldAction.upgrade.title, prominence: .primary, weight: .semibold, items: []) { session.requestPremium() }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
