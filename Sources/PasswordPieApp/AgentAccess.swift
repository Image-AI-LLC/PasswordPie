#if PP_DIRECT
import AppKit
import Combine
import Darwin
import Foundation
import PasswordPieAgent
import PasswordPieCore

/// Agent access in the app: the switch, `agent.sock` (only while the switch is on), the broker, the approval windows and
/// the activity log. See docs/AGENTS.md and "Agents" in docs/UX.md.
@MainActor
final class AgentAccess: ObservableObject {
    @Published private(set) var enabled: Bool
    /// Whether agents may request crypto wallet payment signatures (Preferences > Agents > Crypto payments).
    @Published private(set) var walletPaymentsEnabled: Bool
    /// Why the socket could not be opened, for the Agents pane.
    @Published private(set) var problem: String?
    /// Which MCP hosts currently have `passwordpie` registered in their config.
    @Published private(set) var installedMCPHosts: Set<AgentMCPSetup.Kind> = []
    /// Active config file path per installed MCP host (e.g. `~/.grok/config.toml` vs `~/.cursor/mcp.json`).
    @Published private(set) var mcpConfigPaths: [AgentMCPSetup.Kind: String] = [:]
    /// Whether `~/.local/bin/passwordpie` currently links to this app's CLI binary.
    @Published private(set) var isCLILinked = false
    /// Outcome of the last one-click agent installer action (cleared when the action completes or expires).
    @Published private(set) var installNotice: String?
    /// Latest status line to display under Connect agents (auto-clears once the pending change completes or expires).
    @Published private(set) var connectNotice: String?
    /// The newest activity first.
    @Published private(set) var activity: [AgentActivityRecord] = []
    /// What the command-line link button last did.
    @Published private(set) var linkStatus: String?
    /// The standing permissions in force on this Mac, newest first, for the Agents pane. Empty while locked.
    @Published private(set) var standing: [AgentGrant] = []
    /// The same, by the database that keeps them, for the pane's list; a database with none in force is left out.
    @Published private(set) var standingByDatabase: [StandingGroup] = []
    /// An open database holds standing permissions of any Mac: Revoke All has something to remove.
    @Published private(set) var anyGrants = false
    /// What the last Revoke All did, said once its writes have landed.
    @Published private(set) var revokeAllResult: String?

    /// The standing permissions in force kept in one database.
    struct StandingGroup: Identifiable, Equatable {
        let database: String
        let grants: [AgentGrant]
        var id: String { database }
    }
    /// The saves agents proposed that wait for the owner, oldest first, for the Agents pane. Empty while locked.
    @Published private(set) var waitingSaves: [AgentProposal] = []
    /// Why saving one from the list did not work, by its id.
    @Published private(set) var saveProblems: [String: String] = [:]
    /// Why Reject All did not work.
    @Published private(set) var rejectAllProblem: String?

    /// Requests nobody answered on the Mac that asked, waiting less than 48 hours, newest first, in every database open
    /// to agents; this Mac's own included. For Preferences > Agents > Requests from other Macs.
    @Published private(set) var otherMacRequests: [RequestRow] = []
    /// How many of them this Mac has not announced yet: the menu-bar dot and the panel's notice row.
    @Published private(set) var unannouncedRequests = 0
    /// One-use approvals not used yet, and grants made from requests, for the pane, where they can be taken back.
    @Published private(set) var oneUseApprovals: [RequestRow] = []
    @Published private(set) var grantsFromRequests: [StandingGroup] = []
    /// Why the last Reject or Reject All of requests did not work.
    @Published private(set) var requestsProblem: String?
    /// "Ask on my other Macs when nobody answers here": this Mac's setting, off unless the owner turns it on.
    @Published private(set) var askOtherMacs: Bool
    /// How PasswordPie alerts the owner for live local agent requests (menu bar badge is always shown).
    @Published private(set) var notificationMode: AgentRequestNotificationMode

    /// A record in the database that keeps it.
    struct RequestRow: Identifiable, Equatable {
        let database: String
        let record: AgentWaitingRequest
        var id: String { record.id }
    }

    /// The announced-ids preference: per database path, the ids of requests already announced on this Mac.
    static let announcedKey = "agentAnnouncedRequests"

    let session: VaultSession
    let broker: VaultBroker
    let walletService: WalletService
    let approver: AgentApprovalController
    let walletApprover: WalletSignApprovalWindow
    let inbox: AgentRequestInbox
    let grants: StandingPermissions
    let saves: AgentSaves
    /// Requests nobody answered here, recorded for the owner's other Macs (docs/WAITING_REQUESTS.md).
    let waitingRequests: WaitingRequests
    /// Touch ID (or the login password) for saving a proposal from the list. Tests stand in an answer.
    private let confirmation: OwnerConfirmation
    private var watching: AnyCancellable?
    /// A request was let through by a standing permission: the menu-bar pie shows its dot.
    var onSilentUse: (() -> Void)?
    private let log: AgentActivityLog
    private let server: AgentServer
    private let defaults: UserDefaults
    private let socketPath: String?
    /// Where `passwordpie` is linked on the PATH.
    let linkFolder: URL
    /// Home folder inspected read-only for agent MCP registration status (injectable for tests).
    let homeDirectory: URL
    /// Temp directory for `.command` installer launchers (injectable for tests).
    let installerDirectory: URL
    /// LaunchServices open hook (injectable for tests).
    private let openURL: @MainActor (URL) -> Bool
    /// LaunchServices handler-availability check for deeplinks (injectable for tests).
    private let canOpenURL: @MainActor (URL) -> Bool
    /// Tracks an in-flight transient Connect agents notice so it clears as soon as the expected state lands or expires.
    private var pendingConnectNotice: PendingConnectNotice?

    private struct PendingConnectNotice {
        let hostKind: AgentMCPSetup.Kind?
        let expectedInstalled: Bool?
        let expiresAt: Date
    }

    /// Pending items awaiting owner review in Preferences > Agents.
    var pendingReviewCount: Int { waitingSaves.count + otherMacRequests.count }

    /// Called when a request waits for an unlock: the app shows its lock screen.
    var onNeedsUnlock: (() -> Void)? {
        get { broker.onNeedsUnlock }
        set { broker.onNeedsUnlock = newValue }
    }

    /// Tests pass a socket under /tmp, a log in a temporary folder, their own defaults, approver, Premium check and server
    /// peer check.
    init(
        session: VaultSession,
        defaults: UserDefaults = .standard,
        socketPath: String? = nil,
        logURL: URL = AgentActivityLog.defaultURL,
        approver: AgentApprovalController? = nil,
        confirmation: OwnerConfirmation? = nil,
        hasPremium: @escaping @MainActor () -> Bool = appHasPremium,
        mac: String = AgentMacIdentity.current,
        macName: @escaping @MainActor () -> String = { Host.current().localizedName ?? "this Mac" },
        requestsStateURL: URL? = nil,
        peerCheck: (@Sendable (Int32) -> Bool)? = nil,
        linkFolder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        installerDirectory: URL? = nil,
        openURL: (@MainActor (URL) -> Bool)? = nil,
        canOpenURL: (@MainActor (URL) -> Bool)? = nil
    ) {
        self.session = session
        self.defaults = defaults
        self.socketPath = socketPath
        self.linkFolder = linkFolder
        self.homeDirectory = homeDirectory
        self.installerDirectory = installerDirectory ?? logURL.deletingLastPathComponent().appendingPathComponent("installers", isDirectory: true)
        self.openURL = openURL ?? { NSWorkspace.shared.open($0) }
        self.canOpenURL = canOpenURL ?? { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil }
        let storedEnabled = defaults.object(forKey: AgentConstants.enabledKey) as? Bool
        enabled = storedEnabled ?? true
        walletPaymentsEnabled = defaults.object(forKey: AgentConstants.walletPaymentsEnabledKey) as? Bool ?? true
        notificationMode = AgentRequestNotificationMode.load(from: defaults)
        let log = AgentActivityLog(url: logURL)
        self.log = log
        let inbox = AgentRequestInbox()
        self.inbox = inbox
        let resolvedApprover: AgentApprovalController = approver ?? Self.debugApprover() ?? AgentApprovalController(show: { [weak inbox] model in
            inbox?.enqueueSecret(model)
            return {}
        })
        self.approver = resolvedApprover
        let relay = ActivityRelay(log: log)
        // Kept in the custom data of the database that holds the items; Premium is this app's own check, never anything in
        // a request.
        let grants = StandingPermissions(
            mac: mac,
            hasPremium: { hasPremium() },
            read: { [weak session] path in session?.agentGrants(in: path) },
            write: { [weak session] path, edit, done in
                guard let session else { return done(false) }
                session.changeAgentGrants(in: path, edit, then: done)
            },
            databases: { [weak session] in session?.agentGrantDatabases ?? [] }
        )
        self.grants = grants
        let broker = VaultBroker(vault: session, approver: resolvedApprover, grants: grants, activity: relay) { false }
        let walletURL = logURL.deletingLastPathComponent().appendingPathComponent("wallet-signatures.sqlite")
        walletService = WalletService(session: session, ledger: WalletSigningLedger(url: walletURL))
        let walletApprover = WalletSignApprovalWindow(show: { [weak inbox] model in
            inbox?.enqueueWallet(model)
            return {}
        })
        self.walletApprover = walletApprover
        walletService.approver = walletApprover
        walletService.quickSign = WalletQuickSignStore.live(beside: walletURL)
        broker.wallets = walletService
        broker.folders = DotenvFolderCheck()
        broker.mac = mac
        let saves = AgentSaves(session: session)
        broker.saves = saves
        self.saves = saves
        // Kept in the custom data of the database that holds the items; the setting is this Mac's preference, off unless
        // the owner turns it on.
        let waiting = WaitingRequests(
            mac: mac, macName: { macName() }, hasPremium: { hasPremium() },
            isOn: { defaults.bool(forKey: AgentConstants.askOtherMacsKey) },
            // Beside the activity log unless a test says otherwise: a test that keeps its log in a temporary folder keeps
            // this there too.
            local: AgentRequestsLocalFile(url: requestsStateURL ?? logURL.deletingLastPathComponent().appendingPathComponent(AgentRequestsLocalFile.fileName)),
            read: { [weak session] path in session?.agentCustomData(in: path) },
            write: { [weak session] path, edit, done in
                guard let session else { return done(false) }
                session.changeAgentCustomData(in: path, edit, then: done)
            },
            databases: { [weak session] in session?.agentOpenDatabases ?? [] }
        )
        broker.waitingRequests = waiting
        self.waitingRequests = waiting
        askOtherMacs = defaults.bool(forKey: AgentConstants.askOtherMacsKey)
        // A grant made on another Mac from a request counts only while its record says approved and names it.
        grants.fromRequest = { [weak waiting] grant, database in waiting?.lastingEnd(of: grant, in: database) }
        self.confirmation = confirmation ?? Self.debugConfirmation() ?? SystemOwnerConfirmation()
        self.broker = broker
        server = AgentServer(
            handler: { request, caller in await broker.handle(request, from: caller) },
            peerCheck: peerCheck ?? AgentServer.isPasswordPieCLI
        )
        broker.isEnabled = { [weak self] in self?.enabled ?? false }
        broker.isWalletPaymentsEnabled = { [weak self] in self?.walletPaymentsEnabled ?? false }
        // "Keep unlocked while this Mac is awake" in force: nobody is at this Mac to answer a save's window.
        broker.isUnattended = { [weak session] in session?.keepsAgentDatabaseUnlocked ?? false }
        broker.onWaitingChanged = { [weak session, weak inbox] waiting in
            session?.agentWaitingLine = AgentWaiting.lockScreenLine(waiting)
            inbox?.updateUnlockWaiting(waiting)
        }
        inbox.modeProvider = { [weak self] in self?.notificationMode ?? .defaultMode }
        walletService.onConfirmationStateChanged = { [weak inbox] id, active in
            inbox?.setExternalAuthenticating(id, active: active)
        }
        self.approver.onDecision = { [weak self, weak inbox] id, decision in
            let expired = decision == .dismissed && (self?.enabled == true) && (self?.session.locked == false)
            inbox?.remove(id, expired: expired)
        }
        self.walletApprover.onDecision = { [weak self, weak inbox] id, decision in
            if decision == .touchID {
                // Keep authentication guard active immediately across the async hop into WalletService Touch ID.
                inbox?.setExternalAuthenticating(id, active: true)
            }
            let expired = decision == .dismissed && (self?.enabled == true) && (self?.session.locked == false)
            inbox?.remove(id, expired: expired)
        }
        relay.appended = { [weak self] record in
            self?.activity.insert(record, at: 0)
            if record.ranUnderGrant { self?.onSilentUse?() }
        }
        grants.onChange = { [weak self] in self?.refreshStanding() }
        saves.onChange = { [weak self] in self?.refreshSaves() }
        activity = log.records().reversed()
        // A merge can bring an answer, or leave one of this Mac's records due to expire; and it can bring grants and
        // requests from the other Mac, which the pane reads again.
        session.onMerged = { [weak self, weak broker] in
            self?.refreshStanding()
            Task { await broker?.expireWaitingRequests() }
        }
        waiting.onChange = { [weak self] in self?.refreshRequests() }
        session.agentAccessExplicitlyEnabled = (storedEnabled == true)
        session.agentAccessOn = enabled
        served = (Set(session.agentOpenDatabases), session.agentLockedDatabases)
        savesGoTo = session.agentDatabasePath
        // Already needed at launch: only a change into needing it asks again, not the first change of anything else.
        neededUnlock = session.agentDatabaseNeedsUnlock
        refreshStanding()
        refreshMCPStatus()
        // A copy of the file merged in from another Mac can bring proposals made there.
        // and requests and answers made there.
        watching = session.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.refreshSaves()
            self?.refreshRequests()
        }
    }

    private static func debugConfirmation() -> OwnerConfirmation? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PASSWORDPIE_AGENT_APPROVE"] == nil ? nil : DebugConfirmation()
        #else
        return nil
        #endif
    }

    /// Debug builds only: `PASSWORDPIE_AGENT_APPROVE` shows the window, then answers it without Touch ID, so the whole
    /// path can be run and screenshotted on a Mac nobody is sitting at (`AgentApprovalScript`). Release builds ignore it.
    private static func debugApprover() -> AgentApprovalController? {
        #if DEBUG
        guard let script = ProcessInfo.processInfo.environment["PASSWORDPIE_AGENT_APPROVE"] else { return nil }
        return AgentApprovalController(confirmation: DebugConfirmation(), show: { model in
            let close = AgentApprovalController.window(for: model)
            AgentApprovalScript.run(AgentApprovalScript.steps(script), on: model)
            return close
        })
        #else
        return nil
        #endif
    }

    /// The browser bridge an approved login waits in; turning access off withdraws it there.
    private weak var bridge: BrowserBridge?

    /// `passwordpie login`: fills through the browser extension (docs/AGENTS.md, "Website login").
    func attachBrowser(_ bridge: BrowserBridge) {
        self.bridge = bridge
        broker.logins = AgentLoginBridge(session: session, bridge: bridge)
    }

    /// At launch: open the socket when the switch is on.
    func start() {
        if enabled {
            openSocket()
            if notificationMode == .systemNotification {
                Task { await inbox.requestNotificationAuthorizationIfNeeded() }
            }
        }
    }

    /// The switch in Preferences > Agents. Off closes the socket at once.
    func setEnabled(_ on: Bool) {
        enabled = on
        session.agentAccessOn = on
        defaults.set(on, forKey: AgentConstants.enabledKey)
        if on {
            openSocket()
            if notificationMode == .systemNotification {
                Task { await inbox.requestNotificationAuthorizationIfNeeded() }
            }
        } else {
            server.stop()
            approver.withdrawAll()
            walletApprover.withdrawAll()
            inbox.clearForVaultLock()
            bridge?.withdrawAgentLoginForAccessOff()
            problem = nil
            // "This agent session" permissions end; the others stay and do nothing until it is on again.
            grants.endSessions()
            // An approved command's output that arrives after access is on again waits for the owner's Save.
            broker.vaultStateChanged(voidingApprovals: true)
        }
    }

    func setNotificationMode(_ mode: AgentRequestNotificationMode) {
        notificationMode = mode
        defaults.set(mode.rawValue, forKey: AgentRequestNotificationMode.defaultsKey)
        if mode == .systemNotification {
            Task { await inbox.requestNotificationAuthorizationIfNeeded() }
        } else {
            inbox.notifications.removeDelivered(identifier: AgentNotificationPayload.liveIdentifier)
        }
    }

    /// The Crypto payments toggle in Preferences > Agents. Off immediately withdraws any open wallet signing window.
    func setWalletPaymentsEnabled(_ on: Bool) {
        walletPaymentsEnabled = on
        defaults.set(on, forKey: AgentConstants.walletPaymentsEnabledKey)
        if !on { walletApprover.withdrawAll() }
        broker.vaultStateChanged()
    }

    /// Read-only check of Claude Code, Codex, Antigravity, Grok Build configs and the CLI symlink.
    /// Automatically clears transient progress notices once the expected install/uninstall state lands or expires.
    func refreshMCPStatus(now: Date = Date()) {
        var found = Set<AgentMCPSetup.Kind>()
        var paths: [AgentMCPSetup.Kind: String] = [:]
        for kind in AgentMCPSetup.Kind.allCases {
            if let path = AgentMCPSetup.activeConfigPath(kind, home: homeDirectory) {
                found.insert(kind)
                paths[kind] = path
            }
        }
        if found != installedMCPHosts {
            installedMCPHosts = found
        }
        if paths != mcpConfigPaths {
            mcpConfigPaths = paths
        }
        let linked = linkIsCurrent
        if linked != isCLILinked {
            isCLILinked = linked
        }
        if let pending = pendingConnectNotice {
            let landed = pending.hostKind.flatMap { kind in
                pending.expectedInstalled.map { found.contains(kind) == $0 }
            } ?? false
            if landed || now >= pending.expiresAt {
                clearConnectNotice()
            }
        }
    }

    /// Clears any lingering Connect agents notice when leaving the Agents pane.
    func clearConnectNotice() {
        pendingConnectNotice = nil
        if installNotice != nil { installNotice = nil }
        if connectNotice != nil { connectNotice = nil }
    }

    /// Exact config file path displayed for `host` (active config when installed, or target file for Install).
    func configPath(for host: AgentMCPSetup.Host) -> String {
        if let active = mcpConfigPaths[host.kind] {
            return active
        }
        if case .openURLOrTerminal(let url, _, _) = host.install {
            let usesTerminal = AgentMCPSetup.prefersTerminalInstall(host.kind, home: homeDirectory) || !canOpenURL(url)
            if usesTerminal, host.kind == .grokBuild {
                return "~/.grok/config.toml"
            }
        }
        return host.configPath
    }

    /// Launches the agent's own installer via LaunchServices (`open` / Terminal / desktop deeplink).
    func installMCPHost(_ host: AgentMCPSetup.Host, now: Date = Date()) {
        switch host.install {
        case .terminalCommand(let script, let prefix):
            launchTerminalScript(
                script: script,
                prefix: prefix,
                host: host,
                targetPath: host.configPath,
                uninstall: false,
                now: now
            )
        case .openURLOrTerminal(let url, let script, let prefix):
            if !AgentMCPSetup.prefersTerminalInstall(host.kind, home: homeDirectory), canOpenURL(url), openURL(url) {
                let message = "Opening \(host.name) to add \(AgentMCPSetup.serverName) to \(host.configPath)…"
                installNotice = message
                connectNotice = message
                pendingConnectNotice = PendingConnectNotice(
                    hostKind: host.kind,
                    expectedInstalled: true,
                    expiresAt: now.addingTimeInterval(15)
                )
            } else {
                let target = host.kind == .grokBuild ? "~/.grok/config.toml" : host.configPath
                launchTerminalScript(
                    script: script,
                    prefix: prefix,
                    host: host,
                    targetPath: target,
                    uninstall: false,
                    now: now
                )
            }
        }
    }

    /// Launches the agent's own uninstaller script in Terminal.app so the user can cleanly remove PasswordPie.
    func uninstallMCPHost(_ host: AgentMCPSetup.Host, now: Date = Date()) {
        launchTerminalScript(
            script: host.uninstall.script,
            prefix: host.uninstall.prefix,
            host: host,
            targetPath: configPath(for: host),
            uninstall: true,
            now: now
        )
    }

    private func launchTerminalScript(
        script: String,
        prefix: String,
        host: AgentMCPSetup.Host,
        targetPath: String,
        uninstall: Bool,
        now: Date
    ) {
        do {
            let scriptURL = try writePrivateInstallerScript(script, prefix: prefix)
            let opened = openURL(scriptURL)
            let message: String
            if opened {
                message = uninstall
                    ? "Removing \(AgentMCPSetup.serverName) from \(targetPath) in Terminal…"
                    : "Adding \(AgentMCPSetup.serverName) to \(targetPath) in Terminal…"
                pendingConnectNotice = PendingConnectNotice(
                    hostKind: host.kind,
                    expectedInstalled: !uninstall,
                    expiresAt: now.addingTimeInterval(15)
                )
            } else {
                try? FileManager.default.removeItem(at: scriptURL)
                pendingConnectNotice = nil
                message = uninstall
                    ? "Could not open Terminal to remove \(AgentMCPSetup.serverName) from \(targetPath)."
                    : "Could not open Terminal. Copy the command for \(host.name) instead."
            }
            installNotice = message
            connectNotice = message
        } catch {
            pendingConnectNotice = nil
            let message = uninstall
                ? "Could not prepare the uninstaller for \(host.name)."
                : "Could not prepare the installer for \(host.name). Copy the command instead."
            installNotice = message
            connectNotice = message
        }
    }

    /// Creates a unique `0700` `.command` file inside the private `0700` installer directory using `O_CREAT | O_EXCL | O_NOFOLLOW`
    /// so no symlink or predictable-path race is possible.
    private func writePrivateInstallerScript(_ script: String, prefix: String) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: installerDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installerDirectory.path)
        let fileName = "\(prefix)-\(UUID().uuidString.prefix(8).lowercased()).command"
        let scriptURL = installerDirectory.appendingPathComponent(fileName)
        let fd = Darwin.open(scriptURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o700)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(fd) }
        let bytes = Array(script.utf8)
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { ptr in
                Darwin.write(fd, ptr.baseAddress!.advanced(by: written), bytes.count - written)
            }
            if count < 0 {
                if errno == EINTR { continue }
                try? manager.removeItem(at: scriptURL)
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            written += count
        }
        return scriptURL
    }
    var isListening: Bool { server.isRunning }

    /// The vault locked or unlocked. Locking withdraws every prompt: nothing is handed out while locked. Locked, or another
    /// database in its place, voids every approval of a command save.
    func vaultStateChanged(locked: Bool, anotherDatabase: Bool = false) {
        if locked {
            approver.withdrawAll()
            walletApprover.withdrawAll()
            inbox.clearForVaultLock()
        } else {
            grants.unlocked()
        }
        broker.vaultStateChanged(voidingApprovals: locked || anotherDatabase)
        refreshStanding()
    }

    /// The databases open to agents, and how many that may serve agents were closed, the last time anything changed.
    private var served: (open: Set<String>, closed: Int) = ([], 0)
    /// The default database for agent saves, the last time anything changed.
    private var savesGoTo = ""
    /// A database that may serve agents needed its password the last time anything changed.
    private var neededUnlock = false

    /// Something agents depend on changed: PasswordPie locked or unlocked, a database opened or closed, the list changed,
    /// the default database for agent saves was chosen, or a switch "Agents may use this database" turned. A database
    /// leaving the set open to agents (closing, leaving the list, its switch turning off) withdraws every open window:
    /// what was asked may have been in it. One joining withdraws nothing, and gets what the grant store kept for it (the end
    /// of session grants). One leaving, or another default database for agent saves, voids every approval of a command
    /// save: its output waits for the owner's Save. Requests waiting look again at every change, and one waiting when a
    /// hinted database turns out not to open with this unlock asks for its password (`onNeedsUnlock`).
    func agentStateChanged() {
        if session.locked {
            approver.withdrawAll()
            walletApprover.withdrawAll()
            inbox.clearForVaultLock()
        }
        let needs = session.agentDatabaseNeedsUnlock
        defer { neededUnlock = needs }
        if needs, !neededUnlock, session.agentWaitingLine != nil { onNeedsUnlock?() }
        let now = (open: Set(session.agentOpenDatabases), closed: session.agentLockedDatabases)
        let savesTo = session.agentDatabasePath
        guard now != served || savesTo != savesGoTo else {
            // Sharing or renaming an item can resolve a reference without opening another database.
            broker.vaultStateChanged()
            return
        }
        let left = !served.open.isSubset(of: now.open)
        let moved = savesTo != savesGoTo
        let joined = !now.open.isSubset(of: served.open)
        served = now
        savesGoTo = savesTo
        if left { approver.withdrawAll() }
        if joined { grants.unlocked() }
        broker.vaultStateChanged(voidingApprovals: left || moved)
        refreshStanding()
    }

    // MARK: Standing permissions

    /// Reads the standing permissions in force again, for the pane.
    func refreshStanding() {
        // A grant made from a request is listed under "Allowed from requests", with the request it came from.
        let groups = grants.inForceByDatabase.map { part in
            StandingGroup(database: part.database, grants: part.grants.filter { $0.request == nil }.sorted { $0.created > $1.created })
        }.filter { !$0.grants.isEmpty }
        standing = groups.flatMap(\.grants).sorted { $0.created > $1.created }
        if groups != standingByDatabase { standingByDatabase = groups }
        anyGrants = session.agentGrantDatabases.contains { session.agentHoldsGrants(in: $0) }
        refreshSaves()
        refreshRequests()
    }

    // MARK: Requests from other Macs

    /// What each database open to agents held for requests and grants when they were last read.
    private var readRequests: [String: String]?

    /// Reads the requests again when a database's custom data changed, or when `force`.
    func refreshRequests(force: Bool = false) {
        var read: [String: String] = [:]
        for path in session.agentOpenDatabases {
            let data = session.agentCustomData(in: path)
            read[path] = (data?[AgentWaitingRequests.customDataKey] ?? "") + "\u{0}" + (data?[AgentGrants.customDataKey] ?? "")
        }
        if !force, let last = readRequests, last == read { return }
        readRequests = read
        let listed = waitingRequests.listed.map { RequestRow(database: $0.database, record: $0.record) }
        if listed != otherMacRequests { otherMacRequests = listed }
        let once = waitingRequests.oneUseApprovals.map { RequestRow(database: $0.database, record: $0.record) }
        if once != oneUseApprovals { oneUseApprovals = once }
        let made = Dictionary(grouping: grants.madeFromRequests, by: \.database).map { database, entries in
            StandingGroup(database: database, grants: entries.map(\.grant).sorted { $0.created > $1.created })
        }.sorted { $0.database < $1.database }
        if made != grantsFromRequests { grantsFromRequests = made }
        let count = unannounced.count
        if count != unannouncedRequests {
            let grew = count > unannouncedRequests
            unannouncedRequests = count
            if grew { onRequestsWaiting?() }
        }
        inbox.updateAsyncCounts(otherMacs: unannouncedRequests, waitingSaves: waitingSaves.count)
    }

    /// The listed requests this Mac has not announced: the dot, the notice row.
    private var unannounced: [RequestRow] {
        let announced = defaults.dictionary(forKey: Self.announcedKey) as? [String: [String]] ?? [:]
        return otherMacRequests.filter { !(announced[$0.database] ?? []).contains($0.record.id) }
    }

    /// A request from another Mac began to wait unannounced: the menu-bar pie shows its dot.
    var onRequestsWaiting: (() -> Void)?

    /// Opening the list, Review or × on the notice row: every request listed now is announced, and never raises the dot
    /// again. Ids no longer listed are dropped from the preference.
    func announceRequests() {
        var announced: [String: [String]] = [:]
        for (database, rows) in Dictionary(grouping: otherMacRequests, by: \.database) {
            announced[database] = rows.map(\.record.id).sorted()
        }
        defaults.set(announced, forKey: Self.announcedKey)
        unannouncedRequests = 0
        inbox.updateAsyncCounts(otherMacs: 0, waitingSaves: waitingSaves.count)
    }

    /// The notice row: "1 request from another Mac is waiting".
    static func requestsNotice(_ count: Int) -> String {
        count == 1 ? "1 request from another Mac is waiting" : "\(count) requests from other Macs are waiting"
    }

    /// The setting, beside "Keep unlocked while this Mac is awake".
    func setAskOtherMacs(_ on: Bool) {
        askOtherMacs = on
        defaults.set(on, forKey: AgentConstants.askOtherMacsKey)
    }

    /// The dialog's model for `row`, from this Mac's copy of the items.
    func review(_ row: RequestRow) -> AgentRequestReview {
        let items = Dictionary(session.agentSharedItems().filter { $0.database == row.database }.map { ($0.id, $0) }) { first, _ in first }
        return AgentRequestReview(
            record: row.record, items: items, length: { [weak session] item, field in session?.agentSecret(item, field: field)?.count },
            now: Date(), hasPremium: grants.hasPremium()
        )
    }

    /// Allow in the dialog: Touch ID (or the login password), then one write of that database. Nil when it was written;
    /// else why not, in plain words.
    func approveRequest(_ row: RequestRow, length: AgentRequestLength) async -> String? {
        if length.needsPremium, !grants.hasPremium() { return AgentApprovalRefusal.needsPremium.sentence }
        let who = row.record.ask.macName
        guard await confirmation.confirm(reason: "allow a request from \(who)") else { return "Not approved." }
        let review = review(row)
        guard let rows = review.rows else { return AgentApprovalRefusal.itemMissing.sentence }
        let labels = rows.map { "\($0.folder.isEmpty ? $0.title : $0.folder + "/" + $0.title) › \($0.field)" }
        let database = row.database
        let result = await broker.approveRequest(row.record.id, in: database, length: length, labels: labels) { [weak session] secrets in
            guard let session else { return false }
            let shared = session.agentSharedItems().filter { $0.database == database }
            return secrets.allSatisfy { secret in
                guard let item = shared.first(where: { $0.id == secret.item }) else { return false }
                return session.agentSecret(item, field: AgentField(referenceSuffix: secret.field)) != nil
            }
        }
        refreshRequests(force: true)
        refreshStanding()
        switch result {
        case .success: return nil
        case .failure(let why): return why.sentence
        }
    }

    /// Reject on a row, or in the dialog. No Touch ID, as Deny needs none.
    func rejectRequest(_ row: RequestRow) async {
        let rejected = await broker.rejectRequests([(row.database, row.record.id)])
        refreshRequests(force: true)
        // Answered or expired meanwhile, here or in a file that came back: it has left the list, and nothing failed.
        let stillWaiting = otherMacRequests.contains { $0.database == row.database && $0.record.id == row.record.id }
        requestsProblem = rejected.isEmpty && stillWaiting ? "PasswordPie could not write the database." : nil
    }

    /// Reject All: every request listed, in one write of each database.
    func rejectAllRequests() async {
        let rows = otherMacRequests
        _ = await broker.rejectRequests(rows.map { ($0.database, $0.record.id) })
        refreshRequests(force: true)
        // What was answered or expired meanwhile has left the list; what is still listed could not be written.
        let left = rows.filter { row in otherMacRequests.contains { $0.database == row.database && $0.record.id == row.record.id } }
        requestsProblem = left.isEmpty ? nil : "PasswordPie could not write every database."
    }

    static func rejectAllRequestsQuestion(_ count: Int) -> String { "Reject all \(count) requests from other Macs?" }

    /// Revoke on a one-use approval not used yet: it is rejected.
    func revokeOneUse(_ row: RequestRow) async {
        await waitingRequests.revokeOneUse(where: { $0.id == row.record.id }, in: [row.database])
        refreshRequests(force: true)
        // Still listed: the write did not land, and the approval still counts on the Mac it is for.
        let left = oneUseApprovals.contains { $0.database == row.database && $0.record.id == row.record.id }
        requestsProblem = left ? Self.revokeOneUseFailed : nil
    }

    /// Said when a one-use approval could not be taken back: it still counts.
    static let revokeOneUseFailed = "PasswordPie could not write the database. The approval still counts until it is revoked."

    /// "for M2, until 26 Nov, 16:02", for the pane.
    static func oneUseText(_ record: AgentWaitingRequest) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM, HH:mm")
        let ends = Date(timeIntervalSince1970: record.answer?.ends ?? record.asked)
        return "Once, for \(record.ask.macName), until \(formatter.string(from: ends))"
    }

    // MARK: Saves waiting for the owner

    /// What each database open to agents held for proposals when they were last read, so a change elsewhere in the app
    /// does not read them again.
    private var readSaves: [String: String]?

    func refreshSaves() {
        var read: [String: String] = [:]
        for path in session.agentOpenDatabases { read[path] = session.agentCustomData(in: path)?[AgentProposals.customDataKey] ?? "" }
        if let last = readSaves, last == read { return }
        readSaves = read
        let waiting = (saves.proposals ?? []).filter { $0.state == .pending }
        if waiting != waitingSaves {
            waitingSaves = waiting
            // What Reject All could not do was about the saves that waited then.
            rejectAllProblem = nil
        }
        let ids = Set(waiting.map(\.id))
        if saveProblems.keys.contains(where: { !ids.contains($0) }) { saveProblems = saveProblems.filter { ids.contains($0.key) } }
        inbox.updateAsyncCounts(otherMacs: unannouncedRequests, waitingSaves: waitingSaves.count)
    }

    /// The database that keeps a waiting save, for the pane.
    func database(of proposal: AgentProposal) -> String? {
        saves.databases(holding: proposal.id).first
    }

    /// Save in the list: Touch ID (or the login password), then the item is written. Returns when it is done.
    func saveProposal(_ proposal: AgentProposal) async {
        guard await confirmation.confirm(reason: "save a secret from \(proposal.agentName)") else { return }
        rejectAllProblem = nil
        if case .failed(let why) = await broker.saveProposal(proposal.id) { saveProblems[proposal.id] = why }
        refreshSaves()
    }

    /// Reject in the list. No Touch ID: nothing is written but the answer.
    func rejectProposal(_ proposal: AgentProposal) async {
        rejectAllProblem = nil
        if !(await broker.rejectProposal(proposal.id)) { saveProblems[proposal.id] = "PasswordPie could not write the database." }
        refreshSaves()
    }

    /// Reject All in the list, once the owner said yes to `rejectAllQuestion`. No Touch ID, as for one Reject: every
    /// waiting save, of every agent and Mac, in one write.
    func rejectAllProposals() async {
        let rejected = await broker.rejectAllProposals()
        refreshSaves()
        rejectAllProblem = rejected == nil ? "PasswordPie could not write the database." : nil
    }

    static func rejectAllQuestion(_ count: Int) -> String { "Reject all \(count) waiting saves?" }
    static let rejectAllWarning = "Their values are dropped and cannot be brought back."

    /// "this Mac", or "another Mac" for one made where the same file is used.
    func macText(_ proposal: AgentProposal) -> String {
        proposal.mac == broker.mac ? "on this Mac" : "on another Mac"
    }

    /// Some listed permission outlives its agent session and Premium is not here: it does nothing until Premium is
    /// back. One for an agent session is free and goes on.
    var standingWaitsForPremium: Bool { !grants.hasPremium() && standing.contains(where: \.needsPremium) }

    /// Revoke on a row: that grant, in the database that keeps it.
    func revoke(_ grant: AgentGrant, in database: String) {
        grants.revoke(grant.id, in: database)
    }

    /// Preferences > Agents > Revoke All, and the gear menu's Revoke Agent Permissions: every grant, of every Mac, in every
    /// open database, each file in its own write. Once they have landed, `revokeAllResult` says what was done, and how
    /// many databases that may serve agents are closed and were not changed.
    func revokeAll() {
        let holding = session.agentGrantDatabases.filter { session.agentHoldsGrants(in: $0) }
        let closed = session.agentLockedDatabases
        revokeAllResult = nil
        // One-use approvals not used yet end too, in each open database.
        let open = session.agentOpenDatabases
        Task { [weak self] in
            await self?.waitingRequests.revokeOneUse(where: { _ in true }, in: open)
            guard let self else { return }
            self.refreshRequests(force: true)
            let left = self.oneUseApprovals.filter { open.contains($0.database) }
            self.requestsProblem = left.isEmpty ? nil : Self.revokeOneUseFailed
        }
        grants.revokeAll { [weak self] written in
            guard let self else { return }
            let failed = holding.filter { written[$0] != true }.map(self.session.agentDatabaseName)
            self.revokeAllResult = Self.revokeAllText(removed: holding.count - failed.count, failed: failed, closed: closed)
            self.refreshStanding()
        }
    }

    /// The question Revoke All asks first.
    var revokeAllQuestion: String {
        "Every standing permission in the open databases ends, those given on other Macs too." + Self.closedText(session.agentLockedDatabases, done: false)
    }

    /// What Revoke All did: "Removed from 2 databases. 1 database is locked and was not changed; unlock it and choose
    /// Revoke All again." Only what the files hold now is claimed.
    static func revokeAllText(removed: Int, failed: [String], closed: Int) -> String {
        var text = removed == 1 ? "Removed from 1 database." : "Removed from \(removed) databases."
        if removed == 0, failed.isEmpty { text = "There were none to remove." }
        if !failed.isEmpty {
            let names = failed.map { "“\($0)”" }.joined(separator: ", ")
            text += " \(names) could not be written: choose Revoke All again."
        }
        return text + closedText(closed, done: true)
    }

    /// " 1 database is locked and was not changed; unlock it and choose Revoke All again.", or nothing with none closed.
    private static func closedText(_ closed: Int, done: Bool) -> String {
        guard closed > 0 else { return "" }
        let one = closed == 1
        let subject = one ? "1 database is" : "\(closed) databases are"
        if !done { return " \(subject) locked and will not be changed." }
        return " \(subject) locked and \(one ? "was" : "were") not changed; unlock \(one ? "it" : "them") and choose Revoke All again."
    }

    /// A login permission's line in the Agents pane: what it lets the agent do, on which site. It counts in every project.
    nonisolated static func loginScope(_ grant: AgentGrant) -> String {
        let site = grant.site ?? "its site"
        return grant.submit == true ? "Log in on \(site), any project" : "Fill on \(site) without sending the form, any project"
    }

    /// "until 26 Nov, 16:02", or "until Claude Code quits" for a session permission.
    static func endText(_ grant: AgentGrant) -> String {
        if grant.session != nil { return "until \(grant.agentName) quits (at most 12 hours)" }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM, HH:mm")
        return "until \(formatter.string(from: grant.ends))"
    }

    func stop() {
        server.stop()
    }

    private func openSocket() {
        guard !server.isRunning else { return }
        do {
            try server.start(path: socketPath)
            problem = nil
        } catch {
            problem = "Agents cannot reach PasswordPie: another copy of PasswordPie may be running."
        }
    }

    // MARK: The command-line tool

    /// `PasswordPie.app/Contents/Helpers/passwordpie`, when this is an app bundle that has it.
    var toolURL: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent(AgentConstants.toolPathInBundle)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    var linkURL: URL { linkFolder.appendingPathComponent(AgentConstants.toolName) }

    /// The lines to paste into Claude Code, Codex, Antigravity and Grok Build to add `passwordpie mcp`. The app never edits their files.
    var mcpHosts: [AgentMCPSetup.Host] {
        AgentMCPSetup.hosts(tool: toolURL?.path ?? "/Applications/PasswordPie.app/\(AgentConstants.toolPathInBundle)")
    }

    /// The exact command the button runs, shown beside it, each path quoted for the shell.
    var linkCommand: String {
        let tool = toolURL?.path ?? "/Applications/PasswordPie.app/\(AgentConstants.toolPathInBundle)"
        return "mkdir -p \(Self.shellQuoted(linkFolder.path)) && ln -sf \(Self.shellQuoted(tool)) \(Self.shellQuoted(linkURL.path))"
    }

    /// `~/rest` stays expandable; anything that needs it is single-quoted, with a quote in it written as `'\''`.
    static func shellQuoted(_ path: String) -> String {
        let short = tilde(path)
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/._-+,:@~")
        if short.unicodeScalars.allSatisfy(safe.contains) { return short }
        var prefix = ""
        var rest = short
        if short.hasPrefix("~/") {
            prefix = "~/"
            rest = String(short.dropFirst(2))
        }
        return prefix + "'" + rest.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// True when the link exists and points at this app's tool.
    var linkIsCurrent: Bool {
        guard let tool = toolURL, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) else { return false }
        return URL(fileURLWithPath: target).standardizedFileURL.path == tool.standardizedFileURL.path
    }

    /// Links `passwordpie` into `~/.local/bin`: a folder of this user, so no administrator password. An existing file that
    /// is not a link is left alone.
    func createLink(now: Date = Date()) {
        func finish(_ message: String, transient: Bool = false) {
            linkStatus = message
            connectNotice = message
            pendingConnectNotice = transient
                ? PendingConnectNotice(hostKind: nil, expectedInstalled: nil, expiresAt: now.addingTimeInterval(10))
                : nil
        }
        guard let tool = toolURL else {
            finish("This copy of PasswordPie has no command-line tool.")
            return
        }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: linkFolder, withIntermediateDirectories: true)
            if (try? manager.destinationOfSymbolicLink(atPath: linkURL.path)) != nil {
                try manager.removeItem(at: linkURL)
            } else if manager.fileExists(atPath: linkURL.path) {
                finish("\(Self.tilde(linkURL.path)) already exists and is not a link. Remove it first.")
                return
            }
            try manager.createSymbolicLink(at: linkURL, withDestinationURL: tool)
            refreshMCPStatus(now: now)
            finish("Created symlink \(Self.tilde(linkURL.path)). Add \(Self.tilde(linkFolder.path)) to PATH if needed.", transient: true)
        } catch {
            finish("Could not create the link in \(Self.tilde(linkFolder.path)).")
        }
    }

    /// Removes `~/.local/bin/passwordpie` only when it is a symbolic link pointing at this app's tool.
    func removeLink(now: Date = Date()) {
        func finish(_ message: String, transient: Bool = false) {
            linkStatus = message
            connectNotice = message
            pendingConnectNotice = transient
                ? PendingConnectNotice(hostKind: nil, expectedInstalled: nil, expiresAt: now.addingTimeInterval(10))
                : nil
        }
        guard linkIsCurrent else {
            refreshMCPStatus(now: now)
            finish("\(Self.tilde(linkURL.path)) is not linked to this copy of PasswordPie.")
            return
        }
        do {
            try FileManager.default.removeItem(at: linkURL)
            refreshMCPStatus(now: now)
            finish("Removed symlink \(Self.tilde(linkURL.path)).", transient: true)
        } catch {
            finish("Could not remove \(Self.tilde(linkURL.path)).")
        }
    }

    static func tilde(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Activity

    /// The records whose agent, project, command or items contain `filter`, ignoring case.
    func activity(matching filter: String) -> [AgentActivityRecord] {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return activity }
        return activity.filter { record in
            ([record.agent, record.project, record.command ?? ""] + record.items).contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }
}

#if DEBUG
@MainActor
private final class DebugConfirmation: OwnerConfirmation {
    func confirm(reason: String) async -> Bool { true }
    func cancel() {}
}

/// `PASSWORDPIE_AGENT_APPROVE`, debug builds only: what presses the approval window's buttons when nobody is at the Mac.
/// Steps separated by commas, the first 2 seconds after the window opens and one every 2 seconds after that:
///
/// - `allow`: Allow Once (or Show to Agent).
/// - `deny`: Deny. Any word it does not know is a Deny too.
/// - `lasting`: the lasting button as it stands ("Allow for 7 days"; without Premium "Allow for This Agent Session",
///   which is free); `lasting:8h` a length from its menu (`session`, `8h`, `7d`, `30d`). Without Premium a length
///   longer than the session opens the Premium window and the approval window stays, so `lasting:7d,allow` is the free
///   user's path past it.
/// - `hold`: nothing, for a screenshot of the window as it stands.
/// - `later`: Decide Later, in a save's window: the proposal waits in the list.
///
/// `@/path/to/file` reads the steps from that file each time a window opens, so one run of the app can answer each
/// request differently. A file that cannot be read denies.
enum AgentApprovalScript {
    enum Step: Equatable {
        case allow
        case deny
        case lasting(AgentGrantLength?)
        case hold
        case later
    }

    static func steps(_ script: String, read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }) -> [Step] {
        var text = script.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("@") {
            guard let contents = read(String(text.dropFirst())) else { return [.deny] }
            text = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.split(separator: ",").map { word in
            let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
            switch word {
            case "allow": return .allow
            case "hold": return .hold
            case "later": return .later
            case "lasting": return .lasting(nil)
            default:
                guard word.hasPrefix("lasting:"), let length = AgentGrantLength(rawValue: String(word.dropFirst("lasting:".count))) else {
                    return .deny
                }
                return .lasting(length)
            }
        }
    }

    /// Presses one step every `interval` seconds until the window is answered.
    @MainActor
    @discardableResult
    static func run(_ steps: [Step], on model: AgentApprovalModel, every interval: TimeInterval = 2) -> Task<Void, Never> {
        Task { @MainActor in
            for step in steps {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !model.answered else { return }
                switch step {
                case .allow: model.allow()
                case .deny: model.deny()
                case .lasting(let length): model.allow(for: length ?? model.length)
                case .hold: break
                case .later: model.later()
                }
                // The confirmation answers on a later turn of the main actor.
                for _ in 0..<20 { await Task.yield() }
            }
        }
    }
}
#endif

/// Writes to the activity log and tells the Agents pane.
private final class ActivityRelay: AgentActivityLogging {
    let log: AgentActivityLog
    var appended: ((AgentActivityRecord) -> Void)?

    init(log: AgentActivityLog) {
        self.log = log
    }

    func append(_ record: AgentActivityRecord) {
        log.append(record)
        appended?(record)
    }
}
#endif
