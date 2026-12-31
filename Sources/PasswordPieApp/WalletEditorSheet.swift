import AppKit
import PasswordPieCore
import SwiftUI

/// This editor never binds key material to the ordinary item form. The only key field
/// written into an entry is a protected v3 keystore, including on a failed save and retry.
@MainActor
final class WalletEditorModel: ObservableObject {
    enum Source { case generate, paste }
    typealias Save = (VaultEntry, String?, @escaping (String?) -> Void) -> Void

    static let networks = ["Ethereum", "Polygon", "Base", "Arbitrum", "Optimism"]
    private let entry: VaultEntry?
    private let original: CryptoWallet?
    private var key = Data()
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
    @Published private(set) var saving = false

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

    deinit { Secp256k1.wipe(&key) }

    var editing: Bool { entry != nil }
    var paused: Bool { original?.paused == true }
    var hasKey: Bool { !key.isEmpty }

    private func generate() {
        do {
            key = try Secp256k1.generatePrivateKey()
            address = try Secp256k1.address(privateKey: key)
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
        key = bytes
        address = preview
    }

    private func clearKey() {
        Secp256k1.wipe(&key)
        key = Data()
        keyInput = ""
    }

    func clear() {
        closed = true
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

    var canSave: Bool {
        guard !closed, !saving, !address.isEmpty, !cleanTitle.isEmpty, micros != nil, Self.networks.contains(network),
              !requiresCurrent || !currentPassword.isEmpty else { return false }
        if !editing || changingPassword {
            guard !password.isEmpty, password.utf8.elementsEqual(confirmation.utf8) else { return false }
        }
        return editing ? original != nil : hasKey || encryptedDraft != nil
    }

    private func keystore() throws -> String {
        if let entry {
            let json = entry.value(for: CryptoWallet.keystoreKey)
            guard requiresCurrent else { return json }
            var decrypted = try Web3Keystore.decrypt(json: json, password: currentPassword)
            defer { Secp256k1.wipe(&decrypted) }
            guard try Secp256k1.address(privateKey: decrypted) == address else { throw Web3Keystore.Failure.addressMismatch }
            if changingPassword {
                return try Web3Keystore.encrypt(privateKey: decrypted, password: password, address: address)
            }
            return json
        }
        if let encryptedDraft {
            var decrypted = try Web3Keystore.decrypt(json: encryptedDraft, password: password)
            defer { Secp256k1.wipe(&decrypted) }
            return encryptedDraft
        }
        let json = try Web3Keystore.encrypt(privateKey: key, password: password, address: address)
        clearKey()
        encryptedDraft = json
        return json
    }

    func submit(_ save: Save) {
        guard canSave, let micros else { return }
        do {
            let wallet = try CryptoWallet(address: address, network: network, dailyLimitMicros: micros,
                                          paused: paused, quickSign: storedQuickSign)
            var result = entry ?? VaultEntry(id: draftID)
            result.title = cleanTitle
            wallet.write(into: &result, keystore: try keystore())
            let bindingPassword = enrolling ? (editing ? currentPassword : password) : nil
            saving = true
            error = nil
            currentPassword = ""
            password = ""
            confirmation = ""
            save(result, bindingPassword) { [weak self] problem in
                guard let self, !self.closed else { return }
                if let problem {
                    self.error = problem
                    self.saving = false
                } else {
                    self.clear()
                }
            }
        } catch {
            currentPassword = ""
            self.error = editing ? "Check the wallet master password and wallet address."
                : encryptedDraft != nil ? "Re-enter the same wallet master password to retry." : "Couldn’t encrypt this wallet."
        }
    }
}

private struct WalletEditorHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct WalletEditorSheet: View {
    @ObservedObject var model: WalletEditorModel
    var save: WalletEditorModel.Save
    var cancel: () -> Void
    var trash: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @State private var contentHeight: CGFloat = 480

    private var dark: Bool { colorScheme == .dark }
    private var secondary: Color { Palette.secondaryText(dark: dark) }

    var body: some View {
        VStack(spacing: 0) {
            Text(model.editing ? "Edit Crypto Wallet" : "New Crypto Wallet")
                .font(.system(size: 13, weight: .semibold))
                .frame(height: 42)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    identity
                    if !model.editing { keySource }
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
                Button(model.saving ? "Saving…" : "Save") { model.submit(save) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(FormPrimaryButtonStyle())
                    .disabled(!model.canSave)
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
    }

    private var rule: some View {
        Rectangle().fill(Palette.text(dark: dark).opacity(0.10)).frame(width: FormMetrics.width, height: 1)
    }

    private var identity: some View {
        HStack(spacing: FormMetrics.gap) {
            FormTitleRow(kind: .cryptoWallet, title: $model.title, placeholder: "Wallet name")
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
            .modifier(FormBox(focused: false, height: 36))
            .frame(width: 116)
            .accessibilityLabel("Network: \(model.network)")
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
                                  text: Binding(get: { model.keyInput }, set: model.paste), secure: true, takesKeyboard: true)
                        .padding(.top, 7)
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

    private var passwords: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.editing {
                Toggle("Change wallet master password", isOn: $model.changingPassword).toggleStyle(.checkbox)
                if model.changingPassword {
                    caption("Changing the password turns off quick signing.")
                }
                if model.requiresCurrent {
                    FormTextField(label: "Current wallet master password", text: $model.currentPassword, secure: true)
                }
            }
            if !model.editing || model.changingPassword {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.editing ? "New wallet master password" : "Wallet master password")
                        .font(.system(size: 13, weight: .semibold))
                    caption("Use a separate password, not your database password.")
                }
                HStack(spacing: FormMetrics.gap) {
                    FormTextField(label: "Password", text: $model.password, secure: true)
                    FormTextField(label: "Confirm password", text: $model.confirmation, secure: true)
                }
                if !model.confirmation.isEmpty && !model.password.utf8.elementsEqual(model.confirmation.utf8) {
                    Text("The passwords don’t match.").font(.system(size: 11)).foregroundStyle(Palette.error(dark: dark))
                }
            }
        }
    }

    private var limit: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .bottom, spacing: 14) {
                FormTextField(label: "Daily limit (\(CryptoWallet.limitCurrency))", text: $model.limit, mono: true).frame(width: 134)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Shared across all chains on this Mac.").font(.system(size: 12))
                    caption("Resets at 00:00 UTC.")
                }
            }
            if model.micros == nil {
                Text("Enter a dollar amount with up to six decimal places.").font(.system(size: 11)).foregroundStyle(Palette.error(dark: dark))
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
}
