#if PP_DIRECT
import AppKit
import PasswordPieAgent
import PasswordPieCore
import SwiftUI

/// The panel approves one immutable request. WalletService still has to authenticate a Touch ID
/// decision and recheck the wallet, the caller and the ledger before producing a signature.
@MainActor
final class WalletSignApprovalWindow: WalletApprover {
    private let show: (WalletSignApprovalModel) -> () -> Void
    private var open: [UUID: (model: WalletSignApprovalModel, close: () -> Void)] = [:]
    var onDecision: ((UUID, WalletApprovalDecision) -> Void)?

    init(show: ((WalletSignApprovalModel) -> () -> Void)? = nil) {
        self.show = show ?? Self.window
    }

    func present(_ prompt: WalletApproval) async -> WalletApprovalDecision {
        guard !Task.isCancelled, !prompt.wallet.paused, prompt.decision != .paused, open[prompt.id] == nil else { return .dismissed }
        return await withCheckedContinuation { continuation in
            let id = prompt.id
            let model = WalletSignApprovalModel(prompt: prompt) { [weak self] answer in
                self?.open.removeValue(forKey: id)?.close()
                self?.onDecision?(id, answer)
                continuation.resume(returning: answer)
            }
            // Activating the panel may synchronously lock the database and withdraw this request.
            open[id] = (model, {})
            let close = show(model)
            if open[id] != nil { open[id]?.close = close } else { close() }
        }
    }

    func withdraw(_ id: UUID) { open[id]?.model.dismiss() }

    func withdrawAll() {
        for entry in open.values { entry.model.dismiss() }
    }

    private static func window(_ model: WalletSignApprovalModel) -> () -> Void {
        let host = NSHostingController(rootView: WalletSignApprovalView(model: model))
        host.sizingOptions = [.preferredContentSize]
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.titled, .fullSizeContentView]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        return { panel.close() }
    }
}

@MainActor
final class WalletSignApprovalModel: ObservableObject {
    struct Field {
        let label: String
        let value: String

        init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    let prompt: WalletApproval
    private var resolve: ((WalletApprovalDecision) -> Void)?
    @Published var password = "" {
        didSet { if error != nil { error = nil } }
    }
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    private var verification: Task<Void, Never>?

    init(prompt: WalletApproval, resolve: @escaping (WalletApprovalDecision) -> Void) {
        self.prompt = prompt
        self.resolve = resolve
    }

    var touchID: Bool { prompt.decision == .touchID }
    var canSign: Bool {
        resolve != nil && !busy && !prompt.wallet.paused && prompt.decision != .paused && (touchID || !password.isEmpty)
    }

    @discardableResult
    func sign() -> Task<Void, Never>? {
        guard canSign else { return nil }
        if touchID {
            finish(.touchID)
            return nil
        }
        let entered = password
        busy = true
        password = ""
        let task = Task { @MainActor [weak self] in
            guard let self, self.resolve != nil else { return }
            guard !Task.isCancelled else { return self.dismiss() }
            let accepted = await self.prompt.verifyPassword(entered)
            guard self.resolve != nil else { return }
            self.verification = nil
            guard !Task.isCancelled else { return self.dismiss() }
            if accepted {
                self.finish(.walletPassword)
            } else {
                self.busy = false
                self.error = "Incorrect wallet master password. Try again."
            }
        }
        verification = task
        return task
    }

    func deny() { finish(.deny) }
    func dismiss() { finish(.dismissed) }

    private func finish(_ decision: WalletApprovalDecision) {
        guard let answer = resolve else { return }
        resolve = nil
        verification?.cancel()
        verification = nil
        busy = false
        password = ""
        answer(decision)
    }

    private var request: DecodedSigningRequest { prompt.request }

    var reconfirmationNotice: String? {
        prompt.needsReconfirmation ? "Review again: spending or risks changed." : nil
    }

    var title: String {
        switch request.action {
        case .nativeTransfer: return "Sign a native transfer?"
        case .erc20Transfer: return request.token.map { "Sign a \($0.symbol) transfer?" } ?? "Sign a token transfer?"
        case .erc20Approve: return "Approve token spending?"
        case .unverifiedApprove: return "Sign an unverified approval?"
        case .contractCall: return request.contract == nil ? "Sign contract creation?" : "Sign a contract call?"
        case .eip712TypedData: return "Sign typed data?"
        }
    }

    var chain: String {
        guard let id = request.chainID else { return "No chain ID" }
        let name = WalletChain.name(id)
        return name == "Chain \(id)" ? "Chain ID \(id)" : "\(name) · Chain ID \(id)"
    }

    private func native(_ wei: String) -> String {
        guard let id = request.chainID, CryptoWalletPolicy.gasCapWei(chainID: id) != nil else { return "\(wei) wei" }
        return CryptoWallet.decimal(wei, places: 18) + (id == 137 ? " POL" : " ETH")
    }

    var feeLabel: String {
        CryptoWalletPolicy.hasUnboundedL1DataFee(chainID: request.chainID) ? "Max L2 fee (+ L1 data)" : "Max fee"
    }
    var fee: String { native(request.maxFeeWei) }
    var nativeValue: String { native(request.nativeValueWei) }

    var amount: String {
        switch request.action {
        case .nativeTransfer: return nativeValue
        case .contractCall: return request.selector ?? "Contract call"
        case .unverifiedApprove: return "approve · 0x095ea7b3"
        case .eip712TypedData: return "EIP-712"
        case .erc20Transfer, .erc20Approve:
            guard let raw = request.amount else { return "Unknown amount" }
            guard let token = request.token else { return "\(raw) base units" }
            // Format from the local registry, retaining every significant fractional digit.
            let parts = token.displayAmount(raw).split(separator: ".")
            let fraction = parts.count == 2 ? String(parts[1]) : ""
            let cents = fraction + String(repeating: "0", count: max(0, 2 - fraction.count))
            return "\(CryptoWallet.grouped(String(parts[0]))).\(cents) \(token.symbol)"
        }
    }

    var fields: [Field] {
        var rows: [Field] = []
        if let recipient = request.recipient, let raw = request.rawApprovalArgument {
            rows.append(Field("Approved address", recipient))
            rows.append(Field("Raw uint256 argument", raw))
        } else if let recipient = request.recipient {
            rows.append(Field(request.action == .erc20Approve ? "Spender" : "To", recipient))
        }
        rows.append(Field("From · " + Self.singleLine(prompt.item.title), prompt.wallet.address))
        if let typed = request.typedData {
            rows += [Field("Domain", typed.domain), Field("Primary type", typed.primaryType),
                     Field("Message", typed.message), Field("Type definition", typed.encodedType)]
        } else if let tx = request.transaction {
            if let contract = request.contract {
                rows.append(Field(request.token.map { "\($0.symbol) contract" } ?? "Contract", contract))
            }
            if request.action == .contractCall {
                rows.append(Field("Call data · \(tx.calldata.count) bytes", "0x" + tx.calldata.ethereumHex))
            }
            for entry in tx.accessList {
                rows.append(Field("Access list · address and storage keys", ([entry.address] + entry.storageKeys).joined(separator: "\n")))
            }
        }
        return rows
    }

    var dailyMath: String? {
        guard let today = prompt.signedToday, let amount = CryptoWalletPolicy.quote(request) else { return nil }
        let (total, overflow) = today.addingReportingOverflow(amount)
        let dollars = CryptoWallet.dollars
        let result = overflow ? "over \(dollars(.max))" : dollars(total)
        return "\(dollars(today)) + \(dollars(amount)) = \(result) of \(dollars(prompt.wallet.dailyLimitMicros))"
    }

    var warnings: [String] {
        guard case .walletPassword(let risks) = prompt.decision else { return [] }
        return risks.map { risk in
            switch risk {
            case .overLimit(let today, let amount, let limit):
                let (sum, overflow) = today.addingReportingOverflow(amount)
                guard !overflow, sum > limit else { return "This would exceed the daily limit." }
                return "This would put you \(CryptoWallet.dollars(sum - limit)) over the daily limit."
            case .nativeTransfer: return "Native transfers can’t be priced offline."
            case .unpricedToken: return "This token is not on the stablecoin list for this chain."
            case .approval: return "The spender can use this allowance without another signature."
            case .unverifiedApprove:
                return "This could be an ERC-20 spending allowance or an ERC-721 NFT approval. The contract is unverified."
            case .contractCall: return "PasswordPie can’t verify what this contract call will do."
            case .typedData: return "An EIP-712 signature can authorize spending or an order."
            case .unboundedL1DataFee: return "The L1 data fee is additional and can’t be bounded offline."
            case .gasCap:
                if let id = request.chainID, let cap = CryptoWalletPolicy.gasCapWei(chainID: id) {
                    return "The maximum gas fee exceeds the \(native(String(cap))) cap."
                }
                return "There’s no trusted gas cap for this chain."
            case .nativeValue: return "This token transfer also sends \(nativeValue)."
            case .nonceConflict: return "Another transaction with this nonce has different details."
            case .quickSignDisabled: return "Quick signing is off or unavailable on this Mac."
            case .ledgerUnavailable: return "The local signing ledger is unavailable."
            case .amountOutOfRange: return "The amount is too large for the daily limit calculation."
            }
        }
    }

    var verified: Bool {
        guard let agent = prompt.caller.agent else { return false }
        return agent.isSigned && agent.interpreter == nil
    }

    var note: String? { prompt.reason.map(Self.singleLine) }

    // A filename, MCP client label or free-form reason must not be able to add new approval rows.
    static func singleLine(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return " "
            default: return Character(scalar)
            }
        })
    }
}

struct WalletSignApprovalView: View {
    @ObservedObject var model: WalletSignApprovalModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var passwordFocused: Bool
    @State private var expanded = false

    private var dark: Bool { colorScheme == .dark }
    private var ink: Color { Palette.text(dark: dark) }
    private var secondary: Color { Palette.secondaryText(dark: dark) }
    private var risk: Color { Palette.error(dark: dark) }
    private var tertiary: Color { Color(nsColor: MenuPalette.tertiaryText) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                PasswordPieMark(size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PasswordPie · Decoded on this Mac")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                    Text(model.title).font(.system(size: 16, weight: .semibold))
                    if let notice = model.reconfirmationNotice {
                        Text(notice).font(.system(size: 12, weight: .medium)).foregroundStyle(risk)
                    }
                }
            }
            card
            if model.touchID {
                VStack(alignment: .leading, spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        HStack { dailyTitle; Spacer(); dailyMath }
                        VStack(alignment: .leading, spacing: 3) { dailyTitle; dailyMath }
                    }
                    Text("Counts when signed, even if the transaction isn’t broadcast.")
                        .font(.system(size: 11)).foregroundStyle(secondary)
                }
            } else {
                warning
            }
            caller
            if !model.touchID { password }
            HStack {
                Button("Deny") { model.deny() }
                    .buttonStyle(FormQuietButtonStyle())
                Spacer()
                Button {
                    model.sign()
                } label: {
                    HStack(spacing: 6) {
                        if model.touchID { Image(systemName: "touchid").font(.system(size: 16)) }
                        Text(model.busy ? "Checking…" : model.touchID ? "Sign Once with Touch ID" : "Sign Once")
                    }.padding(.horizontal, 10)
                }
                .buttonStyle(FormPrimaryButtonStyle())
                .disabled(!model.canSign)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(ink)
        .padding(20)
        .frame(width: 460, alignment: .leading)
        .background(Palette.windowSurface(dark: dark))
    }

    /// Even a long typed message or access list must leave the escalation and Deny button visible.
    private var card: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 13) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { amount; Spacer(); chain }
                    VStack(alignment: .leading, spacing: 4) { amount; chain }
                }
                ForEach(Array(model.fields.enumerated()), id: \.offset) { _, row in
                    field(row.label, row.value, prominent: ["To", "Spender", "Approved address"].contains(row.label))
                }
                if let tx = model.prompt.request.transaction {
                    Rectangle().fill(ink.opacity(0.10)).frame(height: 0.7)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top) {
                            maxFee
                            Spacer()
                            field("Native value", model.nativeValue)
                            Spacer()
                            field("Nonce", String(tx.nonce), trailing: true)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            maxFee
                            field("Native value", model.nativeValue)
                            field("Nonce", String(tx.nonce))
                        }
                    }
                    if expanded {
                        field("Gas limit", String(tx.gasLimit))
                        field(tx.isDynamic ? "Max fee per gas" : "Gas price", "\(tx.feePerGas) wei")
                        if let tip = tx.maxPriorityFeePerGas { field("Max priority fee per gas", "\(tip) wei") }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .scrollIndicators(.visible)
        .frame(maxHeight: min(310, max(120, (NSScreen.main?.visibleFrame.height ?? 800) - 450)))
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.card(dark: dark), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ink.opacity(0.13), lineWidth: 0.7))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var amount: some View {
        Text(model.amount).font(.system(size: 17, weight: .medium, design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var chain: some View {
        Text(model.chain).font(.system(size: 12, weight: .medium)).foregroundStyle(secondary)
    }

    private var maxFee: some View {
        Button { expanded.toggle() } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    Text(model.feeLabel)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9))
                }.font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                Text(model.fee).font(.system(size: 13, design: .monospaced))
            }
        }
        .buttonStyle(.plain)
        .help(expanded ? "Hide gas details" : "Show gas details")
    }

    private func field(_ label: String, _ value: String, prominent: Bool = false, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 5) {
            Text(verbatim: label).font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
            Text(verbatim: value)
                .font(.system(size: prominent ? 14 : 13, weight: prominent ? .medium : .regular, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var dailyTitle: some View {
        Text("Today after signing").font(.system(size: 13, weight: .medium))
    }

    private var dailyMath: some View {
        Text(model.dailyMath ?? "Daily total unavailable")
            .font(.system(size: 13, design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var warning: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(risk)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(model.warnings.enumerated()), id: \.offset) { _, reason in
                    Text(reason).font(.system(size: 13, weight: .semibold)).foregroundStyle(risk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let math = model.dailyMath {
                    Text(math).font(.system(size: 12, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(risk.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(risk.opacity(0.24), lineWidth: 0.7))
    }

    private var caller: some View {
        let caller = model.prompt.caller
        return ScrollView(.vertical) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Agent").foregroundStyle(secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(WalletSignApprovalModel.singleLine(caller.agentName)).font(.system(size: 13, weight: .medium))
                        if model.verified { Image(systemName: "checkmark.shield").foregroundStyle(secondary) }
                        Text(WalletSignApprovalModel.singleLine(caller.signatureText))
                            .font(.system(size: 11)).foregroundStyle(secondary)
                    }
                }
                GridRow {
                    Text("Project").foregroundStyle(secondary)
                    Text(WalletSignApprovalModel.singleLine(caller.project))
                }
                if let via = model.prompt.via {
                    GridRow {
                        Text("Via").foregroundStyle(secondary)
                        Text(WalletSignApprovalModel.singleLine(via)).font(.system(size: 11)).foregroundStyle(secondary)
                    }
                }
                if let note = model.note {
                    GridRow {
                        Text("Agent note (unverified)").font(.system(size: 11)).foregroundStyle(tertiary)
                        Text("“\(note)”").font(.system(size: 11)).foregroundStyle(tertiary)
                    }
                }
            }
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.visible)
        .frame(maxHeight: 96)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var password: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("Wallet master password").font(.system(size: 13, weight: .medium))
                Text("(not your database password)").font(.system(size: 12)).foregroundStyle(secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "lock").foregroundStyle(secondary)
                SecureField("", text: $model.password)
                    .textFieldStyle(.plain)
                    .disabled(model.busy)
                    .focused($passwordFocused)
                    .accessibilityLabel("Wallet master password")
            }
            .padding(.horizontal, 10)
            .modifier(FormBox(focused: passwordFocused))
            if let error = model.error {
                Text(error).font(.system(size: 11)).foregroundStyle(risk)
            }
        }
        .onAppear { passwordFocused = true }
        .onChange(of: model.error) { _, error in
            if error != nil { passwordFocused = true }
        }
    }
}
#endif
