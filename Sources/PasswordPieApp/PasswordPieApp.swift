import AppKit
import Carbon.HIToolbox
import Combine
import PasswordPieCore
import SwiftUI

/// NSApplicationMain alone never installs a delegate when there is no nib, so the entry point does it explicitly.
@main
enum PasswordPieMain {
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        migrateFromLegacyNamespace()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    /// The direct build v0.1.0 had the old ID (`AppNamespace.legacyID`). Before anything reads a preference, bring over what it kept,
    /// once (`LegacyMigration`). Direct channel only: no App Store build ever had the old ID, and the sandbox hides other
    /// apps' preferences anyway.
    @MainActor
    private static func migrateFromLegacyNamespace() {
        #if PP_DIRECT
        guard LegacyMigration.applies else { return }
        LegacyMigration.runOnce(
            legacyPreferences: LegacyMigration.preferences(domain: AppNamespace.legacyID),
            services: LegacyMigration.Services(
                touchID: TouchIDSecretStore().service,
                keyFile: VaultSession.keyFileService,
                premium: PremiumChannel.keychainService,
                premiumAccounts: [PremiumSecret.activation.rawValue]
            ),
            defaultDatabasePath: VaultSession.defaultDatabaseURL.path
        )
        #endif
    }
}

/// A borderless panel that can take key status: Large Type closes on any key press or when it loses focus.
/// It takes the keys without activating the app, because a pinned window can open it while another app is in front.
final class LargeTypeWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { close() }
    override func resignKey() {
        super.resignKey()
        close()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static var shared: AppDelegate?
    private var statusItem: NSStatusItem!
    private var session: VaultSession!
    private var pendingOpenURLs: [URL] = []
    private(set) var panelController: PanelController!
    private(set) var bridge: BrowserBridge!
    private var autoLock: AutoLockMonitor!
    private var hotKey: EventHotKeyRef?
    private var pinnedHotKeys: [EventHotKeyRef] = []
    private var hotKeyHandlerInstalled = false
    private let hotKeySignature: OSType = 0x50506965
    private(set) var largeTypeWindow: NSWindow?
    private struct PinnedAccount {
        let panel: PinnedEntryPanel
        var model: DetailsModel
        var snapshot: VaultEntry
        var contentHeight: CGFloat
    }
    private var pinnedAccounts: [UUID: PinnedAccount] = [:]
    /// Back to front. `NSApp.orderedWindows` is empty while another app is in front, which is when the shortcuts run.
    private var pinnedOrder: [UUID] = []
    private var editorWindow: NSWindow?
    /// The editor's top edge. Its height follows its form, and it grows and shrinks downward from here.
    private var editorTop: CGFloat?
    private var preferencesWindow: NSWindow?
    private let preferencesNavigator = PreferencesNavigator()
    /// Preferences > Import. It outlives the window, so what Apple Passwords sends has somewhere to land.
    private(set) lazy var importFlow = ImportFlow(session: session)
    private let switcherPresence = SwitcherPresence()
    private var aboutWindow: NSWindow?
    private var chromeReviewWindow: NSWindow?
    private var changedOnBothWindow: NSWindow?
    private var moveWindow: NSWindow?
    /// Looks at the open databases' files, so a file a sync tool replaced is read again (docs/UX.md, "The same database
    /// on two Macs").
    private var fileWatcher: DatabaseFileWatcher?
    private var paywallWindow: NSWindow?
    private var scanWindow: NSWindow?
    /// True while the scan window closes because the vault locked: the scan keeps waiting for the unlock.
    private var closingScanForLock = false
    private(set) var otpScan: OTPScanModel!
    #if PP_DIRECT
    private var passwordChangeWindow: NSWindow?
    private(set) var passwordChange: PasswordChangeModel!
    private(set) var updates: UpdateCoordinator!
    /// Agents on this Mac asking for secrets (docs/AGENTS.md). The socket is open only while its switch is on.
    private(set) var agentAccess: AgentAccess!
    /// Anchored / floating non-activating review panel for live local agent requests.
    private var agentRequestPanelController: AgentRequestPanelController?
    private var statusBadgeView: MenuBarStatusBadgeView?
    private var currentStatusMode: StatusItemMode = .idle
    #endif
    private var cancellables = Set<AnyCancellable>()
    #if DEBUG
    private var reporter: StatusReporter?
    private var hotKeyStatus = ""
    #endif

    private let linkBubble = AppLinkBubbleController()

    /// The bubble at the bottom of the screen: a link was made, taken off, or automatic adding stopped for an app.
    private func showLinkBubble(_ notice: AppLinkNotice) {
        switch notice {
        case .linked(let entryID, _, let app):
            guard let entry = session.entry(entryID) else { return }
            linkBubble.show(notice, title: VaultSession.linkTitle(of: entry), siteHost: websiteHost(of: entry)) { [weak self] in
                self?.session.unlinkApp(app, from: entryID)
            }
        case .unlinked(let entryID, _, let app):
            guard let entry = session.entry(entryID) else { return }
            linkBubble.show(notice, title: VaultSession.linkTitle(of: entry), siteHost: websiteHost(of: entry)) { [weak self] in
                self?.session.linkApp(app, to: entryID, manual: true)
            }
        case .autoStopped(let app):
            linkBubble.show(notice, title: nil, siteHost: nil) { [weak self] in
                self?.session.reenableAutoLink(bundleID: app.bundleID)
            }
        }
    }

    /// A pick on a sign-in page added the page's site to the account. Undo takes that website off again; what the page
    /// was filled with stays in its form.
    private func showSiteBubble(_ notice: SiteNotice) {
        guard let entry = session.entry(notice.entry) else { return }
        linkBubble.show(notice, title: VaultSession.linkTitle(of: entry), siteHost: websiteHost(of: entry)) { [weak self] in
            self?.session.removeWebsite(notice.website, from: notice.entry)
        }
    }

    /// The browser extensions fill through the bridge; Fill falls back to keystrokes when it cannot.
    private func startBrowserBridge() {
        bridge = BrowserBridge(session: session)
        bridge.fillTarget = { [weak self] in
            guard let target = self?.panelController.fillTarget else { return nil }
            return FrontApp(target.app, inFront: target.inFront)
        }
        bridge.hidePanel = { [weak self] refocus in self?.panelController.hide(refocusPrevious: refocus) }
        session.onAppLink = { [weak self] notice in self?.showLinkBubble(notice) }
        session.onSiteNotice = { [weak self] notice in self?.showSiteBubble(notice) }
        // The app a copy is for: the one the menu opened over, or with the menu closed (a pinned window) the one in front.
        session.copyTargetApp = { [weak self] in
            guard let target = self?.panelController.fillTarget else { return nil }
            return AppIdentity.linkable(target.app, inFront: target.inFront)
        }
        session.browserFill = { [weak self] entry, mode, website in
            self?.bridge.fill(entry, mode, website: website) ?? false
        }
        session.signInPageCheck = { [weak self] entry, website in self?.bridge.signInPageCheck(entry, website: website) }
        session.passwordFieldCheck = { [weak self] target, answer in
            FocusedField.check(target, panelVisible: { self?.panelController.isVisible ?? true }, answer: answer)
        }
        bridge.onShowPanel = { [weak self] in self?.showFromExtension() }
        #if PP_DIRECT
        bridge.onUpgrade = { [weak self] in self?.showPaywall() }
        #endif
        otpScan = OTPScanModel(session: session)
        otpScan.present = { [weak self] in self?.presentScan() }
        otpScan.codeAdded = { [weak self] id, browser, origin in self?.bridge.expectScannedCode(entryID: id, browser: browser, origin: origin) }
        bridge.onScan = { [weak self] scanned, origin, browser in self?.otpScan.receive(scanned, origin: origin, browser: browser) }
        #if PP_DIRECT
        session.browserReset = { [weak self] entry, address, newPassword in
            self?.bridge.openReset(entry, address: address, newPassword: newPassword) ?? false
        }
        passwordChange = PasswordChangeModel(session: session)
        passwordChange.present = { [weak self] in self?.showPasswordChangeWindow() }
        passwordChange.dismiss = { [weak self] in self?.passwordChangeWindow?.close() }
        bridge.onPasswordChanged = { [weak self] id, host in self?.passwordChange.receive(id, host: host) }
        #endif
        panelController.bridge = bridge
        bridge.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        #if !DEBUG
        // Before anything is opened or written: the socket, the shortcut, Chrome's host manifests.
        OtherApp.makeWayOrExit()
        #endif
        #if PP_DIRECT
        updates = UpdateCoordinator(environment: .live(isIdle: { [weak self] in self?.isIdleForUpdate ?? false }))
        // An update that was waiting goes in before anything shows; the updater starts the new version.
        if updates.installAtLaunch() { exit(0) }
        #endif
        session = VaultSession()
        let watcher = DatabaseFileWatcher { [weak self] files, folders in
            guard let session = self?.session else { return }
            if !files.isEmpty { session.filesChangedOnDisk(files) }
            if !folders.isEmpty { session.lookForCopies(of: folders) }
        }
        fileWatcher = watcher
        session.fileWatcher = watcher
        session.restore()
        #if PP_DIRECT
        // "Keep unlocked while this Mac is awake", for one database agents may use, open alone (docs/UX.md).
        let keepUnlocked: () -> Bool = { [weak self] in MainActor.assumeIsolated { self?.session.keepsAgentDatabaseUnlocked ?? false } }
        #else
        let keepUnlocked: () -> Bool = { false }
        #endif
        autoLock = AutoLockMonitor(settings: session.autoLock, keepUnlocked: keepUnlocked) { [weak self] in
            guard let self, !self.session.locked || self.session.unlocking else { return }
            self.session.lock()
        }
        autoLock.start()
        session.onActivity = { [weak self] in self?.autoLock.registerActivity() }
        session.onAutoLockChange = { [weak self] settings in self?.autoLock.update(settings) }
        buildMainMenu()
        wirePremium()
        panelController = PanelController(session: session)
        session.walletWindows = WalletWindows(session: session)
        session.hidePanel = { [weak self] in self?.panelController.hide() }
        startBrowserBridge()
        #if PP_DIRECT
        startAgentAccess()
        #endif
        buildStatusItem()
        registerHotkey()
        session.$editing
            .receive(on: DispatchQueue.main)
            .sink { [weak self] entry in self?.editingChanged(entry) }
            .store(in: &cancellables)
        // Choosing another kind in a new item's editor renames the window: "New Credit Card".
        session.$editingCategory
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.retitleEditor() }
            .store(in: &cancellables)
        // Large Type shows a secret on screen at screen-saver level; it must not outlive the unlocked vault.
        session.$locked
            .filter { $0 }
            .sink { [weak self] _ in
                self?.closeScanForLock()
                #if PP_DIRECT
                // The question names an account. Closing it is Not Yet: the new password keeps waiting.
                self?.passwordChangeWindow?.close()
                self?.agentAccess?.inbox.clearForVaultLock()
                #endif
                self?.largeTypeWindow?.close()
                self?.largeTypeWindow = nil
                // The Move window names the item and both databases.
                self?.moveWindow?.close()
                // The bubble names an account.
                self?.linkBubble.dismiss(animated: false)
                let pinned = Array(self?.pinnedAccounts.values.map(\.panel) ?? [])
                pinned.forEach { $0.close() }
            }
            .store(in: &cancellables)
        // A scan that arrived while locked shows once the vault is open.
        session.$locked
            .removeDuplicates()
            .filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.otpScan.isWaiting else { return }
                self.otpScan.prepare()
                self.showScanWindow()
            }
            .store(in: &cancellables)
        session.$allEntries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] entries in
                self?.refreshPinnedEntry(entries)
            }
            .store(in: &cancellables)
        #if PP_DIRECT
        // A waiting update goes in once the vault is locked and the lock scene (1.2 s) is over.
        session.$locked
            .removeDuplicates()
            .filter { $0 }
            .delay(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.updates.installIfIdle() }
            .store(in: &cancellables)
        updates.start()
        #endif
        applyDebugHooks()
    }

    #if PP_DIRECT
    /// Nothing an update's restart would interrupt: the vault is locked, nobody is typing on the lock screen, no window
    /// of ours is open (or hidden with the app, which the Dock menu can do while Preferences is open), no scanned code waits
    /// for an unlock, and no alert or file chooser is up and no Touch ID prompt is showing.
    private var isIdleForUpdate: Bool {
        guard session.locked, !session.unlocking, !panelController.isVisible, !otpScan.isWaiting, pinnedAccounts.isEmpty,
              agentRequestPanelController?.isVisible != true,
              NSApp.modalWindow == nil, !session.touchIDBusy, !NSApp.isHidden else { return false }
        let windows = [editorWindow, preferencesWindow, aboutWindow, chromeReviewWindow, changedOnBothWindow, moveWindow, paywallWindow, scanWindow, passwordChangeWindow, largeTypeWindow]
        return !windows.contains { $0?.isVisible == true }
    }
    #endif

    // MARK: Apple Passwords hand-off

    func application(_ application: NSApplication, willContinueUserActivityWithType userActivityType: String) -> Bool {
        VaultSession.isCredentialExchange(userActivityType)
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard VaultSession.isCredentialExchange(userActivity.activityType),
              let token = VaultSession.credentialExchangeToken(from: userActivity.userInfo) else { return false }
        // Preferences > Import says how it went.
        showPreferences(at: .importPasswords)
        session.importFromCredentialExchange(token: token) { [weak self] report in self?.importFlow.receive(report) }
        return true
    }

    /// A save still being written finishes first: quitting in the middle of it would drop the change.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard session.savesPending else { return .terminateNow }
        session.whenSavesSettle { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.flushClipboard()
        #if PP_DIRECT
        updates.appWillTerminate()
        agentAccess.stop()
        #endif
    }

    #if PP_DIRECT
    /// A request that waits for the unlock shows the lock screen; agent use is never activity for auto-lock. Locking
    /// withdraws every approval window.
    private func startAgentAccess() {
        agentAccess = AgentAccess(session: session)
        agentAccess.attachBrowser(bridge)
        agentAccess.onSilentUse = { [weak self] in self?.showSilentUseDot() }
        // A request from another Mac not yet announced: the dot stays until it is, and the panel says so in its notice row.
        // No window opens by itself and no notification is posted (docs/WAITING_REQUESTS.md, "Saying so once").
        agentAccess.onRequestsWaiting = { [weak self] in self?.updateStatusDot() }
        agentAccess.$unannouncedRequests
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusDot()
                self?.panelController.noticeRowChanged()
            }
            .store(in: &cancellables)
        agentAccess.$waitingSaves
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusDot()
            }
            .store(in: &cancellables)
        // Low-interruption inbox + unified anchored/floating review panel for live agent requests.
        let reviewController = AgentRequestPanelController(
            inbox: agentAccess.inbox,
            statusItemRect: { [weak self] in self?.statusItemScreenRect() },
            onUnlockRequested: { [weak self] in
                guard let self else { return }
                if self.session.locked {
                    if self.panelController.isVisible { self.panelController.bringForward() } else { self.panelController.show(.hotkey) }
                } else if self.session.agentDatabaseNeedsUnlock {
                    self.showPreferences(at: .agents)
                }
            },
            onOpenOtherMacs: { [weak self] in
                self?.showPreferences(at: .agents)
            }
        )
        agentRequestPanelController = reviewController
        agentAccess.inbox.onAutoPopUp = { [weak self] in
            self?.agentRequestPanelController?.showFloatingPopUp()
        }
        agentAccess.inbox.onOpenPanel = { [weak self] in
            self?.panelController.hide()
            self?.agentRequestPanelController?.showAnchored()
        }
        agentAccess.inbox.onBadgeChanged = { [weak self] in
            self?.updateStatusDot()
            self?.panelController.noticeRowChanged()
        }

        // Respect the user's notification mode when an agent waits for unlock: never hijack focus when quiet/system mode.
        agentAccess.onNeedsUnlock = { [weak self] in
            guard let self else { return }
            if !self.session.locked && self.session.agentDatabaseNeedsUnlock && self.agentAccess.notificationMode == .popUpWindow {
                self.showPreferences(at: .agents)
            }
        }
        // On the main queue: a published value is read after it is set, not while it is about to be.
        session.agentStateChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.agentAccess.agentStateChanged() }
            .store(in: &cancellables)
        agentAccess.start()
    }
    #endif

    // MARK: Panel

    func toggleFromHotkey() {
        autoLock.registerActivity()
        panelController.toggle(.hotkey)
    }

    /// The extension's toolbar button: opens the panel like the shortcut, but a second click brings it forward instead of closing it.
    func showFromExtension() {
        autoLock.registerActivity()
        if panelController.isVisible, !panelController.lockingOut {
            panelController.bringForward()
        } else {
            panelController.show(.hotkey)
        }
    }

    func hidePanel() { panelController.hide() }

    /// Runs `body` (typically a modal file chooser) without the panel hiding when it loses key status.
    func keepOpen<T>(_ body: () -> T) -> T { panelController.keepOpen(body) }

    /// Shows a file panel once this app is active. See `FilePanelTiming`.
    func presentFilePanel(_ show: @escaping () -> Void) {
        panelController.presentFilePanel(show)
    }

    func passwordTyped() { panelController.passwordTyped() }

    #if PP_DIRECT
    func openAgentRequestPanel() {
        agentAccess?.inbox.openFromBadge()
    }
    #endif

    private func statusItemScreenRect() -> NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func showUnderStatusItem() {
        guard let rect = statusItemScreenRect() else {
            panelController.toggle(.hotkey)
            return
        }
        panelController.toggle(.statusItem(rect))
    }

    // MARK: Windows

    func showLargeType(_ text: String) {
        largeTypeWindow?.close()
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let maxWidth = max(visible.width - 48, 200)
        let maxHeight = max(visible.height - 48, 120)
        let size = LargeTypeMetrics.fit(text: text, maxWidth: maxWidth, maxHeight: maxHeight).size
        let window = LargeTypeWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        // NSPanel hides while the app is inactive by default, and a pinned window can open this with another app in front.
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: LargeTypeView(text: text, maxWidth: maxWidth, maxHeight: maxHeight))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2))
        window.makeKeyAndOrderFront(nil)
        largeTypeWindow = window
    }

    /// False when Large Type is not on screen.
    @discardableResult
    func closeLargeType() -> Bool {
        guard let window = largeTypeWindow, window.isVisible else { return false }
        window.close()
        return true
    }

    /// Shows `entry` in its own window. Pinning it again brings that window forward and leaves it in place.
    func showPinnedEntry(_ entry: VaultEntry) {
        switch pinnedWindowPlacement(openIDs: Array(pinnedAccounts.keys), id: entry.id) {
        case .orderFront:
            updatePinned(entry)
            raisePinned(entry.id)
        case .openNew(let index):
            let model = pinnedModel(for: entry, previous: nil)
            let panel = PinnedEntryPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 160))
            panel.titlebarAppearsTransparent = true
            panel.backgroundColor = MenuPalette.backdrop
            panel.delegate = self
            panel.title = model.title
            panel.contentView = FirstMouseHostingView(rootView: pinnedRoot(model))
            // A panel that cannot be key does not rise by itself. The window on top is the one the shortcuts copy.
            let id = entry.id
            panel.onMouseDown = { [weak self] in
                self?.raisePinned(id)
                self?.panelController.pinnedWindowClicked()
            }
            pinnedAccounts[entry.id] = PinnedAccount(panel: panel, model: model, snapshot: entry, contentHeight: 0)
            placePinned(panel, index: index)
            raisePinned(entry.id)
            syncPinnedHotKeys()
        }
    }

    private func raisePinned(_ id: UUID) {
        pinnedOrder = pinnedOrderRaising(id, in: pinnedOrder)
        pinnedAccounts[id]?.panel.orderFrontRegardless()
    }

    private func updatePinned(_ entry: VaultEntry) {
        guard var account = pinnedAccounts[entry.id] else { return }
        let model = pinnedModel(for: entry, previous: account.model)
        account.model = model
        account.snapshot = entry
        account.panel.title = model.title
        if let host = account.panel.contentView as? FirstMouseHostingView<DetailsView> {
            host.rootView = pinnedRoot(model)
        }
        pinnedAccounts[entry.id] = account
    }

    private func pinnedModel(for entry: VaultEntry, previous: DetailsModel?) -> DetailsModel {
        let model = DetailsModel(entry: entry, session: session, presentation: .pinned, done: {})
        if let previous {
            model.previousOpen = previous.previousOpen
            model.focusedRow = model.rowOrder.contains(previous.focusedRow) ? previous.focusedRow : model.focusedRow
            model.revealed = previous.revealed
        }
        return model
    }

    private func pinnedRoot(_ model: DetailsModel) -> DetailsView {
        DetailsView(model: model) { [weak self] height in
            self?.resizePinned(id: model.entryID, height: height)
        }
    }

    private func refreshPinnedEntry(_ entries: [VaultEntry]) {
        for id in Array(pinnedAccounts.keys) {
            guard let snapshot = pinnedAccounts[id]?.snapshot else { continue }
            guard let entry = activePinnedEntry(entries, id: id) else {
                pinnedAccounts[id]?.panel.close()
                continue
            }
            guard entry != snapshot else { continue }
            showPinnedEntry(entry)
        }
    }

    /// Keeps the title bar where the user put it while the content grows or shrinks.
    private func resizePinned(id: UUID, height: CGFloat) {
        guard var account = pinnedAccounts[id], height != account.contentHeight else { return }
        account.contentHeight = height
        let panel = account.panel
        let oldMaxY = panel.frame.maxY
        panel.setContentSize(NSSize(width: 400, height: height))
        var frame = panel.frame
        frame.origin.y += oldMaxY - frame.maxY
        panel.setFrame(frame, display: true)
        pinnedAccounts[id] = account
    }

    private func placePinned(_ panel: NSPanel, index: Int) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let origin = pinnedWindowOrigin(
            visibleMaxX: visible.maxX,
            visibleMaxY: visible.maxY,
            size: panel.frame.size,
            index: index
        )
        panel.setFrameOrigin(origin)
    }

    /// The item editor is a detached window; the panel hides while it is open.
    private func retitleEditor() {
        guard session.editing != nil else { return }
        editorWindow?.title = editorWindowTitle(choosesKind: session.editingChoosesKind, category: session.editingCategory)
    }

    static func makeEditorWindow(session: VaultSession) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.applyWarmTitlebar()
        // The editor alone has no Dock or ⌘Tab entry to bring it back.
        window.level = .floating
        window.contentView = NSHostingView(rootView: EditorView(session: session))
        return window
    }

    private func editingChanged(_ entry: VaultEntry?) {
        guard entry != nil else {
            editorWindow?.close()
            editorWindow = nil
            return
        }
        if editorWindow == nil {
            let window = Self.makeEditorWindow(session: session)
            window.delegate = self
            window.center()
            editorWindow = window
            editorTop = nil
        }
        retitleEditor()
        panelController.hide(refocusPrevious: false)
        NSApp.activate(ignoringOtherApps: true)
        editorWindow?.makeKeyAndOrderFront(nil)
    }

    private var preferencesView: PreferencesView {
        var view = PreferencesView(session: session, navigator: preferencesNavigator, importFlow: importFlow, bridge: bridge)
        #if PP_DIRECT
        view.updates = updates
        view.agentAccess = agentAccess
        #endif
        return view
    }

    static let preferencesSize = NSSize(width: 760, height: 600)
    static let preferencesMinSize = NSSize(width: 700, height: 460)

    /// Opens Preferences; with `section`, on its pane.
    func showPreferences(at section: PreferencesSection? = nil) {
        preferencesNavigator.open(at: section, newWindow: preferencesWindow == nil)
        if preferencesWindow == nil {
            // The pane list runs to the top of the window, under the title bar. The title stays for the Window menu.
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "\(AppNamespace.appName) Preferences"
            window.titleVisibility = .hidden
            window.applyWarmTitlebar()
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: preferencesView)
            window.contentMinSize = Self.preferencesMinSize
            var size = Self.preferencesSize
            if let screen = NSScreen.main {
                size.height = max(Self.preferencesMinSize.height, min(size.height, screen.visibleFrame.height - 60))
            }
            window.setContentSize(size)
            window.delegate = self
            window.center()
            preferencesWindow = window
        }
        panelController.hide(refocusPrevious: false)
        // Before activating: the app comes to the front as one the switcher lists, with its menu bar.
        syncSwitcherPresence()
        NSApp.activate(ignoringOtherApps: true)
        preferencesWindow?.makeKeyAndOrderFront(nil)
    }

    /// Starts finding out who has Premium (Direct channel: AI agent standing permissions). The App Store build is
    /// completely free with no in-app purchases, so StoreKit is never started and no paywall opens there.
    private func wirePremium() {
        #if PP_DIRECT
        let premium = session.premium
        premium.presentPaywall = { [weak self] in self?.showPaywall() }
        premium.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // After the published value lands: `hasPremium` reads the store, not the sink's argument.
                DispatchQueue.main.async {
                    guard premium.hasPremium, premium.activity.message == nil else { return }
                    self?.paywallWindow?.close()
                }
            }
            .store(in: &cancellables)
        session.premium.start()
        let waiting = pendingOpenURLs
        pendingOpenURLs = []
        openActivationLinks(waiting)
        #endif
    }

    /// passwordpie.com opening `passwordpie://activate?…` in the direct channel. Can arrive before launch has finished
    /// and `session` exists. Ignored in the App Store channel (pure free build, zero hidden unlock path). Any other
    /// `passwordpie://` URL, such as the old `auth` callback, does nothing.
    func application(_ application: NSApplication, open urls: [URL]) {
        #if PP_DIRECT
        guard session != nil else {
            pendingOpenURLs += urls
            return
        }
        openActivationLinks(urls)
        #endif
    }

    private func openActivationLinks(_ urls: [URL]) {
        #if PP_DIRECT
        var handled = false
        for url in urls where session.premium.activate(url) { handled = true }
        guard handled else { return }
        // On the next turn of the run loop, so a link that launched the app finds launch finished.
        DispatchQueue.main.async { [weak self] in self?.showPaywall() }
        #endif
    }

    static func paywallLevel(overApproval: Bool, editor: NSWindow?) -> NSWindow.Level {
        // Opening over an approval window puts Premium in front of that window.
        overApproval ? .modalPanel : (editor?.level ?? .normal)
    }

    /// `overApproval`: opened from an agent's approval window (a length longer than the agent session, chosen without
    /// Premium), so it shows above that window, which stays open. No-op in the App Store channel.
    func showPaywall(overApproval: Bool = false) {
        #if PP_DIRECT
        if paywallWindow == nil {
            let host = NSHostingController(rootView: PaywallView(store: session.premium))
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = "PasswordPie Premium"
            window.applyWarmTitlebar()
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            paywallWindow = window
        }
        panelController.hide(refocusPrevious: false)
        paywallWindow?.level = Self.paywallLevel(overApproval: overApproval, editor: editorWindow)
        NSApp.activate(ignoringOtherApps: true)
        paywallWindow?.makeKeyAndOrderFront(nil)
        #endif
    }

    // MARK: Two-step QR codes from the extension

    /// A scan arrived. Locked: the panel opens on the unlock screen and the window follows the unlock.
    private func presentScan() {
        autoLock.registerActivity()
        if session.locked {
            scanWindow?.close()
            if panelController.isVisible { panelController.bringForward() } else { panelController.show(.hotkey) }
        } else {
            showScanWindow()
        }
    }

    /// The Add Two-Step Code window. It floats, so the code stays in view while it is typed into the browser.
    func showScanWindow() {
        if scanWindow == nil {
            let host = NSHostingController(rootView: OTPScanConfirmView(model: otpScan, session: session, premium: session.premium) { [weak self] in
                self?.scanWindow?.close()
            })
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = "Add Two-Step Code"
            window.applyWarmTitlebar()
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.delegate = self
            window.center()
            scanWindow = window
        }
        panelController.hide(refocusPrevious: false)
        NSApp.activate(ignoringOtherApps: true)
        scanWindow?.makeKeyAndOrderFront(nil)
    }

    #if PP_DIRECT
    /// "Did example.com accept the new password?" It floats over the browser, where the website's own answer is.
    private func showPasswordChangeWindow() {
        autoLock.registerActivity()
        if passwordChangeWindow == nil {
            let host = NSHostingController(rootView: PasswordChangeConfirmView(model: passwordChange) { [weak self] in
                self?.passwordChangeWindow?.close()
            })
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.applyWarmTitlebar()
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.delegate = self
            window.center()
            passwordChangeWindow = window
        }
        let title = passwordChange.question?.title ?? ""
        passwordChangeWindow?.title = title.isEmpty ? "New Password" : title
        panelController.hide(refocusPrevious: false)
        NSApp.activate(ignoringOtherApps: true)
        passwordChangeWindow?.makeKeyAndOrderFront(nil)
    }
    #endif

    /// Locking hides other items' names. A scan still waiting comes back after the unlock; a finished one is done, and
    /// so is one whose save is still being written: that write finishes behind the lock screen.
    private func closeScanForLock() {
        switch otpScan?.phase {
        case .added, .saving: otpScan.cancel()
        default: break
        }
        guard let window = scanWindow else { return }
        closingScanForLock = true
        window.close()
        closingScanForLock = false
    }

    /// The accounts in a held batch, read-only, with one button that applies them.
    func showChromeBatchReview() {
        if chromeReviewWindow == nil {
            let host = NSHostingController(rootView: ChromeBatchReviewView(session: session) { [weak self] in
                self?.chromeReviewWindow?.close()
            })
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = "Passwords Changed in Chrome"
            window.applyWarmTitlebar()
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            chromeReviewWindow = window
        }
        panelController.hide(refocusPrevious: false)
        NSApp.activate(ignoringOtherApps: true)
        chromeReviewWindow?.makeKeyAndOrderFront(nil)
    }

    /// The items changed on both Macs, with their earlier versions (docs/UX.md, "The same database on two Macs").
    func showChangedOnBoth() {
        if changedOnBothWindow == nil {
            let host = NSHostingController(rootView: ChangedOnBothView(session: session) { [weak self] in
                self?.changedOnBothWindow?.close()
            })
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = ChangedOnBothView.windowTitle
            window.applyWarmTitlebar()
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            changedOnBothWindow = window
        }
        panelController.hide(refocusPrevious: false)
        NSApp.activate(ignoringOtherApps: true)
        changedOnBothWindow?.makeKeyAndOrderFront(nil)
        syncSwitcherPresence()
    }

    /// Move to Another Database… for one item (docs/UX.md, "Move an item to another database"). One at a time: asking
    /// for another item's replaces the window.
    func showMoveToDatabase(_ listID: UUID) {
        moveWindow?.close()
        let model = MoveSheetModel(session: session, listID: listID)
        let host = NSHostingController(rootView: MoveSheet(model: model) { [weak self] in
            self?.moveWindow?.close()
        })
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable]
        window.title = MoveWording.windowTitle
        window.applyWarmTitlebar()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        moveWindow = window
        panelController.hide(refocusPrevious: false)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        syncSwitcherPresence()
    }

    func showAbout() {
        if aboutWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = AboutCopy.menuTitle
            window.applyWarmTitlebar()
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AboutView())
            host.sizingOptions = [.intrinsicContentSize]
            window.contentView = host
            window.layoutIfNeeded()
            let fitted = host.fittingSize
            if fitted.height > 80 {
                window.setContentSize(NSSize(width: 440, height: fitted.height))
            }
            window.delegate = self
            window.center()
            aboutWindow = window
        }
        panelController.hide(refocusPrevious: false)
        NSApp.activate(ignoringOtherApps: true)
        aboutWindow?.makeKeyAndOrderFront(nil)
    }

    /// The editor and the scan window stay while their save is being written, so a save that fails still has somewhere
    /// to say so.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !((sender === editorWindow && session.editorSaving) || (sender === scanWindow && otpScan.phase == .saving))
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === editorWindow else { return }
        if let top = editorTop, window.frame.maxY != top {
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
        }
        editorTop = window.frame.maxY
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === editorWindow else { return }
        editorTop = window.frame.maxY
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === paywallWindow { paywallWindow = nil }
        if window === chromeReviewWindow { chromeReviewWindow = nil }
        if window === changedOnBothWindow { changedOnBothWindow = nil }
        if window === moveWindow { moveWindow = nil }
        #if PP_DIRECT
        if window === passwordChangeWindow {
            passwordChangeWindow = nil
            // The close button is Not Yet.
            passwordChange.cancel()
        }
        #endif
        if window === scanWindow {
            scanWindow = nil
            // The close button is Cancel. Locking only hides the window.
            if !closingScanForLock { otpScan.cancel() }
        }
        if window === editorWindow {
            editorWindow = nil
            if session.editing != nil { session.cancelEditing() }
        } else if window === preferencesWindow {
            preferencesWindow = nil
            // What a file held does not stay in memory behind a closed window.
            importFlow.preferencesClosed()
        } else if window === aboutWindow {
            aboutWindow = nil
        } else if let id = pinnedAccounts.first(where: { $0.value.panel === window })?.key {
            pinnedAccounts[id] = nil
            pinnedOrder.removeAll { $0 == id }
            syncPinnedHotKeys()
        }
        // After the window that is closing has been forgotten above.
        syncSwitcherPresence()
    }

    /// In the ⌘Tab switcher and the Dock while Preferences is open (`SwitcherPresence`).
    private func syncSwitcherPresence() {
        let others = [editorWindow, aboutWindow, chromeReviewWindow, changedOnBothWindow, moveWindow, paywallWindow]
        switcherPresence.sync(preferencesOpen: preferencesWindow != nil, otherWindowOpen: others.contains { $0 != nil })
    }

    // MARK: Menu bar

    #if PP_DIRECT
    private var silentUseDotEnds: Date?

    /// A request let through by a standing permission: the pie shows a small neutral dot for 5 seconds, so silent uses are
    /// not invisible (docs/UX.md, "Do not ask me every time").
    private func showSilentUseDot() {
        let ends = Date().addingTimeInterval(MenuBarIcon.silentUseSeconds)
        silentUseDotEnds = ends
        updateStatusDot()
        DispatchQueue.main.asyncAfter(deadline: .now() + MenuBarIcon.silentUseSeconds) { [weak self] in
            guard let self, self.silentUseDotEnds == ends else { return }
            self.silentUseDotEnds = nil
            self.updateStatusDot()
        }
    }

    /// Priority: live red numeric badge > async-only / silent-use monochrome dot > plain template pie.
    private func updateStatusDot() {
        guard let statusItem, let button = statusItem.button else { return }
        let liveCount = agentAccess?.inbox.liveCount ?? 0
        if liveCount > 0 {
            let active = agentRequestPanelController?.isVisible == true
            let mode: StatusItemMode = .liveCount(liveCount, active: active)
            currentStatusMode = mode
            let width = MenuBarIcon.statusItemWidth(for: mode)
            statusItem.length = width
            button.image = nil
            let badgeView: MenuBarStatusBadgeView
            if let existing = statusBadgeView {
                badgeView = existing
            } else {
                let created = MenuBarStatusBadgeView(frame: button.bounds)
                created.autoresizingMask = [.width, .height]
                button.addSubview(created)
                statusBadgeView = created
                badgeView = created
            }
            badgeView.frame = button.bounds
            badgeView.isHidden = false
            badgeView.update(count: liveCount, active: active)
            return
        }

        statusBadgeView?.isHidden = true
        let dot = silentUseDotEnds != nil || (agentAccess?.unannouncedRequests ?? 0) > 0 || (agentAccess?.waitingSaves.count ?? 0) > 0
        currentStatusMode = dot ? .dot : .idle
        statusItem.length = NSStatusItem.squareLength
        button.image = MenuBarIcon.image(dot: dot)
    }
    #endif

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = MenuBarIcon.image()
            // The released app has no tooltip; PasswordPie Dev says which of the two this pie is.
            if MenuBarIcon.marksDevelopmentBuild { button.toolTip = AppNamespace.appName }
            button.action = #selector(statusClicked)
            button.target = self
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
    }

    /// Left and right mouse-down toggle Quick Access (Pie zone) or Agent Requests (red badge zone); Option-click opens settings menu.
    @objc private func statusClicked() {
        reregisterHotkey()
        if NSEvent.modifierFlags.contains(.option) {
            statusItem.menu = makeMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        #if PP_DIRECT
        if let button = statusItem.button, let event = NSApp.currentEvent {
            let local = button.convert(event.locationInWindow, from: nil)
            if MenuBarIcon.hitZone(atX: local.x, mode: currentStatusMode) == .badge {
                panelController.hide()
                agentRequestPanelController?.toggleAnchored()
                updateStatusDot()
                return
            }
        }
        agentRequestPanelController?.collapse()
        #endif
        showUnderStatusItem()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Show \(AppNamespace.appName)", action: #selector(showCenteredAction), keyEquivalent: "")
        menu.addItem(withTitle: "Preferences…", action: #selector(showPreferencesAction), keyEquivalent: ",")
        menu.addItem(withTitle: browserExtensionsMenuTitle, action: #selector(showBrowserExtensionsAction), keyEquivalent: "")
        menu.addItem(withTitle: session.locked ? "Locked" : "Lock Now", action: #selector(lockNow), keyEquivalent: "")
        let hotkey = NSMenuItem(
            title: hotKey == nil ? "\(session.hotKey.display) is not registered" : "Shortcut \(session.hotKey.display)",
            action: nil,
            keyEquivalent: ""
        )
        hotkey.isEnabled = false
        menu.addItem(hotkey)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        return menu
    }

    @objc private func showCenteredAction() { panelController.show(.hotkey) }
    @objc private func lockNow() { session.lock() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func showPreferencesAction() { showPreferences() }
    @objc private func showBrowserExtensionsAction() { showPreferences(at: .browserExtensions) }
    @objc private func showAboutAction() { showAbout() }

    /// Without a main menu a menu-bar-only app has no Edit commands, so ⌘V and friends do nothing in text fields.
    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: AboutCopy.menuTitle, action: #selector(showAboutAction), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Preferences…", action: #selector(showPreferencesAction), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(AppNamespace.appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    // MARK: Global shortcut

    func unregisterHotkey() {
        if let hotKey {
            UnregisterEventHotKey(hotKey)
        }
        hotKey = nil
        syncPinnedHotKeys()
    }

    /// Registers the configured shortcut again, replacing any earlier registration.
    func reregisterHotkey() {
        unregisterHotkey()
        registerHotkey()
    }

    #if DEBUG
    static func suppressesPreviewHotkey(_ environment: [String: String]) -> Bool {
        environment["PASSWORDPIE_PREFERENCES"] != nil
            || environment["PASSWORDPIE_ABOUT"] != nil
            || environment["PASSWORDPIE_PAYWALL"] != nil
            || environment["PASSWORDPIE_DISABLE_HOTKEY"] != nil
    }
    #endif

    private func registerHotkey() {
        #if DEBUG
        // Preview bundles have separate defaults, but Carbon shortcuts are system-wide.
        // Apply this at the shared registration boundary, including recorder completion.
        if Self.suppressesPreviewHotkey(ProcessInfo.processInfo.environment) {
            hotKeyStatus = "disabled in preview"
            return
        }
        #endif
        if hotKey != nil || session.recordingHotKey { return }
        installHotKeyHandlerIfNeeded()
        let config = session.hotKey
        let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: menuHotKeyID)
        let status = RegisterEventHotKey(config.keyCode, config.modifiers, hotKeyID, GetEventDispatcherTarget(), 0, &hotKey)
        if status != noErr {
            hotKey = nil
        }
        session.hotKeyActive = status == noErr
        #if DEBUG
        hotKeyStatus = "\(config.display) status \(status)"
        #endif
        syncPinnedHotKeys()
    }

    private func installHotKeyHandlerIfNeeded() {
        guard !hotKeyHandlerInstalled else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            if hotKeyID.signature == 0x50506965 {
                let id = hotKeyID.id
                DispatchQueue.main.async { AppDelegate.shared?.hotKeyPressed(id: id) }
            }
            return noErr
        }, 1, &eventType, nil, nil)
        hotKeyHandlerInstalled = installed == noErr
    }

    private func hotKeyPressed(id: UInt32) {
        if id == menuHotKeyID {
            toggleFromHotkey()
        } else if let shortcut = pinnedItemShortcut(id: id) {
            runPinnedHotKey(shortcut)
        }
    }

    /// The copy and Large Type shortcuts belong to the system only while an account is pinned. Recording a new menu
    /// shortcut releases them so the recorder can see those keys.
    private func syncPinnedHotKeys() {
        pinnedHotKeys.forEach { UnregisterEventHotKey($0) }
        pinnedHotKeys = []
        #if DEBUG
        guard !Self.suppressesPreviewHotkey(ProcessInfo.processInfo.environment) else { return }
        #endif
        guard !pinnedAccounts.isEmpty, !session.recordingHotKey else { return }
        installHotKeyHandlerIfNeeded()
        for hotKey in pinnedItemHotKeys(excluding: session.hotKey) {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: hotKey.id)
            let status = RegisterEventHotKey(hotKey.config.keyCode, hotKey.config.modifiers, hotKeyID, GetEventDispatcherTarget(), 0, &ref)
            if status == noErr, let ref { pinnedHotKeys.append(ref) }
        }
    }

    /// While the menu is open it owns these keys, as it does when no account is pinned.
    private func runPinnedHotKey(_ shortcut: QuickAccessShortcut) {
        if panelController.isVisible {
            _ = panelController.headerShortcut(shortcut)
            return
        }
        guard let id = pinnedOrder.last else { return }
        if shortcut == .largeTypePassword {
            session.runLargeTypeShortcut(of: id)
        } else {
            session.runCopyShortcut(shortcut, of: id)
        }
    }

    // MARK: Debug hooks

    /// Screenshot and test hooks, compiled out of release builds.
    private func applyDebugHooks() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        reporter = StatusReporter { [weak self] in self?.statusSnapshot() ?? [:] }
        reporter?.start()
        if env["PASSWORDPIE_APPEARANCE"] == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if env["PASSWORDPIE_APPEARANCE"] == "light" { NSApp.appearance = NSAppearance(named: .aqua) }
        if env["PASSWORDPIE_ABOUT"] != nil {
            showAbout()
            return
        }
        runPremiumScript(env["PASSWORDPIE_PREMIUM_SCRIPT"])
        if env["PASSWORDPIE_PAYWALL"] != nil {
            showPaywall()
            return
        }
        // `PASSWORDPIE_PREFERENCES=<pane>` opens that pane (`1`: General); `PASSWORDPIE_IMPORT=<source id>` its page in
        // Import, with no database unlocked.
        if let pane = env["PASSWORDPIE_PREFERENCES"] {
            showPreferences()
            if let pane = PreferencesPane(rawValue: pane) { preferencesNavigator.pane = pane }
            if let tile = env["PASSWORDPIE_IMPORT"].flatMap(ImportTile.tile) {
                preferencesNavigator.pane = .importPasswords
                importFlow.choose(tile)
            }
            // `PASSWORDPIE_PREFERENCES_HEIGHT` and `_WIDTH`: a smaller window, not below the smallest it allows.
            func side(_ name: String, _ full: CGFloat, _ least: CGFloat) -> CGFloat {
                guard let raw = env[name], let value = Double(raw), value.isFinite else { return full }
                return max(least, min(full, value))
            }
            preferencesWindow?.setContentSize(NSSize(
                width: side("PASSWORDPIE_PREFERENCES_WIDTH", Self.preferencesSize.width, Self.preferencesMinSize.width),
                height: side("PASSWORDPIE_PREFERENCES_HEIGHT", Self.preferencesSize.height, Self.preferencesMinSize.height)
            ))
            return
        }
        guard env["PASSWORDPIE_SHOW"] != nil else { return }
        if env["PASSWORDPIE_ANCHOR"] == "status" { showUnderStatusItem() } else { panelController.show(.hotkey) }
        applyUnlockedDebugHooks(env)
        #endif
    }

    #if DEBUG
    /// Screenshot hook: steps such as `buy-lifetime,restore,refresh` (App Store), 2.5 s apart, so the Premium flows can be
    /// recorded without synthetic clicks.
    private func runPremiumScript(_ script: String?) {
        guard let script else { return }
        let premium = session.premium
        Task { @MainActor in
            for step in script.split(separator: ",").map(String.init) {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                switch step {
                #if !PP_DIRECT
                case "buy-lifetime": await premium.purchase(.lifetime)
                case "buy-yearly": await premium.purchase(.yearly)
                case "restore": await premium.restore()
                #endif
                case "refresh": await premium.refresh(force: true)
                default: break
                }
            }
        }
    }

    /// Unlocking with `PASSWORDPIE_PASSWORD` finishes on a background task, so these wait for it instead of finding the panel still locked.
    private func applyUnlockedDebugHooks(_ env: [String: String]) {
        if session.locked {
            guard env["PASSWORDPIE_PASSWORD"] != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.applyUnlockedDebugHooks(env) }
            return
        }
        session.noteChromePanelShown()
        if let text = env["PASSWORDPIE_QUERY"] {
            panelController.header.searchField.stringValue = text
            panelController.headerSearchChanged(text)
        }
        if let hover = env["PASSWORDPIE_HOVER"] {
            // Each path component is hovered 1.2 s after the previous one, long enough for any hover delay.
            for (step, title) in hover.split(separator: "/").map(String.init).enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 + 1.2 * Double(step)) { [weak self] in
                    self?.panelController.menu.debugHover(title)
                }
            }
        }
        // Preferences > Import on a source's page, with the database unlocked. `PASSWORDPIE_IMPORT_FILE` is handed over
        // as if dropped; `PASSWORDPIE_IMPORT_COMMIT` presses Import a second later (`delete`: then Delete File).
        if let tile = env["PASSWORDPIE_IMPORT"].flatMap(ImportTile.tile), tile.kind == .envFolder {
            // A Folder of .env Files: `PASSWORDPIE_IMPORT_FILE` is the folder, `PASSWORDPIE_IMPORT_INSIDE` the folder
            // to put the items inside, `PASSWORDPIE_IMPORT_COMMIT` presses Import a second later.
            showPreferences(at: .importPasswords)
            importFlow.choose(tile)
            if let inside = env["PASSWORDPIE_IMPORT_INSIDE"] { importFlow.folder.parentDraft = inside }
            if let path = env["PASSWORDPIE_IMPORT_FILE"] {
                importFlow.folder.take(URL(fileURLWithPath: path))
                Task { @MainActor [importFlow] in
                    await importFlow.folder.settled()
                    guard env["PASSWORDPIE_IMPORT_COMMIT"] != nil else { return }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    importFlow.folder.commit()
                }
            }
        } else if let tile = env["PASSWORDPIE_IMPORT"].flatMap(ImportTile.tile) {
            showPreferences(at: .importPasswords)
            importFlow.choose(tile)
            if let path = env["PASSWORDPIE_IMPORT_FILE"] {
                importFlow.take(URL(fileURLWithPath: path))
                Task { @MainActor [importFlow] in
                    await importFlow.settled()
                    if let password = env["PASSWORDPIE_IMPORT_PASSWORD"] {
                        importFlow.passwordDraft = password
                        importFlow.unlockFile()
                        await importFlow.settled()
                    }
                    guard let action = env["PASSWORDPIE_IMPORT_COMMIT"] else { return }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    importFlow.commit()
                    if action == "delete" { importFlow.deleteFile() }
                }
            }
        }
        if let title = env["PASSWORDPIE_PIN"], let id = session.allEntries.first(where: { $0.title == title })?.id {
            session.pinEntry(id)
        }
        // `new` opens a new item's editor; anything else, the editor of the item with that title.
        // `new:creditCard` (or identity, secureNote, password) opens a new item's editor on that kind.
        if let title = env["PASSWORDPIE_EDIT"] {
            if title == "new" || title.hasPrefix("new:") {
                session.newEntry(ItemCategory.named(String(title.dropFirst(4))) ?? .login)
            } else if let id = session.allEntries.first(where: { $0.title == title })?.id {
                session.edit(id)
            }
            // With `PASSWORDPIE_EDIT_SAVE`, Save is pressed 1.5 s later (`trash`: Move to Trash), so Saving… can be captured.
            if let action = env["PASSWORDPIE_EDIT_SAVE"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, let entry = self.session.editing else { return }
                    if action == "trash" { self.session.deleteEditing() } else { self.session.saveEditing(entry) }
                }
            }
        }
        if env["PASSWORDPIE_REVIEW"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.showChromeBatchReview() }
        }
        if let state = env["PASSWORDPIE_DETAILS"] {
            // After the hover above has opened the details.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                self?.panelController.menu.debugDetails { model in
                    guard state.contains("previous") else { return }
                    model.previousOpen = true
                    if state.contains("focus"), let first = model.previous.first { model.focusedRow = .previous(first.id) }
                }
            }
        }
        if let path = env["PASSWORDPIE_OPEN"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.panelController.menu.debugOpen(path: path.split(separator: "/").map(String.init))
            }
        }
        // An `otpauth://` link arrives as if the browser extension scanned it on `PASSWORDPIE_SCAN_ORIGIN`; with
        // `PASSWORDPIE_SCAN_ADD`, Add is pressed a second later, so the Added state can be captured.
        if let link = env["PASSWORDPIE_SCAN"], case .scanned(let scanned) = OTPInputScanner.scan(text: link) {
            otpScan.receive(scanned, origin: env["PASSWORDPIE_SCAN_ORIGIN"], browser: nil)
            if env["PASSWORDPIE_SCAN_ADD"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.otpScan.add() }
            }
        }
    }

    private func statusSnapshot() -> [String: Any] {
        guard let panelController else { return [:] }
        let panel = panelController.panel
        let menu = panelController.menu
        let key = NSApp.keyWindow
        var keyKind = "none"
        if panel.isKeyWindow { keyKind = "panel" } else if let key {
            keyKind = menu.auxiliaryWindows.contains { $0 === key } ? "menu-child" : String(describing: type(of: key))
        }
        let responder = panel.firstResponder
        var responderName = responder.map { String(describing: type(of: $0)) } ?? "nil"
        var searchText = panelController.header.searchField.stringValue
        var passwordLength = -1
        if let editor = responder as? NSTextView, let field = editor.delegate as? NSTextField {
            responderName = String(describing: type(of: field)) + "(field editor)"
            if field is NSSecureTextField { passwordLength = field.stringValue.count } else { searchText = field.stringValue }
        }
        var state: [String: Any] = [
            "visible": panel.isVisible,
            "locked": session.locked,
            "keyWindow": keyKind,
            "panelIsKey": panel.isKeyWindow,
            "firstResponder": responderName,
            "searchText": searchText,
            "passwordLength": passwordLength,
            "menuDepth": menu.levels.count,
            "selectedRow": menu.selectedTitle ?? NSNull(),
            "selectedEntry": menu.currentEntryID?.uuidString ?? NSNull(),
            "popoverOpen": menu.popoverIsOpen,
            "detailsFocus": menu.focusedFieldLabel ?? NSNull(),
            "panelWindow": panel.isVisible ? panel.windowNumber : NSNull(),
            "popoverWindow": menu.popoverWindowNumber ?? NSNull(),
            "reviewWindow": chromeReviewWindow?.windowNumber ?? NSNull(),
            "preferencesWindow": preferencesWindow?.isVisible == true ? preferencesWindow?.windowNumber ?? NSNull() : NSNull(),
            "preferencesPane": preferencesNavigator.pane.rawValue,
            "importSource": importFlow.tile?.id ?? NSNull(),
            "importStage": String(describing: importFlow.stage).split(separator: "(").first.map(String.init) ?? "",
            "importError": importFlow.error,
            "importFolder": importFlow.folder.debugSummary,
            "editorWindow": editorWindow?.isVisible == true ? editorWindow?.windowNumber ?? NSNull() : NSNull(),
            "editorSaving": session.editorSaving,
            "editorError": session.editorError,
            "scanWindow": scanWindow?.isVisible == true ? scanWindow?.windowNumber ?? NSNull() : NSNull(),
            "largeTypeWindow": largeTypeWindow?.isVisible == true ? largeTypeWindow?.windowNumber ?? NSNull() : NSNull(),
            "pinnedWindows": pinnedAccounts.count,
            "pinnedHotKeys": pinnedHotKeys.count,
            "scanPhase": otpScan.map { String(describing: $0.phase) } ?? NSNull(),
            "chromeSync": session.chromeSyncEnabled,
            "chromeStatus": session.chromeStatus,
            "chromeBadges": session.chromeBadgeIDs.count,
            "chromeBatch": session.chromeBatch?.summary ?? NSNull(),
            "mergeNotice": session.mergeNotice?.summary ?? NSNull(),
            "mergeNoticeAction": session.mergeNotice?.actionTitle ?? NSNull(),
            "changedOnBoth": session.itemsChangedOnBoth().map(\.title),
            "changedOnBothWindow": changedOnBothWindow?.isVisible == true ? changedOnBothWindow?.windowNumber ?? NSNull() : NSNull(),
            "chromeFailures": session.chromeUpdateFailures.count,
            "rootRows": menu.root.rows.map(\.title),
            "appActive": NSApp.isActive,
            "inSwitcher": NSApp.activationPolicy() == .regular,
            "pinnedWindowsVisible": pinnedAccounts.values.filter { $0.panel.isVisible }.count,
            "frontmostApp": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? NSNull(),
            "panelFrame": NSStringFromRect(panel.frame),
            "systemIdleSeconds": SystemIdle.seconds(),
            "hotkey": hotKeyStatus,
            "chromeConnected": bridge?.chromeConnected ?? false,
            "chromeProfiles": bridge?.chromeProfiles ?? 0,
            "chromiumProfiles": bridge?.chromiumProfiles ?? [:],
            "chromeInFront": bridge?.chromeInFront ?? false,
            "pageURL": BrowserBridge.browser(forBundleID: panelController.targetApp?.bundleIdentifier).flatMap { bridge?.pageURL(for: $0, app: panelController.targetApp?.bundleIdentifier, inFront: panelController.targetInFront) } ?? NSNull(),
            "safariEnabled": bridge?.safariEnabled ?? false,
            "canFill": BridgeBrowser.allCases.filter { bridge?.canFill(in: $0) == true }.map(\.rawValue),
            "extensionBanner": panelController.shownBanner?.title ?? NSNull(),
            "hasPremium": session.premium.hasPremium,
            "premiumMessage": session.premium.activity.message ?? NSNull(),
            "paywallWindow": paywallWindow?.isVisible == true ? paywallWindow?.windowNumber ?? NSNull() : NSNull()
        ]
        // The question about a browser built on Chromium (docs/UX.md, "Other browsers built on Chrome"): its words, and
        // its window for `screencapture -l`.
        state["browserApproval"] = BrowserApprovalPrompt.open.first.map { $0.debugSummary } ?? NSNull()
        state["browserApprovalWindow"] = NSApp.windows.first { $0.isVisible && $0.contentView is NSHostingView<BrowserApprovalView> }?.windowNumber ?? NSNull()
        #if PP_DIRECT
        // Agent access (docs/AGENTS.md, "Trying it"): the switch, an open approval window, and what a silent use leaves
        // behind. With several windows open, the summary and the window number are each of one of them.
        state["agentAccess"] = agentAccess.enabled
        state["agentApproval"] = agentAccess.approver.open.values.first.map { $0.model.debugSummary } ?? NSNull()
        state["agentApprovalWindow"] = NSApp.windows.first {
            $0.isVisible && (
                $0.contentViewController is NSHostingController<AgentApprovalView> ||
                $0.contentViewController is NSHostingController<AgentRequestPanelRootView>
            )
        }?.windowNumber ?? NSNull()
        state["agentStanding"] = agentAccess.standing.map { "\($0.agentName): \($0.description)" }
        state["agentActivity"] = agentAccess.activity.count
        state["agentSilentUseDot"] = silentUseDotEnds != nil
        state["agentWaiting"] = session.agentWaitingLine ?? NSNull()
        #endif
        return state
    }
    #endif
}
