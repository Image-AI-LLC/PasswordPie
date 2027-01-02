import PasswordPieCore
import SwiftUI

struct WalletDetails: View {
    @ObservedObject var model: DetailsModel
    @ObservedObject var session: VaultSession
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var secondary: Color { QuickPalette.secondaryText(dark: dark) }
    private var accent: Color { QuickPalette.accentText(dark: dark) }
    #if PP_DIRECT
    @State private var today: UInt64?
    @State private var records: [WalletSigningLedger.Record] = []
    @State private var showLog = false
    @State private var error: String?
    @State private var busy = false
    #endif

    func copyAddress() {
        guard !session.locked, let wallet = model.wallet,
              let entry = session.storedEntry(model.entryID),
              (try? CryptoWallet(entry: entry).address) == wallet.address else { return }
        session.copy(wallet.address)
    }

    var body: some View {
        if let wallet = model.wallet {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Public address").font(.system(size: 11, weight: .medium)).foregroundStyle(secondary)
                        Spacer()
                        Button(action: copyAddress) {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 12, weight: .medium))
                        .accessibilityLabel("Copy public address")
                    }
                    Text(verbatim: wallet.address)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 11)
                .background(QuickPalette.focusedRow(dark: dark), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, -8)
                #if PP_DIRECT
                signing(wallet)
                    .task(id: wallet.address) {
                        while !Task.isCancelled {
                            refresh(wallet)
                            let interval = max(1, WalletSigningLedger.reset(after: Date()).timeIntervalSinceNow)
                            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: WalletService.ledgerChanged)) { _ in refresh(wallet) }
                #endif
                if let database = session.databaseName(of: model.entryID) {
                    HStack {
                        Text(database).font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if session.canMoveToAnotherDatabase(model.entryID) {
                            Button(MoveWording.actionTitle) { AppDelegate.shared?.showMoveToDatabase(model.entryID) }.controlSize(.small)
                        }
                    }.padding(.top, 12)
                }
                Divider().padding(.top, 16)
                HStack(spacing: 7) {
                    Image(systemName: "lock").foregroundStyle(secondary)
                    Text("Private Key").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button("Unlock with wallet password…") { session.walletWindows?.reveal(model.entryID) }
                        .buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 12, weight: .medium))
                }.padding(.vertical, 18)
            }
            .padding(.horizontal, 14)
        } else {
            Text("This wallet is incomplete. Check the original database.")
                .foregroundStyle(Palette.error(dark: dark)).padding()
        }
    }

    #if PP_DIRECT
    private func refresh(_ wallet: CryptoWallet) {
        guard !session.locked, let ledger = session.walletService?.ledger else { return }
        today = try? ledger.signedToday(address: wallet.address)
        records = (try? ledger.log(address: wallet.address)) ?? []
    }

    private func signing(_ wallet: CryptoWallet) -> some View {
        let id = model.entryID
        let enabled = session.canShareWithAgents(id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Signed today").fontWeight(.semibold)
                Spacer()
                Text((today.map(CryptoWallet.dollars) ?? "Unavailable") + " / " + CryptoWallet.dollars(wallet.dailyLimitMicros))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
            }
            GeometryReader { box in
                let fraction = min(1, Double(today ?? 0) / Double(max(1, wallet.dailyLimitMicros)))
                Capsule().fill(QuickPalette.text(dark: dark).opacity(0.12))
                Capsule().fill(QuickPalette.selectionFill).frame(width: box.size.width * fraction)
            }.frame(height: 4).padding(.vertical, 8)
            HStack {
                Text("All chains on this Mac")
                Spacer()
                Text("Resets at 00:00 UTC")
            }.foregroundStyle(secondary).font(.system(size: 11))
            HStack {
                Text("Recent signatures").fontWeight(.semibold)
                Spacer()
                Button { showLog.toggle() } label: {
                    HStack(spacing: 4) {
                        Text("View Log")
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(accent).buttonStyle(.plain)
                .popover(isPresented: $showLog) { log }
            }.padding(.top, 22)
            if records.isEmpty {
                if today == nil {
                    HStack(spacing: 8) {
                        Text("Signing unavailable on this Mac. Check this Mac’s ledger or set it up.")
                            .foregroundStyle(secondary).font(.caption)
                        if enabled, !session.isWalletHiddenFromAgents(id) {
                            Spacer(minLength: 4)
                            Button("Set up") {
                                error = session.enrollWallet(id)
                                    ? nil
                                    : "Couldn’t open the local signing ledger. Check this Mac’s storage."
                                refresh(wallet)
                            }
                            .controlSize(.small)
                        }
                    }.padding(.top, 10)
                } else {
                    Text("No signatures on this Mac yet.")
                        .foregroundStyle(secondary).font(.caption).padding(.top, 10)
                }
            }
            ForEach(Array(records.prefix(2).enumerated()), id: \.offset) { _, record in
                HStack(spacing: 12) {
                    Text(record.time, format: .dateTime.hour().minute())
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(secondary)
                    Text(record.status == "signed" ? record.chainID.map(WalletChain.name) ?? "Typed data" : "Reserved")
                    Spacer(minLength: 0)
                    Text(record.summary).font(.system(size: 12, design: .monospaced))
                }.lineLimit(1).font(.system(size: 12)).padding(.top, 9)
            }
            Divider().padding(.vertical, 15)
            let hidden = session.isWalletHiddenFromAgents(id)
            HStack {
                Toggle("Hide from Agents", isOn: Binding(get: { hidden }, set: { shouldHide in
                    busy = true
                    session.setWalletHiddenFromAgents(id, shouldHide) { saved in
                        busy = false
                        refresh(wallet)
                        error = saved ? nil : !shouldHide && today == nil
                            ? "Couldn’t open the local signing ledger. Check this Mac’s storage."
                            : "Couldn’t update agent visibility."
                    }
                }))
                .toggleStyle(.checkbox).tint(QuickPalette.selectionFill).disabled(!enabled || busy)
                Spacer()
                Button(wallet.paused ? "Resume Signing" : "Pause Signing") {
                    if wallet.paused { session.walletWindows?.resume(id); return }
                    guard let entry = session.storedEntry(id) else { return }
                    busy = true
                    session.setWalletPaused(true, entry: entry, password: "") { problem in busy = false; error = problem }
                }
                .controlSize(.small).disabled(busy)
            }
            Text(!enabled ? "Agent access is off for this database." :
                    hidden ? "Hidden from agents · Agents cannot see this wallet or request payments" :
                    wallet.paused ? "Signing paused · Wallet password required to resume" :
                    today == nil ? "Local signing ledger not set up on this Mac." : "Visible to agents · Approval required each time")
                .font(.system(size: 11)).foregroundStyle(secondary).padding(.top, 6)
            if let error { Text(error).font(.caption).foregroundStyle(Palette.error(dark: dark)) }
        }
        .font(.system(size: 13)).padding(.top, 16)
    }

    private var log: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Signing log on this Mac").font(.headline)
            if records.isEmpty { Text("No local records.").foregroundStyle(secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.summary).fontWeight(.medium)
                            Text([record.time.formatted(), record.chainID.map(WalletChain.name) ?? "Typed data", record.status].joined(separator: " · "))
                                .font(.caption).foregroundStyle(secondary)
                            Text(record.digest).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
            }.frame(height: min(340, CGFloat(records.count) * 100))
        }
        .padding(16).frame(width: 370).foregroundStyle(QuickPalette.text(dark: dark)).background(QuickPalette.surface(dark: dark))
    }
    #endif
}
