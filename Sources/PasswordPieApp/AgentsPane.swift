#if PP_DIRECT
import AppKit
import PasswordPieAgent
import PasswordPieCore
import SwiftUI

/// Preferences > Agents (r03 design): action-first layout for local AI agents, one-click installers,
/// crypto wallet payment signing, databases & shared secrets, and compact operational controls.
/// See "Agents use a secret without seeing it" in docs/UX.md.
struct AgentsPane: View {
    @ObservedObject var access: AgentAccess
    @ObservedObject var session: VaultSession

    @Environment(\.colorScheme) private var colorScheme
    @State private var activeSheet: AgentsSheet?
    @State private var copiedKey: String?
    @State private var walletSpentToday: [String: UInt64?] = [:]
    @State private var walletError: String?
    @State private var busyWalletIDs: Set<UUID> = []

    private var dark: Bool { colorScheme == .dark }
    private var note: Font { .system(size: 11) }

    private enum AgentsSheet: Identifiable, Equatable {
        case reviewWaiting
        case signingLog
        case editShared(database: String)
        case standingPermissions
        case activityLog
        case unattendedMac

        var id: String {
            switch self {
            case .reviewWaiting: return "reviewWaiting"
            case .signingLog: return "signingLog"
            case .editShared(let database): return "editShared:\(database)"
            case .standingPermissions: return "standingPermissions"
            case .activityLog: return "activityLog"
            case .unattendedMac: return "unattendedMac"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            masterSection
            if access.pendingReviewCount > 0 {
                waitingBanner
            }
            group("Notifications") { notificationsSection }
            group("Connect agents") { connectSection }
            group("Crypto payments") { cryptoSection }
            group("Databases & visible secrets") { databaseSection }
            group("Permissions & activity") { permissionsSection }
        }
        .onAppear {
            refreshAll()
            access.announceRequests()
            Task { await access.inbox.refreshNotificationAuthorization() }
        }
        .onDisappear {
            access.clearConnectNotice()
        }
        .onChange(of: session.locked) { _, _ in
            refreshWalletSpending()
        }
        .onChange(of: session.openDatabasePaths) { _, _ in
            refreshWalletSpending()
        }
        .onChange(of: session.catalogGeneration) { _, _ in
            refreshWalletSpending()
        }
        .task(id: walletAddressKey) {
            while !Task.isCancelled {
                refreshWalletSpending()
                let interval = max(1, WalletSigningLedger.reset(after: Date()).timeIntervalSinceNow)
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            }
        }
        .task {
            // Poll agent MCP configs and CLI symlink while Preferences > Agents is visible so the
            // status dot and Install/Uninstall button update immediately after Terminal or an agent app finishes.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                access.refreshMCPStatus()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access.refreshMCPStatus()
            refreshWalletSpending()
        }
        .onReceive(NotificationCenter.default.publisher(for: WalletService.ledgerChanged)) { _ in
            refreshWalletSpending()
        }
        .sheet(item: $activeSheet) { sheet in
            sheetContent(sheet)
        }
    }

    private var walletAddressKey: String {
        session.agentWallets().map { $0.wallet.address.lowercased() }.sorted().joined(separator: ",")
    }

    private func refreshAll() {
        access.refreshStanding()
        access.refreshRequests(force: true)
        access.refreshMCPStatus()
        refreshWalletSpending()
    }

    private func refreshWalletSpending() {
        guard !session.locked, let ledger = session.walletService?.ledger else {
            walletSpentToday = [:]
            return
        }
        var spent: [String: UInt64?] = [:]
        for item in session.agentWallets() {
            spent[item.wallet.address.lowercased()] = try? ledger.signedToday(address: item.wallet.address)
        }
        walletSpentToday = spent
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneGroupLabel(title).padding(.bottom, 6)
            PaneRule().padding(.bottom, 10)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Master Toggle

    private var masterSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneRule().padding(.bottom, 12)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Allow local AI agents")
                            .font(.system(size: 13, weight: .medium))
                        statusIndicator(
                            dot: access.enabled && access.isListening ? Palette.strengthStrong : Color.secondary.opacity(0.65),
                            text: access.enabled ? (access.isListening ? "Listening" : "Starting…") : "Off",
                            textColor: access.enabled && access.isListening
                                ? (dark ? Color(hex: 0x86D195) : Color(hex: 0x3D7A4A))
                                : Palette.secondaryText(dark: dark)
                        )
                    }
                    Text("You approve each secret use, login, or payment — standing permissions and raw reads are always explicit.")
                        .font(note)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("Allow local AI agents", isOn: Binding(get: { access.enabled }, set: { access.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Allow local AI agents")
                    .accessibilityIdentifier("agents.enabled")
            }
            if let problem = access.problem {
                Text(problem)
                    .font(note)
                    .foregroundStyle(Palette.error(dark: dark))
                    .padding(.top, 6)
            }
            PaneRule().padding(.top, 12)
        }
    }

    // MARK: Waiting for review (above the fold)

    private var waitingBanner: some View {
        HStack(spacing: 12) {
            iconTile(
                systemImage: "tray.and.arrow.down",
                fill: dark ? Palette.brandAccent.opacity(0.24) : Color(hex: 0xF8DEC0),
                stroke: dark ? Palette.brandAccent.opacity(0.45) : Color(hex: 0xE8C398),
                foreground: Palette.accentText(dark: dark)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text("Waiting for review")
                    .font(.system(size: 13, weight: .medium))
                statusIndicator(
                    dot: dark ? Palette.brandAccent : Color(hex: 0xC86D1F),
                    text: Self.waitingSummary(saves: access.waitingSaves.count, requests: access.otherMacRequests),
                    textColor: dark ? Color(hex: 0xF6B469) : Color(hex: 0x8A4510)
                )
            }
            Spacer(minLength: 10)
            Button("Review…") { activeSheet = .reviewWaiting }
                .buttonStyle(BrandPrimaryButtonStyle())
                .accessibilityIdentifier("agents.waiting.review")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(Palette.brandAccent.opacity(dark ? 0.14 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Palette.brandAccent.opacity(dark ? 0.34 : 0.24), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.waitingBanner")
    }

    static func waitingSummary(saves: Int, requests: [AgentAccess.RequestRow]) -> String {
        var parts: [String] = []
        if saves > 0 {
            parts.append(saves == 1 ? "1 saved secret" : "\(saves) saved secrets")
        }
        if !requests.isEmpty {
            let macNames = Array(Set(requests.map(\.record.ask.macName))).sorted()
            let count = requests.count
            if macNames.count == 1, let mac = macNames.first {
                parts.append(count == 1 ? "1 request from \(mac)" : "\(count) requests from \(mac)")
            } else {
                parts.append(count == 1 ? "1 request from another Mac" : "\(count) requests from other Macs")
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Connect agents

    private var connectSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(access.mcpHosts) { host in
                connectHostRow(host)
                subtleRule
            }
            cliRow
            if let notice = access.connectNotice {
                Text(notice)
                    .font(note)
                    .foregroundStyle(Palette.accentText(dark: dark))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .accessibilityIdentifier("agents.connect.status")
            }
            Text("Install adds a “passwordpie” MCP server entry to the config file shown above (or creates the CLI symlink). Uninstall removes it.")
                .font(note)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, access.connectNotice == nil ? 8 : 5)
                .accessibilityIdentifier("agents.connect.footnote")
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        AgentNotificationSettingsRow(access: access, inbox: access.inbox)
    }

    private func connectHostRow(_ host: AgentMCPSetup.Host) -> some View {
        let configured = access.installedMCPHosts.contains(host.kind)
        let activeDot = configured && access.enabled ? Palette.strengthStrong : Color.secondary.opacity(0.6)
        let statusPrefix: String = {
            guard configured else { return "Not installed ·" }
            return access.enabled ? "Configured ·" : "Configured (off) ·"
        }()
        let pathText = access.configPath(for: host)
        return HStack(spacing: 12) {
            AgentHostIcon(kind: host.kind, dark: dark)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                    .font(.system(size: 13, weight: .medium))
                HStack(spacing: 5) {
                    Circle()
                        .fill(activeDot)
                        .frame(width: 6, height: 6)
                    Text(statusPrefix)
                        .font(note)
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                    Text(pathText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button(configured ? "Uninstall" : "Install") {
                    if configured {
                        access.uninstallMCPHost(host)
                    } else {
                        access.installMCPHost(host)
                    }
                }
                .buttonStyle(QuietActionButtonStyle(width: 74, muted: configured))
                .accessibilityIdentifier("agents.mcp.\(configured ? "uninstall" : "install").\(host.name)")

                copyIconButton(key: "mcp.\(host.name)", help: "Copy \(host.name) setup (\(host.place))") {
                    copyWithFeedback(host.text, key: "mcp.\(host.name)")
                }
                .accessibilityIdentifier("agents.mcp.copy.\(host.name)")
            }
        }
        .padding(.vertical, 8)
    }

    private var cliRow: some View {
        let linked = access.isCLILinked
        let pathText = AgentAccess.tilde(access.linkURL.path)
        return HStack(spacing: 12) {
            AgentCLIIcon(dark: dark)
            VStack(alignment: .leading, spacing: 2) {
                Text("Command-line tool")
                    .font(.system(size: 13, weight: .medium))
                HStack(spacing: 5) {
                    Circle()
                        .fill(linked ? Palette.strengthStrong : Color.secondary.opacity(0.6))
                        .frame(width: 6, height: 6)
                    Text(linked ? "Linked ·" : "Not linked ·")
                        .font(note)
                        .foregroundStyle(.secondary)
                    Text(pathText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button(linked ? "Uninstall" : "Install") {
                    if linked {
                        access.removeLink()
                    } else {
                        access.createLink()
                    }
                }
                .buttonStyle(QuietActionButtonStyle(width: 74, muted: linked))
                .disabled(access.toolURL == nil)
                .accessibilityIdentifier("agents.cli.link")

                copyIconButton(key: "cli", help: "Copy link command") {
                    copyWithFeedback(access.linkCommand, key: "cli")
                }
                .accessibilityIdentifier("agents.cli.copy")
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: Crypto payments

    private var cryptoSection: some View {
        let wallets = session.agentWallets()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow agents to request crypto payments")
                        .font(.system(size: 13, weight: .medium))
                    Text("Wallets in enabled databases are visible to agents unless hidden. Eligible stablecoin transfers within your daily threshold can use Touch ID; other requests require your wallet password.")
                        .font(note)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("Allow agents to request crypto payments", isOn: Binding(
                    get: { access.walletPaymentsEnabled },
                    set: { access.setWalletPaymentsEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!access.enabled)
                .accessibilityLabel("Allow agents to request crypto payments")
                .accessibilityIdentifier("agents.walletPayments")
            }
            .padding(.bottom, 10)
            subtleRule

            if session.locked {
                Text("Unlock PasswordPie to manage crypto wallets for agents.")
                    .font(note)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10)
            } else if wallets.isEmpty {
                Text("No crypto wallets in open databases yet. Add a wallet to let agents request signed payments.")
                    .font(note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 10)
            } else {
                ForEach(wallets) { item in
                    walletRow(item)
                    subtleRule
                }
            }

            if let walletError {
                Text(walletError)
                    .font(note)
                    .foregroundStyle(Palette.error(dark: dark))
                    .padding(.top, 6)
            }

            HStack {
                Button("+ Add Wallet…") {
                    session.walletWindows?.edit(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(session.locked ? Palette.secondaryText(dark: dark) : Palette.accentText(dark: dark))
                .disabled(session.locked)
                .accessibilityIdentifier("agents.wallets.add")

                Spacer()

                Button("View signing log…") {
                    activeSheet = .signingLog
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .disabled(session.locked)
                .accessibilityIdentifier("agents.wallets.log")
            }
            .padding(.top, 10)
        }
    }

    private func walletRow(_ item: VaultSession.AgentWalletItem) -> some View {
        let wallet = item.wallet
        let spent = walletSpentToday[wallet.address.lowercased()] ?? nil
        let busy = busyWalletIDs.contains(item.id)
        let fraction = min(1.0, Double(spent ?? 0) / Double(max(1, wallet.dailyLimitMicros)))
        return HStack(spacing: 12) {
            warmIconTile("wallet.bifold")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(item.entry.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if !wallet.network.isEmpty {
                        Text(wallet.network)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(dark ? Palette.secondaryText(dark: true) : Color(hex: 0x5D4F40))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4.5)
                                    .fill(dark ? Color.white.opacity(0.09) : Color(hex: 0xEFE5D5))
                            )
                    }
                    Text(Self.shortAddress(wallet.address))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !item.databaseEnabled {
                    statusIndicator(
                        dot: Color.secondary.opacity(0.55),
                        text: "Database access is off",
                        textColor: Palette.secondaryText(dark: dark)
                    )
                } else if item.hidden {
                    statusIndicator(
                        dot: Color.secondary.opacity(0.55),
                        text: "Hidden from agents",
                        textColor: Palette.secondaryText(dark: dark)
                    )
                } else if wallet.paused {
                    statusIndicator(
                        dot: Color.secondary.opacity(0.65),
                        text: "Signing paused · Wallet password to resume",
                        textColor: Palette.secondaryText(dark: dark)
                    )
                } else {
                    HStack(spacing: 8) {
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(dark ? Color.white.opacity(0.14) : Color(hex: 0xE4D9C8))
                                .frame(width: 68, height: 4)
                            Capsule()
                                .fill(Palette.brandAccent)
                                .frame(width: max(spent ?? 0 > 0 ? 4 : 0, 68 * fraction), height: 4)
                        }
                        Text("\(spent.map(CryptoWallet.dollars) ?? "—")/\(CryptoWallet.dollars(wallet.dailyLimitMicros))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Palette.text(dark: dark))
                        Text("today · \(item.quickSignReady ? "Touch ID" : "Password")")
                            .font(note)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if !item.databaseEnabled {
                    Button("Limits…") {
                        session.walletWindows?.edit(item.entry)
                    }
                    .buttonStyle(QuietActionButtonStyle(width: 66))
                    .disabled(busy)
                    .accessibilityIdentifier("agents.wallet.limits.\(item.entry.title)")
                } else if item.hidden {
                    Button("Show") {
                        setWalletHidden(item, false)
                    }
                    .buttonStyle(QuietActionButtonStyle(width: 64))
                    .disabled(busy)
                    .help("Make this wallet visible to agents")
                    .accessibilityLabel("Show \(item.entry.title) to agents")
                    .accessibilityIdentifier("agents.wallet.show.\(item.entry.title)")

                    Button("Limits…") {
                        session.walletWindows?.edit(item.entry)
                    }
                    .buttonStyle(QuietActionButtonStyle(width: 66))
                    .disabled(busy)
                    .accessibilityIdentifier("agents.wallet.limits.\(item.entry.title)")
                } else if wallet.paused {
                    Button("Resume") {
                        session.walletWindows?.resume(item.id)
                    }
                    .buttonStyle(QuietActionButtonStyle(width: 70))
                    .disabled(busy)
                    .accessibilityIdentifier("agents.wallet.resume.\(item.entry.title)")

                    walletMoreMenu(item, spent: spent, busy: busy)
                } else {
                    Button("Limits…") {
                        session.walletWindows?.edit(item.entry)
                    }
                    .buttonStyle(QuietActionButtonStyle(width: 66))
                    .disabled(busy)
                    .accessibilityIdentifier("agents.wallet.limits.\(item.entry.title)")

                    Button("Pause") {
                        pauseWallet(item)
                    }
                    .buttonStyle(QuietActionButtonStyle(width: 64))
                    .disabled(busy)
                    .accessibilityIdentifier("agents.wallet.pause.\(item.entry.title)")

                    walletMoreMenu(item, spent: spent, busy: busy)
                }
            }
        }
        .padding(.vertical, 9)
        .opacity(access.enabled && access.walletPaymentsEnabled ? 1 : 0.6)
    }

    private func walletMoreMenu(_ item: VaultSession.AgentWalletItem, spent: UInt64?, busy: Bool) -> some View {
        Menu {
            Button("Edit Limits…") {
                session.walletWindows?.edit(item.entry)
            }
            if spent == nil {
                Button("Set up on this Mac") {
                    walletError = session.enrollWallet(item.id)
                        ? nil
                        : "Couldn’t open the local signing ledger. Check this Mac’s storage."
                    refreshWalletSpending()
                }
            }
            Divider()
            Button("Hide from Agents", role: .destructive) {
                setWalletHidden(item, true)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.secondaryText(dark: dark))
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Palette.card(dark: dark))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(dark ? 0.22 : 0.16), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(busy)
        .help("More actions for \(item.entry.title)")
        .accessibilityLabel("More actions for \(item.entry.title)")
        .accessibilityIdentifier("agents.wallet.more.\(item.entry.title)")
    }

    private func setWalletHidden(_ item: VaultSession.AgentWalletItem, _ hidden: Bool) {
        walletError = nil
        busyWalletIDs.insert(item.id)
        session.setWalletHiddenFromAgents(item.id, hidden) { saved in
            busyWalletIDs.remove(item.id)
            refreshWalletSpending()
            if !saved {
                walletError = "Couldn’t update agent visibility for “\(item.entry.title)”."
            }
        }
    }

    private func pauseWallet(_ item: VaultSession.AgentWalletItem) {
        walletError = nil
        busyWalletIDs.insert(item.id)
        session.setWalletPaused(true, entry: item.entry, password: "") { problem in
            busyWalletIDs.remove(item.id)
            refreshWalletSpending()
            walletError = problem
        }
    }

    static func shortAddress(_ address: String) -> String {
        guard address.count > 12 else { return address }
        return "\(address.prefix(6))…\(address.suffix(4))"
    }

    // MARK: Databases & shared secrets

    private var databaseSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(session.databasePaths, id: \.self) { path in
                databaseRow(path)
                subtleRule
            }
            if session.agentDatabaseNeedsUnlock, let waiting = session.agentWaitingLine {
                Text(waiting)
                    .font(note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
            }
            saveDatabaseRow
        }
    }

    private func databaseRow(_ path: String) -> some View {
        let name = URL(fileURLWithPath: path).lastPathComponent
        let isOpen = session.openDatabasePaths.contains(path) && !session.locked
        let mayUse = session.agentsMayUse(path)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                warmIconTile("cylinder.split.1x2")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(title(path))
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        statusIndicator(
                            dot: isOpen ? Palette.strengthStrong : Color.secondary.opacity(0.6),
                            text: databaseState(path),
                            textColor: Palette.secondaryText(dark: dark)
                        )
                    }
                    Text(sharedSummary(for: path, isOpen: isOpen, mayUse: mayUse))
                        .font(note)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                HStack(spacing: 12) {
                    if isOpen && mayUse {
                        Button("Edit Visible…") {
                            activeSheet = .editShared(database: path)
                        }
                        .buttonStyle(QuietActionButtonStyle(width: 92))
                        .accessibilityIdentifier("agents.editShared.\(name)")
                    }
                    Toggle("Agents may use “\(title(path))”", isOn: Binding(
                        get: { session.agentsMayUse(path) },
                        set: { session.setAgentsMayUse(path, $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!session.openDatabasePaths.contains(path) || session.agentSwitchUnreadable(path))
                    .accessibilityLabel("Agents may use “\(title(path))”")
                    .accessibilityIdentifier("agents.mayUse.\(name)")
                }
            }
            if session.agentSwitchUnreadable(path) {
                Text("A newer version of PasswordPie set this. This version counts it as off and leaves it as it is.")
                    .font(note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 38)
            }
            if session.agentDatabaseNeedsUnlock, session.agentLockedDatabasePaths.contains(path) {
                DatabaseUnlockField(session: session, path: path, startOpen: true)
                    .id(path)
                    .padding(.leading, 38)
            }
        }
        .padding(.vertical, 9)
    }

    private func sharedSummary(for path: String, isOpen: Bool, mayUse: Bool) -> String {
        guard isOpen else { return session.locked ? "Unlock to view visible items" : "Not open" }
        guard mayUse else { return "Agent access is off" }
        let sharing = session.agentSharing(in: path)
        let folders = session.agentFolders(in: path).filter { sharing.isShared(folder: $0) }
        let topFolders = folders.compactMap(\.last)
        let itemsCount = session.agentSharedEntries(in: path).count
        var parts: [String] = []
        if !topFolders.isEmpty {
            let shown = topFolders.prefix(2).joined(separator: ", ")
            let extra = topFolders.count - 2
            parts.append(extra > 0 ? "\(shown), +\(extra) folders" : shown)
        }
        if itemsCount > 0 {
            parts.append(itemsCount == 1 ? "+1 item" : "+\(itemsCount) items")
        }
        if parts.isEmpty { return "No secrets visible yet" }
        return "Visible: " + parts.joined(separator: ", ")
    }

    private var saveDatabaseRow: some View {
        let open = session.agentOpenDatabases
        let chosen = session.agentDatabasePath
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Save new secrets to")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                if open.count > 1 || (open.count == 1 && open[0] != chosen) {
                    PaneMenu(title: "Save new secrets to", value: title(chosen)) {
                        Picker("Save new secrets to", selection: Binding(
                            get: { session.agentDatabasePath },
                            set: { session.chooseAgentDatabase($0) }
                        )) {
                            ForEach(open, id: \.self) { option in
                                Text(title(option) + (option == session.databaseURL.path ? " (current)" : "")).tag(option)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.inline)
                    }
                    .accessibilityIdentifier("agents.saveDatabase")
                } else {
                    Text(title(chosen))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("agents.saveDatabase")
                }
            }
            if !open.contains(chosen), !session.locked {
                Text("Agents cannot save a new item while “\(title(chosen))” is not open or agents may not use it.")
                    .font(note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 10)
    }

    // MARK: Permissions & activity

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            standingSummaryRow
            subtleRule
            activitySummaryRow
            subtleRule
            unattendedSummaryRow
            if let result = access.revokeAllResult {
                Text(result)
                    .font(note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
    }

    private var standingSummaryRow: some View {
        let activeCount = access.standing.count + access.oneUseApprovals.count + access.grantsFromRequests.flatMap(\.grants).count
        let agentNames = Array(Set(access.standing.map(\.agentName))).sorted()
        let subtitle: String = {
            if session.locked { return "Unlock PasswordPie to view" }
            if activeCount == 0 {
                return access.anyGrants ? "None active on this Mac" : "None · Every use asks"
            }
            if agentNames.isEmpty {
                return activeCount == 1 ? "1 active" : "\(activeCount) active"
            }
            return "\(activeCount) active · \(agentNames.prefix(3).joined(separator: ", "))"
        }()
        return HStack(spacing: 12) {
            warmIconTile("checkmark.shield")
            VStack(alignment: .leading, spacing: 2) {
                Text("Standing permissions")
                    .font(.system(size: 13, weight: .medium))
                statusIndicator(
                    dot: activeCount > 0 ? Palette.strengthStrong : Color.secondary.opacity(0.55),
                    text: subtitle,
                    textColor: Palette.secondaryText(dark: dark)
                )
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button("Manage…") {
                    activeSheet = .standingPermissions
                }
                .buttonStyle(QuietActionButtonStyle(width: 78))
                .accessibilityIdentifier("agents.standing.manage")

                if access.anyGrants {
                    RevokeAllButton(access: access, width: 82, identifier: "agents.revokeAll")
                }
            }
        }
        .padding(.vertical, 9)
    }

    private var activitySummaryRow: some View {
        let count = access.activity.count
        let subtitle: String = {
            guard let latest = access.activity.first else { return "No agent activity yet · 90-day local log" }
            let rel = RelativeDateTimeFormatter()
            rel.unitsStyle = .abbreviated
            let ago = rel.localizedString(for: latest.time, relativeTo: Date())
            return "\(count) \(count == 1 ? "event" : "events") · Last \(ago) · Secrets & wallet signatures"
        }()
        return HStack(spacing: 12) {
            warmIconTile("clock.arrow.circlepath")
            VStack(alignment: .leading, spacing: 2) {
                Text("Activity log")
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(note)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Button("View Log…") {
                activeSheet = .activityLog
            }
            .buttonStyle(QuietActionButtonStyle(width: 86))
            .accessibilityIdentifier("agents.activity.view")
        }
        .padding(.vertical, 9)
    }

    private var unattendedSummaryRow: some View {
        let on = session.agentKeepUnlocked || access.askOtherMacs
        let subtitle: String = {
            var enabled: [String] = []
            if session.agentKeepUnlocked { enabled.append("Keep unlocked") }
            if access.askOtherMacs { enabled.append("Ask other Macs") }
            if enabled.isEmpty { return "Off · Keep unlocked & remote approvals" }
            return "On · " + enabled.joined(separator: " · ")
        }()
        return HStack(spacing: 12) {
            warmIconTile("desktopcomputer")
            VStack(alignment: .leading, spacing: 2) {
                Text("Unattended Mac")
                    .font(.system(size: 13, weight: .medium))
                statusIndicator(
                    dot: on ? Palette.brandAccent : Color.secondary.opacity(0.55),
                    text: subtitle,
                    textColor: Palette.secondaryText(dark: dark)
                )
            }
            Spacer(minLength: 8)
            Button("Configure…") {
                activeSheet = .unattendedMac
            }
            .buttonStyle(QuietActionButtonStyle(width: 86))
            .accessibilityIdentifier("agents.unattended.configure")
        }
        .padding(.vertical, 9)
    }

    // MARK: Sheets

    @ViewBuilder
    private func sheetContent(_ sheet: AgentsSheet) -> some View {
        switch sheet {
        case .reviewWaiting:
            AgentsSheetContainer(title: "Waiting for review", subtitle: "Saved secrets and approval requests from your other Macs.", close: { activeSheet = nil }) {
                reviewWaitingBody
            }
        case .signingLog:
            AgentsSheetContainer(title: "Wallet signing log", subtitle: "Recent local signatures recorded on this Mac.", close: { activeSheet = nil }) {
                signingLogBody
            }
        case .editShared(let database):
            AgentsSheetContainer(title: "Visible to agents", subtitle: title(database), close: { activeSheet = nil }) {
                sharedSecretsBody(in: database)
            }
        case .standingPermissions:
            AgentsSheetContainer(title: "Standing permissions", subtitle: "Reusable approvals kept in your open databases.", close: { activeSheet = nil }) {
                standingPermissionsBody
            }
        case .activityLog:
            AgentsSheetContainer(title: "Agent activity", subtitle: "Kept for 90 days in ~/Library/Application Support/PasswordPie/agent-activity.jsonl. Never holds a value.", close: { activeSheet = nil }) {
                AgentActivitySheetBody(access: access)
            }
        case .unattendedMac:
            AgentsSheetContainer(title: "Unattended Mac", subtitle: "For a Mac running scheduled agent jobs with nobody sitting at it.", close: { activeSheet = nil }) {
                unattendedMacBody
            }
        }
    }

    private var reviewWaitingBody: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                PaneGroupLabel("Saves waiting for you")
                PaneRule()
                if noneOpen {
                    noneOpenText
                } else {
                    Text(Self.savesExplained)
                        .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if access.waitingSaves.isEmpty {
                        Text("None.").font(note).foregroundStyle(.secondary)
                    }
                    ForEach(access.waitingSaves) { proposal in
                        let database = access.database(of: proposal)
                        WaitingSaveRow(
                            proposal: database.map { session.agentSavePlaced(proposal, in: $0) } ?? proposal,
                            preview: database.flatMap { session.agentSavePreview(proposal, in: $0) },
                            mac: access.macText(proposal),
                            database: session.agentOpenDatabases.count > 1 ? database.map(title) : nil,
                            problem: access.saveProblems[proposal.id],
                            save: { Task { await access.saveProposal(proposal) } },
                            reject: { Task { await access.rejectProposal(proposal) } }
                        )
                        PaneRule()
                    }
                    if access.waitingSaves.count >= 2 {
                        RejectAllSavesButton(access: access)
                    }
                    if let problem = access.rejectAllProblem {
                        Text(problem).font(note).foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                PaneGroupLabel("Requests from other Macs")
                PaneRule()
                if noneOpen {
                    noneOpenText
                } else {
                    OtherMacRequestsSection(access: access, session: session)
                }
            }
        }
    }

    struct WalletLogDisplayRow {
        let label: String
        let address: String
        let record: WalletSigningLedger.Record
    }

    static func deduplicatedSigningLog(
        wallets: [VaultSession.AgentWalletItem],
        readLog: (String) -> [WalletSigningLedger.Record]
    ) -> [WalletLogDisplayRow] {
        var namesByAddress: [String: (displayAddress: String, titles: [String])] = [:]
        var order: [String] = []
        for item in wallets {
            let key = item.wallet.address.lowercased()
            if namesByAddress[key] == nil {
                namesByAddress[key] = (item.wallet.address, [item.entry.title])
                order.append(key)
            } else if !namesByAddress[key]!.titles.contains(item.entry.title) {
                namesByAddress[key]!.titles.append(item.entry.title)
            }
        }
        return order.flatMap { key -> [WalletLogDisplayRow] in
            guard let info = namesByAddress[key] else { return [] }
            let label = info.titles.joined(separator: " / ")
            return readLog(info.displayAddress).map {
                WalletLogDisplayRow(label: label, address: info.displayAddress, record: $0)
            }
        }.sorted { $0.record.time > $1.record.time }
    }

    private var signingLogBody: some View {
        let wallets = session.agentWallets()
        let records = Self.deduplicatedSigningLog(wallets: wallets) { address in
            (try? session.walletService?.ledger.log(address: address)) ?? []
        }
        return VStack(alignment: .leading, spacing: 10) {
            if records.isEmpty {
                Text("No wallet signatures have been recorded on this Mac yet.")
                    .font(note).foregroundStyle(.secondary)
            } else {
                ForEach(Array(records.prefix(100).enumerated()), id: \.offset) { _, row in
                    let isSigned = row.record.status == "signed"
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(row.label).font(.system(size: 12, weight: .medium))
                            Text(Self.shortAddress(row.address))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text(row.record.time.formatted(date: .abbreviated, time: .shortened))
                                .font(note).foregroundStyle(.secondary)
                            Spacer()
                            Text(isSigned ? "Signed" : "Reserved")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(isSigned ? Palette.secondaryText(dark: dark) : Palette.accentText(dark: dark))
                            Text("·").font(note).foregroundStyle(.secondary)
                            Text(row.record.chainID.map(WalletChain.name) ?? "Typed data")
                                .font(note).foregroundStyle(.secondary)
                        }
                        Text(row.record.summary).font(.system(size: 12))
                        Text(row.record.digest)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    PaneRule()
                }
            }
        }
    }

    @ViewBuilder
    private func sharedSecretsBody(in path: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Agents see nothing until you make it visible, and every use still asks you. Tip: keep the keys and tokens agents need in a folder such as Agents or Developer, and make the folder visible.")
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let folders = session.agentFolders(in: path)
            if folders.isEmpty {
                Text("This database has no folders. Make items visible one by one from their details.")
                    .font(note).foregroundStyle(.secondary)
            } else {
                Text("Folders").font(.system(size: 12, weight: .medium)).padding(.top, 2)
                ForEach(folders, id: \.self) { folder in
                    Toggle(isOn: Binding(
                        get: { session.agentSharing(in: path).isShared(folder: folder) },
                        set: { session.setFolderSharedWithAgents(folder, $0, in: path) }
                    )) {
                        Text(folder.last ?? "")
                            .padding(.leading, CGFloat(folder.count - 1) * 14)
                    }
                    .toggleStyle(.checkbox)
                    .help(folder.joined(separator: " / "))
                }
            }
            let items = session.agentSharedEntries(in: path)
            if !items.isEmpty {
                Text("Items visible on their own").font(.system(size: 12, weight: .medium)).padding(.top, 6)
                ForEach(items) { entry in
                    HStack {
                        Text(entry.title)
                        if !entry.groupPath.isEmpty {
                            Text(entry.groupPath.joined(separator: " / ")).font(note).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Hide") { session.setSharedWithAgents(entry.id, false) }
                            .controlSize(.small)
                    }
                }
            }
            PaneRule().padding(.top, 6)
            Text(Self.mayUseNote)
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var standingPermissionsBody: some View {
        if session.locked {
            Text("Unlock PasswordPie to see standing permissions. They are kept in the databases that hold the items.")
                .font(note).foregroundStyle(.secondary)
        } else if noneOpen, !access.anyGrants {
            noneOpenText
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.standingNote)
                    .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !access.enabled, !access.standing.isEmpty {
                    Text("Agent access is off: these do nothing until it is on again.").font(note).foregroundStyle(.secondary)
                }
                if access.standingWaitsForPremium {
                    Text(Self.premiumEndedNote).font(note).foregroundStyle(.secondary)
                }
                if access.standing.isEmpty {
                    Text(access.anyGrants ? "None in force on this Mac. The database still holds some (ended, or made on another Mac)." : "None. Every use asks.")
                        .font(note).foregroundStyle(.secondary)
                }
                let groups = access.standingByDatabase
                ForEach(groups) { group in
                    if groups.count > 1 {
                        Text(title(group.database)).font(.system(size: 13, weight: .semibold)).padding(.top, 4)
                    }
                    ForEach(group.grants) { grant in
                        StandingRow(grant: grant) { access.revoke(grant, in: group.database) }
                        PaneRule()
                    }
                }
                MadeFromRequestsList(access: access, session: session)
                if access.anyGrants {
                    RevokeAllButton(access: access, width: 86, identifier: "agents.standing.revokeAll")
                }
                if let result = access.revokeAllResult {
                    Text(result).font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var unattendedMacBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Keep unlocked while this Mac is awake", isOn: Binding(
                get: { session.agentKeepUnlocked },
                set: { session.setKeepAgentDatabaseUnlocked($0) }
            ))
            .accessibilityIdentifier("agents.keepUnlocked")

            Text(Self.keepUnlockedNote)
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(Self.keepUnlockedWarning)
                .font(note).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agents.keepUnlocked.warning")
            if session.agentKeepUnlocked, !session.locked, !session.keepsAgentDatabaseUnlocked {
                Text("Not in force now: it applies only while agent access is on and one database is the only one open, agents may use it, and no Chrome passwords are shown.")
                    .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            PaneRule().padding(.vertical, 4)

            Toggle("Ask on my other Macs when nobody answers here", isOn: Binding(
                get: { access.askOtherMacs },
                set: { access.setAskOtherMacs($0) }
            ))
            .accessibilityIdentifier("agents.askOtherMacs")
            Text(Self.askOtherMacsNote)
                .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Shared helpers & tested copy constants

    private var subtleRule: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.065))
            .frame(height: 1)
    }

    private func warmIconTile(_ systemImage: String) -> some View {
        iconTile(
            systemImage: systemImage,
            fill: dark ? Color.white.opacity(0.08) : Color(hex: 0xEFE5D5),
            stroke: dark ? Color.white.opacity(0.12) : Color(hex: 0xE3D7C4),
            foreground: Palette.secondaryText(dark: dark)
        )
    }

    private func iconTile(systemImage: String, fill: Color, stroke: Color, foreground: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(foreground)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 6.5).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 6.5).strokeBorder(stroke, lineWidth: 0.75))
    }

    private func statusIndicator(dot: Color, text: String, textColor: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dot)
                .frame(width: 6, height: 6)
            Text(text)
                .font(note)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func copyIconButton(key: String, help: String, action: @escaping () -> Void) -> some View {
        let copied = copiedKey == key
        return Button(action: action) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(copied ? Palette.strengthStrong : Palette.secondaryText(dark: dark))
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Palette.card(dark: dark))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(dark ? 0.22 : 0.16), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(copied ? "Copied" : help)
    }

    private func copyWithFeedback(_ text: String, key: String) {
        Self.copy(text)
        copiedKey = key
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            if copiedKey == key { copiedKey = nil }
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func title(_ path: String) -> String {
        session.databasePaths.firstIndex(of: path).map { session.databaseMenuTitles[$0] } ?? URL(fileURLWithPath: path).lastPathComponent
    }

    private var noneOpen: Bool { session.agentOpenDatabases.isEmpty }

    private var noneOpenText: some View {
        Text(session.locked
             ? "Unlock PasswordPie to see this. It is kept in the databases."
             : "No open database may be used by agents. Turn on a database under Databases & visible secrets first.")
            .font(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func databaseState(_ path: String) -> String {
        if session.locked { return "Locked" }
        if session.openDatabasePaths.contains(path) { return "Open" }
        return session.openingOthers ? "Opening…" : "Not open"
    }

    static let askOtherMacsNote = "For a job that runs again from the same project folder on a Mac nobody sits at. When nobody answers an agent's window here in 2 minutes, the request is written into the database, and you can allow it in Preferences > Agents on another Mac: the job's next run passes. A job that has exited is not started again, and one that starts in a new folder (a fresh git worktree) asks again. The approval arrives only after the database file has travelled to that Mac and back through your sync tool. A setting of this Mac."

    static let mayUseNote = "Agents reach only what is visible in a database whose switch is on. Off, agents reach nothing in it, whatever is marked visible there, and turning it off also ends the standing permissions kept in it. The setting is kept in the database, so it is the same on every Mac that uses the file. A switch can be turned only while its database is open."

    static let keepUnlockedNote = "On this Mac the lock no longer protects the open database: what is visible to agents and the standing permissions you give are the whole protection. Being idle does not lock it; the Mac sleeping, logging out or restarting, the screen locking, switching users and Lock still do. A setting of this Mac, not of the file."

    static let keepUnlockedWarning = "For agents to work with nobody there, this Mac has to stay logged in, with no screen lock. Anyone who reaches this Mac then reaches everything on it, not only the open database: its files, its keychain, its browsers and its keys. Turn it on only on a Mac that holds nothing but what agents need."

    static let savesExplained = "An agent that makes a key can hand it to PasswordPie with passwordpie save, and you answer in its window. A save waits here when you chose Decide Later, when nobody answered its window, or when it was made while this Mac keeps its database unlocked. Each shows where it would go; you never see the value. Save asks for Touch ID."

    static let standingNote = "Choose Allow for 7 days ▾ in an agent's approval window to stop it asking every time, for the same items, agent, project and program (a login: the same item, site and agent, in any project). Each is kept in the database that holds its items. This agent session is free; 8 hours and longer need Premium."

    static let premiumEndedNote = "Premium has ended on this Mac: the ones for 8 hours or longer do nothing until it is back."
}

// MARK: - Supporting Views & Styles

private struct QuietActionButtonStyle: ButtonStyle {
    var width: CGFloat? = nil
    var muted: Bool = false
    var destructive: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    private var dark: Bool { colorScheme == .dark }

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = {
            if destructive { return Palette.error(dark: dark) }
            if muted { return dark ? Palette.secondaryText(dark: true) : Color(hex: 0x6B5B4B) }
            return Palette.text(dark: dark)
        }()
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, width == nil ? 10 : 6)
            .frame(minWidth: width, minHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Palette.card(dark: dark).opacity(configuration.isPressed ? 0.78 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(dark ? 0.22 : 0.16), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(dark ? 0.16 : 0.04), radius: 0.5, x: 0, y: 0.5)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct AgentCLIIcon: View {
    let dark: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6.5)
                .fill(dark ? Color(hex: 0x181614) : Color(hex: 0x2B2520))
            Image(systemName: "terminal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(hex: 0xFFF6E7))
        }
        .frame(width: 26, height: 26)
    }
}

private struct AgentsSheetContainer<Content: View>: View {
    let title: String
    let subtitle: String
    let close: () -> Void
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            PaneRule()

            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }

            PaneRule()

            HStack {
                Spacer()
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(BrandPrimaryButtonStyle())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 440)
        .background(Palette.windowSurface(dark: colorScheme == .dark))
        .tint(Palette.brandAccent)
    }
}

private struct RevokeAllButton: View {
    @ObservedObject var access: AgentAccess
    let width: CGFloat
    let identifier: String
    @State private var confirming = false

    var body: some View {
        Button("Revoke All") { confirming = true }
            .buttonStyle(QuietActionButtonStyle(width: width, destructive: true))
            .accessibilityIdentifier(identifier)
            .confirmationDialog("Revoke all standing permissions?", isPresented: $confirming) {
                Button("Revoke All", role: .destructive) { access.revokeAll() }
            } message: {
                Text(access.revokeAllQuestion)
            }
    }
}

private struct RejectAllSavesButton: View {
    @ObservedObject var access: AgentAccess
    @State private var confirming = false

    var body: some View {
        Button("Reject All") { confirming = true }
            .accessibilityIdentifier("agents.saves.rejectAll")
            .confirmationDialog(
                AgentAccess.rejectAllQuestion(access.waitingSaves.count), isPresented: $confirming, titleVisibility: .visible
            ) {
                Button("Reject All", role: .destructive) { Task { await access.rejectAllProposals() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(AgentAccess.rejectAllWarning)
            }
    }
}

private struct AgentActivitySheetBody: View {
    @ObservedObject var access: AgentAccess
    @State private var filter = ""
    private var note: Font { .system(size: 11) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Filter by agent, project or item", text: $filter)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
            let records = access.activity(matching: filter)
            if records.isEmpty {
                Text(access.activity.isEmpty ? "No agent has asked for anything yet." : "Nothing matches.")
                    .font(note).foregroundStyle(.secondary)
            } else {
                ForEach(Array(records.prefix(100).enumerated()), id: \.offset) { _, record in
                    ActivityRow(record: record)
                    PaneRule()
                }
            }
        }
    }
}

private struct WaitingSaveRow: View {
    let proposal: AgentProposal
    let preview: Result<AgentSaveChange, AgentSaveApply.Problem>?
    let mac: String
    let database: String?
    let problem: String?
    let save: () -> Void
    let reject: () -> Void

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM, HH:mm")
        return formatter
    }()

    private var what: (text: String, savable: Bool) {
        switch preview {
        case .success(let change)?: return (VaultBroker.changeText(change), true)
        case .failure(let problem)?: return (problem.message, false)
        case nil: return ("", false)
        }
    }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(proposal.agentName).font(.system(size: 12, weight: .medium))
                    Text("\(Self.time.string(from: proposal.created)), \(mac)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(proposal.title).font(.system(size: 12))
                    if !proposal.folder.isEmpty {
                        Text("(\(proposal.folder.joined(separator: "/")))").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Text(proposal.fieldValue.label).font(.system(size: 12))
                }
                if let database {
                    Text("in \(database)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(what.text).font(.system(size: 11)).foregroundStyle(what.savable ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                if let reason = proposal.reason {
                    Text("“\(reason)”").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(AgentAccess.tilde(proposal.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let problem {
                    Text(problem).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button("Reject", action: reject).controlSize(.small)
            Button(action: save) { Label("Save", systemImage: "touchid") }
                .controlSize(.small)
                .disabled(!what.savable)
                .help("Confirm with Touch ID or your login password")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents.save.\(proposal.id)")
    }
}

private struct StandingRow: View {
    let grant: AgentGrant
    let revoke: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(grant.agentName).font(.system(size: 12, weight: .medium))
                    Text(AgentAccess.endText(grant)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(grant.labels.joined(separator: ", ")).font(.system(size: 12)).lineLimit(2)
                if let program = grant.program {
                    Text(program.display).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if grant.kind == .login {
                    Text(AgentAccess.loginScope(grant)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(AgentAccess.tilde(grant.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Button("Revoke", action: revoke).controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct ActivityRow: View {
    let record: AgentActivityRecord

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(Self.time.string(from: record.time)).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(record.agent).font(.system(size: 12, weight: .medium))
                Text(record.outcomeText).font(.system(size: 11)).foregroundStyle(record.outcome == .argumentSeen ? .orange : .secondary)
                if let via = record.via {
                    Text("via \(via)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(record.kind).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !record.items.isEmpty {
                Text(record.items.joined(separator: ", ")).font(.system(size: 12)).lineLimit(2)
            }
            if let command = record.command {
                Text(command).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text(AgentAccess.tilde(record.project)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .help(record.chain.map { "\($0.path) (\($0.signature))" }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }
}
#endif
