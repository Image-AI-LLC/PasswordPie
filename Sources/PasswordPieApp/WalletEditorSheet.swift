import AppKit
import PasswordPieCore
import SwiftUI

/// Immutable until the last owner (editor or background encryption task) releases it.
/// Sharing this owner rather than copying Data keeps the final wipe on the original bytes.
private final class WalletDraftKey: @unchecked Sendable {
    private var bytes: Data

    init(_ bytes: Data) { self.bytes = bytes }

    func address() throws -> String { try Secp256k1.address(privateKey: bytes) }

    func encrypt(password: String, address: String) throws -> String {
        try Web3Keystore.encrypt(privateKey: bytes, password: password, address: address)
    }

    deinit { Secp256k1.wipe(&bytes) }
}

/// This editor never binds key material to the ordinary item form. The only key field
/// written into an entry is a protected v3 keystore, including on a failed save and retry.
@MainActor
final class WalletEditorModel: ObservableObject {
    enum Source { case generate, paste }
    enum Field: Hashable {
        case title
        case network
        case privateKey
        case currentPassword
        case password
        case confirmation
        case limit
    }
    struct ValidationIssue: Equatable {
        let fields: Set<Field>
        let message: String
    }
    // Password is only for quick-sign binding; the flag also covers creation, raises and rotation.
    typealias Save = (VaultEntry, String?, Bool, @escaping (String?) -> Void) -> Void

    static let networks = ["Ethereum", "Polygon", "Base", "Arbitrum", "Optimism"]
    private let entry: VaultEntry?
    private let original: CryptoWallet?
    private var key: WalletDraftKey?
    private let draftID = UUID()
    private var encryptedDraft: String?
    private var closed = false

    @Published var title = ""
    @Published var network = "Ethereum"
    @Published var limit = CryptoWallet.dollars(CryptoWallet.defaultDailyLimitMicros)
    @Published var password = ""
    @Published var confirmation = ""
    @Published var currentPassword = ""
    @Published var changingPassword = false {
        didSet {
            if !changingPassword { password = ""; confirmation = "" }
            if !requiresCurrent { currentPassword = "" }
        }
    }
    @Published var quickSign = false
    @Published var hasLocalBinding = false {
        didSet { quickSign = hasLocalBinding && original?.quickSign == true && canEnableQuickSign }
    }
    @Published var source: Source = .generate {
        didSet {
            guard source != oldValue, !editing, !closed, !saving else { return }
            clearKey()
            encryptedDraft = nil
            address = ""
            error = nil
            if source == .generate { generate() }
        }
    }
    @Published private(set) var keyInput = ""
    @Published private(set) var address = ""
    @Published private(set) var error: String?
    @Published private(set) var validationRevealed = false
    @Published private var submission: UUID?
    var saving: Bool { submission != nil }

    init(entry: VaultEntry?) {
        self.entry = entry
        original = entry.flatMap { try? CryptoWallet(entry: $0) }
        if let entry {
            title = entry.title
            guard let original, Self.networks.contains(original.network) else {
                error = "This wallet is incomplete or its network isn’t supported."
                return
            }
            network = original.network
            address = original.address
            limit = CryptoWallet.dollars(original.dailyLimitMicros)
        } else {
            generate()
        }
    }

    var editing: Bool { entry != nil }
    var paused: Bool { original?.paused == true }
    var hasKey: Bool { key != nil }

    private func generate() {
        do {
            let draft = WalletDraftKey(try Secp256k1.generatePrivateKey())
            address = try draft.address()
            key = draft
        } catch {
            clearKey()
            self.error = "Couldn’t generate a private key. Try again."
        }
    }

    /// A complete paste leaves only the owned bytes and the derived public address.
    func paste(_ input: String) {
        guard !closed, !saving, !editing, source == .paste else { return }
        clearKey()
        encryptedDraft = nil
        address = ""
        error = nil
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = text.hasPrefix("0x") ? 66 : 64
        guard text.utf8.count == length, var bytes = Data(ethereumHex: text) else {
            if input.utf8.count < length { keyInput = input }
            else { error = "Enter a 64-digit hexadecimal private key." }
            return
        }
        guard let preview = try? Secp256k1.address(privateKey: bytes) else {
            Secp256k1.wipe(&bytes)
            error = "This isn’t a valid Ethereum private key."
            return
        }
        key = WalletDraftKey(bytes)
        address = preview
    }

    private func clearKey() {
        key = nil
        keyInput = ""
    }

    func clear() {
        closed = true
        submission = nil
        validationRevealed = false
        clearKey()
        encryptedDraft = nil
        currentPassword = ""
        password = ""
        confirmation = ""
    }

    var canEnableQuickSign: Bool {
        #if PP_DIRECT
        !paused && !changingPassword
        #else
        false
        #endif
    }

    private var enrolling: Bool {
        canEnableQuickSign && quickSign && (!hasLocalBinding || original?.quickSign != true)
    }

    private var storedQuickSign: Bool {
        guard !paused, !changingPassword else { return false }
        // An untouched wallet can have a binding on another Mac but none here.
        return (canEnableQuickSign && quickSign) || (original?.quickSign == true && !hasLocalBinding)
    }

    /// Accept either ungrouped decimal amounts or properly grouped whole dollars.
    var micros: UInt64? {
        guard limit.utf8.count <= 32 else { return nil }
        let raw = limit.dropFirst(limit.hasPrefix("$") ? 1 : 0)
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = parts.first, !whole.isEmpty else { return nil }
        let groups = whole.split(separator: ",", omittingEmptySubsequences: false)
        guard groups.count == 1 || ((1...3).contains(groups[0].count) && groups.dropFirst().allSatisfy { $0.count == 3 }) else {
            return nil
        }
        return try? CryptoWallet.parseUSD(groups.joined() + raw.dropFirst(whole.count))
    }

    var requiresCurrent: Bool {
        guard let original else { return false }
        return changingPassword || enrolling || (micros ?? 0) > original.dailyLimitMicros
    }

    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var passwordsMismatch: Bool {
        (!editing || changingPassword) && !password.isEmpty && !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8)
    }

    var validationIssues: [ValidationIssue] {
        if editing && (original == nil || address.isEmpty) {
            return [ValidationIssue(fields: [.network], message: "This wallet is incomplete or its network isn’t supported.")]
        }
        var issues: [ValidationIssue] = []
        if cleanTitle.isEmpty {
            issues.append(ValidationIssue(fields: [.title], message: "Enter a wallet name"))
        }
        if !Self.networks.contains(network) {
            issues.append(ValidationIssue(fields: [.network], message: "Choose a supported network"))
        }
        if !editing && (address.isEmpty || (!hasKey && encryptedDraft == nil)) {
            let message = source == .paste ? "Paste a valid 64-digit private key" : "Generate a private key"
            issues.append(ValidationIssue(fields: [.privateKey], message: message))
        }
        if requiresCurrent && currentPassword.isEmpty {
            issues.append(ValidationIssue(fields: [.currentPassword], message: "Enter the current wallet master password"))
        }
        if !editing || changingPassword {
            let hasPassword = !password.isEmpty
            let hasConfirmation = !confirmation.isEmpty
            let matches = password.utf8.elementsEqual(confirmation.utf8)
            if !hasPassword && !hasConfirmation {
                let message = editing ? "Enter and confirm the new wallet master password" : "Enter and confirm the wallet master password"
                issues.append(ValidationIssue(fields: [.password, .confirmation], message: message))
            } else if !hasPassword {
                let message = editing ? "Enter the new wallet master password" : "Enter the wallet master password"
                issues.append(ValidationIssue(fields: [.password], message: message))
            } else if !hasConfirmation {
                let message = editing ? "Confirm the new wallet master password" : "Confirm the wallet master password"
                issues.append(ValidationIssue(fields: [.confirmation], message: message))
            } else if !matches {
                issues.append(ValidationIssue(fields: [.password, .confirmation], message: "Passwords must match"))
            }
        }
        if micros == nil {
            let empty = limit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let message = empty ? "Enter a daily limit" : "Daily limit must be a valid dollar amount"
            issues.append(ValidationIssue(fields: [.limit], message: message))
        }
        return issues
    }

    var canSave: Bool {
        !closed && !saving && validationIssues.isEmpty
    }

    /// True when clicking Save should either save or highlight missing/invalid fields.
    var canAttemptSave: Bool {
        !closed && !saving && (!editing || (original != nil && !address.isEmpty))
    }

    var firstInvalidField: Field? {
        let order: [Field] = [.title, .network, .privateKey, .currentPassword, .password, .confirmation, .limit]
        let fields = Set(validationIssues.flatMap(\.fields))
        return order.first { fields.contains($0) }
    }

    func showsInvalid(_ field: Field) -> Bool {
        let invalidFields = Set(validationIssues.flatMap(\.fields))
        guard invalidFields.contains(field) else { return false }
        if validationRevealed { return true }
        switch field {
        case .limit:
            return true
        case .confirmation:
            return passwordsMismatch
        case .privateKey:
            return !editing && source == .paste && address.isEmpty && error != nil
        case .title, .network, .currentPassword, .password:
            return false
        }
    }

    var saveTooltipText: String? {
        guard !closed, !saving else { return nil }
        let messages = validationIssues.map(\.message)
        guard !messages.isEmpty else { return nil }
        let header = canAttemptSave ? "Complete before saving:" : "Can’t save:"
        return "\(header)\n" + messages.map { "• \($0)" }.joined(separator: "\n")
    }

    @discardableResult
    func submit(_ save: @escaping Save) -> Task<Void, Never>? {
        guard !closed, !saving else { return nil }
        guard canSave, let micros,
              let wallet = try? CryptoWallet(address: address, network: network, dailyLimitMicros: micros,
                                             paused: paused, quickSign: storedQuickSign) else {
            validationRevealed = true
            return nil
        }
        validationRevealed = false
        let ticket = UUID()
        submission = ticket
        error = nil
        let title = cleanTitle
        let json = entry?.value(for: CryptoWallet.keystoreKey) ?? encryptedDraft
        let verified = !editing || requiresCurrent
        let proof = editing ? currentPassword : password
        let replacement = changingPassword ? password : nil
        let bindingPassword = enrolling ? proof : nil
        let check = Task.detached(priority: .userInitiated) { [key] in
            guard let json else {
                guard let key else { throw Web3Keystore.Failure.invalidFormat }
                return try key.encrypt(password: proof, address: wallet.address)
            }
            guard verified else { return json }
            var decrypted = try Web3Keystore.decrypt(json: json, password: proof)
            defer { Secp256k1.wipe(&decrypted) }
            guard try Secp256k1.address(privateKey: decrypted) == wallet.address else {
                throw Web3Keystore.Failure.addressMismatch
            }
            guard let replacement else { return json }
            return try Web3Keystore.encrypt(privateKey: decrypted, password: replacement, address: wallet.address)
        }
        currentPassword = ""
        return Task { [weak self] in
            let result = await check.result
            guard let self, self.submission == ticket else { return }
            guard !Task.isCancelled else {
                self.submission = nil
                self.password = ""
                self.confirmation = ""
                return
            }
            guard case .success(let keystore) = result else {
                self.submission = nil
                self.error = self.editing ? "Check the wallet master password and wallet address."
                    : self.encryptedDraft != nil ? "Re-enter the same wallet master password to retry." : "Couldn’t encrypt this wallet."
                return
            }
            if !self.editing {
                self.clearKey()
                self.encryptedDraft = keystore
            }
            self.password = ""
            self.confirmation = ""
            var draft = self.entry ?? VaultEntry(id: self.draftID)
            draft.title = title
            wallet.write(into: &draft, keystore: keystore)
            save(draft, bindingPassword, verified) { [weak self] problem in
                guard let self, self.submission == ticket else { return }
                if let problem {
                    self.error = problem
                    self.submission = nil
                } else {
                    self.clear()
                }
            }
        }
    }
}

private struct WalletEditorHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct SaveTooltipShape: Shape {
    var cornerRadius: CGFloat = 8
    var arrowWidth: CGFloat = 12
    var arrowHeight: CGFloat = 6
    var arrowTrailing: CGFloat = 38

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width / 2, max(0, (rect.height - arrowHeight) / 2))
        let bodyBottom = max(r * 2, rect.height - arrowHeight)
        let minArrowX = r + arrowWidth / 2
        let maxArrowX = max(minArrowX, rect.width - r - arrowWidth / 2)
        let arrowX = min(max(rect.width - arrowTrailing, minArrowX), maxArrowX)

        var path = Path()
        path.move(to: CGPoint(x: r, y: 0))
        path.addLine(to: CGPoint(x: rect.width - r, y: 0))
        path.addArc(center: CGPoint(x: rect.width - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: rect.width, y: bodyBottom - r))
        path.addArc(center: CGPoint(x: rect.width - r, y: bodyBottom - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: arrowX + arrowWidth / 2, y: bodyBottom))
        path.addLine(to: CGPoint(x: arrowX, y: rect.height))
        path.addLine(to: CGPoint(x: arrowX - arrowWidth / 2, y: bodyBottom))
        path.addLine(to: CGPoint(x: r, y: bodyBottom))
        path.addArc(center: CGPoint(x: r, y: bodyBottom - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

struct WalletEditorSheet: View {
    @ObservedObject var model: WalletEditorModel
    var save: WalletEditorModel.Save
    var cancel: () -> Void
    var trash: (() -> Void)? = nil
    var previewSaveTooltip: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var contentHeight: CGFloat = 480
    @State private var hoveringSave = false

    private var dark: Bool { colorScheme == .dark }
    private var secondary: Color { Palette.secondaryText(dark: dark) }
    private var showingSaveTooltip: Bool {
        (hoveringSave || previewSaveTooltip) && model.saveTooltipText != nil
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                Text(model.editing ? "Edit Crypto Wallet" : "New Crypto Wallet")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(height: 42)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        identity
                            .id(WalletEditorModel.Field.title)
                        if !model.editing {
                            keySource
                                .id(WalletEditorModel.Field.privateKey)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            FormLabel(text: "Public address")
                            if model.address.isEmpty {
                                Text("Enter a valid key to see its address.").font(.system(size: 12)).foregroundStyle(secondary)
                            } else {
                                Text(model.address).font(.system(size: 14, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                        rule
                        passwords
                        limit
                            .id(WalletEditorModel.Field.limit)
                        #if PP_DIRECT
                        quickSigning
                        #endif
                    }
                    .frame(width: FormMetrics.width, alignment: .leading)
                    .padding(.top, 3)
                    .padding(.bottom, 16)
                    .background(GeometryReader { Color.clear.preference(key: WalletEditorHeight.self, value: $0.size.height) })
                }
                .frame(height: min(contentHeight, 720, (NSScreen.main?.visibleFrame.height ?? 900) - 180))
                .onPreferenceChange(WalletEditorHeight.self) { contentHeight = ceil($0) }
                .disabled(model.saving)
                if let problem = model.error {
                    Text(problem).font(.system(size: 11)).foregroundStyle(Palette.error(dark: dark))
                        .frame(width: FormMetrics.width, alignment: .leading).padding(.bottom, 12)
                }
                rule
                HStack(spacing: 10) {
                    if model.editing, let trash {
                        Button("Move to Trash", role: .destructive, action: trash).buttonStyle(FormQuietButtonStyle())
                    }
                    Spacer()
                    Button("Cancel") {
                        model.clear()
                        cancel()
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(FormQuietButtonStyle())
                    Button(model.saving ? "Saving…" : "Save") {
                        let firstInvalid = model.firstInvalidField
                        if model.submit(save) == nil, let target = scrollTarget(for: firstInvalid) {
                            withAnimation(.easeOut(duration: 0.18)) {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(FormPrimaryButtonStyle())
                    .disabled(!model.canAttemptSave)
                    .accessibilityHint(model.saveTooltipText ?? "")
                    .onHover { hoveringSave = $0 }
                }
                .disabled(model.saving)
                .frame(width: FormMetrics.width)
                .padding(.vertical, 14)
            }
            .frame(width: 450)
            .font(.system(size: 13))
            .foregroundStyle(Palette.text(dark: dark))
            .background(Palette.windowSurface(dark: dark))
            .tint(Palette.brandAccent)
            .overlay(alignment: .bottomTrailing) {
                if showingSaveTooltip {
                    saveTooltip
                        .padding(.trailing, 20)
                        .padding(.bottom, 48)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeOut(duration: 0.12), value: showingSaveTooltip)
        }
    }

    private func scrollTarget(for field: WalletEditorModel.Field?) -> WalletEditorModel.Field? {
        switch field {
        case .network: return .title
        case .confirmation: return .password
        default: return field
        }
    }

    private var saveTooltip: some View {
        let surface = dark ? Color(hex: 0x3D352E) : Color(hex: 0xFFFDF8)
        let border = Palette.error(dark: dark).opacity(dark ? 0.55 : 0.35)
        return VStack(alignment: .leading, spacing: 5) {
            Text(model.canAttemptSave ? "Complete before saving" : "Can’t save")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.error(dark: dark))
            ForEach(Array(model.validationIssues.enumerated()), id: \.offset) { _, issue in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                        .foregroundStyle(Palette.error(dark: dark))
                    Text(issue.message)
                        .foregroundStyle(Palette.text(dark: dark))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11.5))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 15)
        .frame(maxWidth: 300, alignment: .leading)
        .background(SaveTooltipShape().fill(surface))
        .overlay(SaveTooltipShape().stroke(border, lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.45 : 0.16), radius: 10, y: 4)
    }

    private var rule: some View {
        Rectangle().fill(Palette.text(dark: dark).opacity(0.10)).frame(width: FormMetrics.width, height: 1)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: FormMetrics.gap) {
                FormTitleRow(kind: .cryptoWallet, title: $model.title, placeholder: "Wallet name", invalid: model.showsInvalid(.title))
                Menu {
                    ForEach(WalletEditorModel.networks, id: \.self) { network in
                        Button(network) { model.network = network }
                    }
                } label: {
                    Text(model.network).font(.system(size: 13, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(Palette.text(dark: dark))
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).foregroundStyle(secondary)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 10)
                .modifier(FormBox(focused: false, invalid: model.showsInvalid(.network), height: 36))
                .frame(width: 116)
                .accessibilityLabel("Network: \(model.network)")
            }
            if model.showsInvalid(.title) {
                validationCaption("Enter a wallet name.")
            }
        }
    }

    private var keySource: some View {
        VStack(alignment: .leading, spacing: 5) {
            FormLabel(text: "Key source")
            HStack(spacing: 0) {
                segment("Generate locally", .generate)
                segment("Paste private key", .paste)
            }
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(Palette.text(dark: dark).opacity(dark ? 0.12 : 0.07)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Key source")
            if model.source == .paste {
                if model.address.isEmpty {
                    FormTextField(label: "Private key", placeholder: "64 hexadecimal digits",
                                  text: Binding(get: { model.keyInput }, set: model.paste), secure: true, takesKeyboard: true,
                                  invalid: model.showsInvalid(.privateKey))
                        .padding(.top, 7)
                    if model.showsInvalid(.privateKey), model.error == nil {
                        validationCaption("Paste a 64-digit hexadecimal private key.")
                    }
                } else {
                    HStack {
                        Label("Private key imported", systemImage: "lock")
                        Spacer()
                        Button("Replace…") { model.paste("") }
                            .buttonStyle(.plain)
                            .foregroundStyle(Palette.accentText(dark: dark))
                    }
                    .font(.system(size: 12)).padding(.top, 7)
                }
            }
        }
    }

    // Match the editor’s KindStrip rather than a system-accented, intrinsic-width picker.
    private func segment(_ title: String, _ source: WalletEditorModel.Source) -> some View {
        let active = model.source == source
        return Button { model.source = source } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Palette.text(dark: dark) : secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 5.5).fill(Palette.fieldSurface(dark: dark))
                            .overlay(RoundedRectangle(cornerRadius: 5.5).strokeBorder(Palette.text(dark: dark).opacity(0.16), lineWidth: 0.5))
                    }
                }
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var passwordValidationHint: String? {
        if model.passwordsMismatch {
            return "The passwords don’t match."
        }
        let passwordBad = model.showsInvalid(.password)
        let confirmationBad = model.showsInvalid(.confirmation)
        if passwordBad && confirmationBad {
            return model.editing ? "Enter and confirm the new wallet master password." : "Enter and confirm the wallet master password."
        }
        if passwordBad {
            return model.editing ? "Enter the new wallet master password." : "Enter the wallet master password."
        }
        if confirmationBad {
            return model.editing ? "Confirm the new wallet master password." : "Confirm the wallet master password."
        }
        return nil
    }

    private var passwords: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.editing {
                Toggle("Change wallet master password", isOn: $model.changingPassword).toggleStyle(.checkbox)
                if model.changingPassword {
                    caption("Changing the password turns off quick signing.")
                }
                if model.requiresCurrent {
                    VStack(alignment: .leading, spacing: 5) {
                        FormTextField(label: "Current wallet master password", text: $model.currentPassword, secure: true,
                                      invalid: model.showsInvalid(.currentPassword))
                        if model.showsInvalid(.currentPassword) {
                            validationCaption("Enter the current wallet master password.")
                        }
                    }
                    .id(WalletEditorModel.Field.currentPassword)
                }
            }
            if !model.editing || model.changingPassword {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.editing ? "New wallet master password" : "Wallet master password")
                            .font(.system(size: 13, weight: .semibold))
                        caption("Use a separate password, not your database password.")
                    }
                    HStack(spacing: FormMetrics.gap) {
                        FormTextField(label: "Password", text: $model.password, secure: true, invalid: model.showsInvalid(.password))
                        FormTextField(label: "Confirm password", text: $model.confirmation, secure: true, invalid: model.showsInvalid(.confirmation))
                    }
                    if let hint = passwordValidationHint {
                        validationCaption(hint)
                    }
                }
                .id(WalletEditorModel.Field.password)
            }
        }
    }

    private var limit: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .bottom, spacing: 14) {
                FormTextField(label: "Daily limit (\(CryptoWallet.limitCurrency))", text: $model.limit, mono: true,
                              invalid: model.showsInvalid(.limit)).frame(width: 134)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Shared across all chains on this Mac.").font(.system(size: 12))
                    caption("Resets at 00:00 UTC.")
                }
            }
            if model.micros == nil {
                let empty = model.limit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                validationCaption(empty ? "Enter a daily limit." : "Enter a dollar amount with up to six decimal places.")
            }
        }
    }

    #if PP_DIRECT
    private var quickSigning: some View {
        HStack(alignment: .top, spacing: 9) {
            Toggle("Use Touch ID for quick signing on this Mac", isOn: Binding(
                get: { model.canEnableQuickSign && model.quickSign }, set: { model.quickSign = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .disabled(!model.canEnableQuickSign)
            VStack(alignment: .leading, spacing: 5) {
                Text("Use Touch ID for quick signing on this Mac").font(.system(size: 13, weight: .medium))
                caption(model.paused ? "Resume signing in wallet details before enabling quick signing." :
                        "For eligible stablecoin transfers within the limit, confirm with Touch ID or your Mac login password. All other requests require your wallet master password.")
            }
        }
    }
    #endif

    private func caption(_ message: String) -> some View {
        Text(message).font(.system(size: 11)).foregroundStyle(secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func validationCaption(_ message: String) -> some View {
        Text(message).font(.system(size: 11)).foregroundStyle(Palette.error(dark: dark)).fixedSize(horizontal: false, vertical: true)
    }
}
