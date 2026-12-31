import AppKit
import PasswordPieCore
import SwiftUI

/// An item carries both markers before its text reaches the pasteboard.
@MainActor
protocol WalletKeyPasteboard: AnyObject {
    var changeCount: Int { get }
    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
    func clearContents() -> Int
}

extension NSPasteboard: WalletKeyPasteboard {}

/// Decryption hands sole ownership to one sheet or signature. A discarded result also wipes its bytes.
final class WalletKeyBuffer: @unchecked Sendable {
    private var bytes: Data

    init(json: String, password: String, address: String) throws {
        bytes = try Web3Keystore.decrypt(json: json, password: password)
        // The keystore validates its internal address. The address shown from the entry must match too.
        guard (try? Secp256k1.address(privateKey: bytes)) == address else {
            Secp256k1.wipe(&bytes)
            throw Web3Keystore.Failure.addressMismatch
        }
    }

    static func open(_ json: String, _ password: String, _ address: String) async throws -> WalletKeyBuffer {
        try await Task.detached(priority: .userInitiated) {
            try WalletKeyBuffer(json: json, password: password, address: address)
        }.value
    }

    @MainActor func take() -> Data {
        defer { bytes = Data() }
        return bytes
    }

    @MainActor var hex: String { "0x" + bytes.ethereumHex }

    deinit { Secp256k1.wipe(&bytes) }
}

@MainActor
final class WalletPrivateKeyModel: ObservableObject {
    enum Action { case reveal, copy }
    static let lifetime: TimeInterval = 15

    let title: String
    let wallet: CryptoWallet?
    private let keystore: String
    private let pasteboard: WalletKeyPasteboard?
    private let notifications: NotificationCenter
    private let schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private var key: WalletKeyBuffer?
    private var generation = UUID()

    @Published var password = "" {
        didSet { if !password.isEmpty { problem = nil } }
    }
    @Published private(set) var busy = false
    @Published private(set) var problem: String?
    @Published private(set) var revealUntil: Date?

    var canUnlock: Bool { wallet != nil && !password.isEmpty && !busy && key == nil }
    var revealedKey: String? { key?.hex }

    init(
        entry: VaultEntry,
        pasteboard: WalletKeyPasteboard? = nil,
        notifications: NotificationCenter = .default,
        schedule: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { seconds, action in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                action()
            }
        }
    ) {
        title = entry.title
        wallet = entry.trashed ? nil : try? CryptoWallet(entry: entry)
        keystore = entry.value(for: CryptoWallet.keystoreKey)
        self.pasteboard = pasteboard
        self.notifications = notifications
        self.schedule = schedule
    }

    /// Losing focus invalidates even a password check that has yet to finish.
    func clear() {
        generation = UUID()
        key = nil
        revealUntil = nil
        password = ""
        problem = nil
        busy = false
    }

    @discardableResult
    func perform(_ action: Action, close: @escaping () -> Void = {}) -> Task<Void, Never>? {
        guard canUnlock, let wallet else { return nil }
        let ticket = generation
        busy = true
        let check = Task.detached(priority: .userInitiated) { [keystore, password] in
            try WalletKeyBuffer(json: keystore, password: password, address: wallet.address)
        }
        password = ""
        return Task { [weak self] in
            let result = await check.result
            guard let self, self.generation == ticket else { return }
            self.busy = false
            switch result {
            case .failure(Web3Keystore.Failure.wrongPasswordOrDamaged):
                self.problem = "Incorrect wallet master password or damaged key."
            case .failure:
                self.problem = "Couldn’t verify this wallet’s private key."
            case .success(let key):
                switch action {
                case .reveal:
                    self.key = key
                    self.revealUntil = Date().addingTimeInterval(Self.lifetime)
                    self.schedule(Self.lifetime) { [weak self] in
                        if self?.generation == ticket { self?.clear() }
                    }
                case .copy:
                    if self.copyOnce(key) { close() }
                    else { self.problem = "Couldn’t copy the private key." }
                }
            }
        }
    }

    private func copyOnce(_ key: WalletKeyBuffer) -> Bool {
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setString(key.hex, forType: .string) else { return false }
        let board = pasteboard ?? NSPasteboard.general
        _ = board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { return false }
        let change = board.changeCount
        // Outlive the window without retaining the model or private key. A later copy belongs to someone else.
        let clearIfUnchanged: @MainActor @Sendable () -> Void = {
            if board.changeCount == change { _ = board.clearContents() }
        }
        let center = notifications
        let observer = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { clearIfUnchanged() }
        }
        schedule(Self.lifetime) {
            center.removeObserver(observer)
            clearIfUnchanged()
        }
        return true
    }
}

struct WalletPrivateKeySheet: View {
    @ObservedObject var model: WalletPrivateKeyModel
    var close: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focused: Bool

    private var dark: Bool { colorScheme == .dark }
    private var secondary: Color { Palette.secondaryText(dark: dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                PasswordPieMark(size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PasswordPie").font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                    Text("Private Key").font(.system(size: 16, weight: .semibold))
                }
            }
            if let wallet = model.wallet {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(model.title).font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Text(wallet.network).font(.system(size: 12)).foregroundStyle(secondary)
                    }
                    .lineLimit(1)
                    Text(wallet.address).font(.system(size: 13, design: .monospaced)).foregroundStyle(secondary)
                }
                if let until = model.revealUntil, let key = model.revealedKey {
                    revealed(key, until: until)
                } else {
                    prompt
                }
            } else {
                Text("This wallet is incomplete or no longer available.").foregroundStyle(Palette.error(dark: dark))
            }
            HStack(spacing: 8) {
                Button(model.revealUntil == nil ? "Cancel" : "Done") { model.clear(); close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(FormQuietButtonStyle())
                Spacer()
                if model.wallet != nil && model.revealUntil == nil {
                    Button("Copy Once") { model.perform(.copy, close: close) }
                        .buttonStyle(FormQuietButtonStyle())
                        .disabled(!model.canUnlock)
                    Button { model.perform(.reveal) } label: {
                        Text("Reveal Once").frame(minWidth: 108)
                    }
                    .buttonStyle(FormPrimaryButtonStyle())
                    .disabled(!model.canUnlock)
                }
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .foregroundStyle(Palette.text(dark: dark))
        .background(Palette.windowSurface(dark: dark))
        .onDisappear { model.clear() }
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("Wallet master password").font(.system(size: 13, weight: .medium))
                Text("(not your database password)").font(.system(size: 12)).foregroundStyle(secondary)
            }
            HStack(spacing: 10) {
                Image(systemName: "lock").font(.system(size: 12)).foregroundStyle(secondary)
                SecureField("", text: $model.password)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .disabled(model.busy)
                    .accessibilityLabel("Wallet master password")
                if model.busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 10)
            .modifier(FormBox(focused: focused))
            .onAppear { focused = true }
            if let problem = model.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(Palette.error(dark: dark))
            }
            Text("The key hides after 15 seconds or when you leave this window.\nOther apps can read the clipboard before it clears in 15 seconds.")
                .font(.system(size: 12))
                .lineSpacing(2)
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }

    private func revealed(_ key: String, until: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Hides in")
                Text(timerInterval: until.addingTimeInterval(-WalletPrivateKeyModel.lifetime)...until, showsHours: false)
                    .monospacedDigit()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(secondary)
            Text(verbatim: "\(key.prefix(34))\n\(key.suffix(32))")
                .font(.system(size: 14, design: .monospaced))
                .textSelection(.disabled)
                .accessibilityHidden(true)
                .privacySensitive()
                .padding(10)
                .modifier(FormBox(focused: false, height: nil))
        }
    }
}
