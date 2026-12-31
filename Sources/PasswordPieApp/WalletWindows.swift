import AppKit
import PasswordPieCore
import SwiftUI

/// A wallet never enters the generic editing draft. Each detached sheet belongs to one
/// unlocked session, one file and (when editing or revealing) one version of its entry.
@MainActor
final class WalletWindows: NSObject, NSWindowDelegate {
    private unowned let session: VaultSession
    private let present: @MainActor (NSPanel) -> Void
    private(set) var panel: NSPanel?
    private(set) var editor: WalletEditorModel?
    private(set) var privateKey: WalletPrivateKeyModel?
    private var original: VaultEntry?
    private var path = ""
    private var resuming = false

    init(session: VaultSession, present: @escaping @MainActor (NSPanel) -> Void = { panel in
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }) {
        self.session = session
        self.present = present
    }

    var editingID: UUID? { editor != nil ? original?.id : nil }

    private func begin(_ entry: VaultEntry?) -> Bool {
        guard !session.locked else { return false }
        if let panel { present(panel); return false }
        if let entry {
            guard CryptoWallet.isWallet(entry), session.storedEntry(entry.id) == entry,
                  let file = session.listPaths[entry.id] else { return false }
            path = file
        } else {
            path = session.databaseURL.path
        }
        original = entry
        session.onActivity?()
        session.hidePanel?()
        return true
    }

    func edit(_ entry: VaultEntry?) {
        guard begin(entry) else { return }
        let model = WalletEditorModel(entry: entry)
        editor = model
        #if PP_DIRECT
        if let entry {
            model.hasLocalBinding = session.walletService?.quickSign?.available(
                address: model.address, keystore: entry.value(for: CryptoWallet.keystoreKey)
            ) == true
        }
        #endif
        let trash: (() -> Void)? = entry.map { item in { [weak self] in self?.confirmTrash(item) } }
        show(WalletEditorSheet(model: model, save: { [weak self, weak model] result, password, verified, finish in
            guard let self, let model, self.editor === model else { return }
            self.session.saveWallet(result, replacing: entry, in: self.path, bindingPassword: password,
                                    verified: verified, stillValid: { [weak self, weak model] in
                guard let model else { return false }
                return self?.editor === model
            }) { [weak self, weak model] problem in
                finish(problem)
                if problem == nil, let model, self?.editor === model { self?.close() }
            }
        }, cancel: { [weak self] in self?.close() }, trash: trash))
    }

    private func confirmTrash(_ entry: VaultEntry) {
        guard let panel else { return }
        let alert = NSAlert()
        alert.messageText = "Move “\(entry.title)” to Trash?"
        alert.informativeText = "Make sure you have a backup of the private key before removing this wallet."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        alert.beginSheetModal(for: panel) { [weak self, weak panel] result in
            guard let self, let panel, self.panel === panel, result == .alertSecondButtonReturn else { return }
            self.session.trashWallet(entry) { [weak self, weak panel] saved in
                guard let self, let panel, self.panel === panel else { return }
                if saved { self.close() }
                else {
                    let error = NSAlert()
                    error.messageText = "Couldn’t move this wallet to Trash."
                    error.beginSheetModal(for: panel)
                }
            }
        }
    }

    func reveal(_ id: UUID) {
        guard let entry = session.storedEntry(id), begin(entry) else { return }
        let model = WalletPrivateKeyModel(entry: entry)
        privateKey = model
        show(WalletPrivateKeySheet(model: model, close: { [weak self] in self?.close() }))
    }

    #if PP_DIRECT
    func resume(_ id: UUID) {
        guard let entry = session.storedEntry(id), begin(entry) else { return }
        show(WalletResumeSheet(entry: entry, session: session, close: { [weak self] in self?.close() },
                               onSaving: { [weak self] in self?.resuming = $0 }))
    }
    #endif

    private func show<Content: View>(_ content: Content) {
        let host = NSHostingController(rootView: content)
        host.sizingOptions = [.preferredContentSize]
        let window = NSPanel(contentViewController: host)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.applyWarmTitlebar()
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.delegate = self
        window.center()
        panel = window
        present(window)
    }

    /// A successful import save publishes its new path before the editor's completion.
    func retargetImport(from source: String, to destination: String) {
        guard path == source, editor?.saving == true || resuming else { return }
        path = destination
    }

    func revalidate() {
        guard panel != nil else { return }
        if let original {
            guard session.listPaths[original.id] == path, let stored = session.storedEntry(original.id) else { return close() }
            // Publishing a merged save precedes its completion callback. Let the sheet display
            // a conflict instead of dismissing it as if the requested change succeeded.
            if stored != original, editor?.saving != true, !resuming { close() }
        } else if session.databaseURL.path != path { close() }
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSPanel === panel { privateKey?.clear() }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSPanel === panel { clear() }
    }

    func close() {
        let window = panel
        window?.delegate = nil
        clear()
        window?.close()
    }

    private func clear() {
        privateKey?.clear()
        privateKey = nil
        editor?.clear()
        editor = nil
        resuming = false
        original = nil
        panel = nil
    }
}

#if PP_DIRECT
private struct WalletResumeSheet: View {
    let entry: VaultEntry
    let session: VaultSession
    let close: () -> Void
    let onSaving: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var password = ""
    @State private var problem: String?
    @State private var saving = false
    @State private var verification: Task<Void, Never>?

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: 16) {
            Text("Resume Signing").font(.system(size: 16, weight: .semibold))
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.title).font(.headline)
                Text(entry.value(for: CryptoWallet.addressKey)).font(.system(size: 13, design: .monospaced))
                Text("Quick signing stays off until you enable it again.").font(.caption)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Wallet master password (not your database password)")
                SecureField("", text: $password).textFieldStyle(.plain).focused($focused)
                    .padding(.horizontal, 9).modifier(FormBox(focused: focused))
                if let problem { Text(problem).font(.caption).foregroundStyle(Palette.error(dark: dark)) }
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).buttonStyle(FormQuietButtonStyle()).keyboardShortcut(.cancelAction)
                Button(saving ? "Checking…" : "Resume Signing") {
                    saving = true
                    onSaving(true)
                    verification = session.setWalletPaused(false, entry: entry, password: password) { error in
                        saving = false
                        onSaving(false)
                        if let error { problem = error; focused = true }
                        else { close() }
                    }
                    password = ""
                }
                .buttonStyle(FormPrimaryButtonStyle()).disabled(password.isEmpty)
            }
        }
        .disabled(saving)
        .padding(20).frame(width: 440)
        .foregroundStyle(Palette.text(dark: dark)).background(Palette.surface(dark: dark))
        .onAppear { focused = true }
        .onDisappear { verification?.cancel(); password = "" }
    }
}
#endif
