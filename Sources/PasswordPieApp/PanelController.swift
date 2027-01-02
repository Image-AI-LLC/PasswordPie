import AppKit
import Combine
import PasswordPieCore
import SwiftUI

/// Borderless panels refuse key status by default, which would leave the fields unusable.
final class KeyPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    var onDragEnded: (() -> Void)?
    private var originAtMouseDown: NSPoint?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    /// The search and master-password fields share this editor, and both keep the brand caret and selection.
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: object)
        if let text = editor as? NSTextView {
            text.insertionPointColor = MenuPalette.caret
            text.selectedTextAttributes = [.backgroundColor: MenuPalette.textSelection]
        }
        return editor
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { originAtMouseDown = frame.origin }
        super.sendEvent(event)
        if event.type == .leftMouseUp, let start = originAtMouseDown {
            originAtMouseDown = nil
            if start != frame.origin { onDragEnded?() }
        }
    }
}

/// The blurred background. It lays out the header (top) and the menu list (below it) itself, so the
/// window's animated resize never leaves them stale.
final class PanelContentView: NSVisualEffectView {
    weak var header: NSView?
    weak var list: NSView?
    /// "Add Chrome Extension…", above the header. Zero height when hidden.
    weak var banner: NSView?
    var bannerHeight: CGFloat = 0 {
        didSet { if oldValue != bannerHeight { needsLayout = true } }
    }
    /// "12 passwords changed in Chrome", under the search field. Zero height when hidden.
    weak var batchRow: NSView?
    var batchRowHeight: CGFloat = 0 {
        didSet { if oldValue != batchRowHeight { needsLayout = true } }
    }

    override func layout() {
        super.layout()
        banner?.frame = NSRect(x: 0, y: bounds.height - bannerHeight, width: bounds.width, height: bannerHeight)
        banner?.isHidden = bannerHeight == 0
        let top = bounds.height - bannerHeight
        header?.frame = NSRect(x: 0, y: top - HeaderView.height, width: bounds.width, height: HeaderView.height)
        let belowHeader = top - HeaderView.height
        batchRow?.frame = NSRect(x: 0, y: belowHeader - batchRowHeight, width: bounds.width, height: batchRowHeight)
        batchRow?.isHidden = batchRowHeight == 0
        list?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(belowHeader - batchRowHeight, 0))
    }
}

/// When each step of the lock scene starts, in seconds after the vault locks. See `docs/UX.md`, "Lock".
struct LockScene: Equatable {
    /// The menu folds into the locked card.
    var fold: TimeInterval = 0.2
    /// The card is up; the logo settles and the padlock clicks.
    var settle: TimeInterval = 0.22
    /// The card starts to lift and fade out.
    var fadeStart: TimeInterval = 0.9
    var fadeDuration: TimeInterval = 0.3
    /// How far the card rises as it fades.
    static let lift: CGFloat = 6
}

/// Where the panel opens from.
enum PanelAnchor {
    /// Hangs from the left edge of the status item, flush under the menu bar.
    case statusItem(NSRect)
    case hotkey
}

/// Owns the panel: placement, the header, the swap between lock screen and menu, hide rules, and the unlock animation.
@MainActor
final class PanelController: NSObject, MenuHost, HeaderDelegate {
    let session: VaultSession
    let panel: KeyPanel
    let menu: MenuController
    let header = HeaderView(frame: NSRect(x: 0, y: 0, width: 300, height: HeaderView.height))
    let lockModel = LockModel()
    let banner = ExtensionBannerView(frame: NSRect(x: 0, y: 0, width: 300, height: ExtensionBannerView.height))
    let batchRow = ChromeBatchRowView(frame: NSRect(x: 0, y: 0, width: 300, height: ChromeBatchRowView.height))
    /// What the panel shows in the banner: an extension the front browser is missing. Nil hides it.
    private(set) var shownBanner: ExtensionBanner?
    /// The browser extensions. Set once by the app delegate.
    var bridge: BrowserBridge? {
        didSet { bindBridge() }
    }
    private let container = NSView()
    private let effect: PanelContentView = {
        let view = PanelContentView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.applyMenuBackdrop()
        return view
    }()
    let lockHost: NSHostingView<DoorsView>
    private var cancellables = Set<AnyCancellable>()
    private var attached = false
    private var keepOpenDepth = 0
    /// How many of PasswordPie's own dialogs are open over the panel. See `PanelLevel`.
    private var ownDialogDepth = 0 {
        didSet { applyLevel() }
    }
    /// True after the first file panel has been scheduled. The first one has to wait a turn.
    private var hasPresentedFilePanel = false
    /// A second click before the deferred panel appears must not open another one.
    private var filePanelQueued = false
    private var animatingLock = false
    /// The menu's width when ⌘L locked it: the locked card keeps it.
    private var lockCardWidth = Metrics.width
    /// True while the lock scene plays, from the lock until the panel has faded out.
    private(set) var lockingOut = false
    /// Bumped when a lock scene ends early, so its remaining steps do nothing.
    private var sceneGeneration = 0
    /// Replaced by tests, so the scene takes milliseconds and plays no sound.
    var lockScene = LockScene()
    var playSound: (LockSound) -> Void = { LockSoundPlayer.shared.play($0) }
    private var previousApp: NSRunningApplication?
    /// Whether the app the panel opened over had its caret in a password box, read as it opens.
    let passwordField = PasswordFieldSnapshot()
    private var topLeft = NSPoint.zero
    private var contentWidth = MenuGeometry.rootWidth
    private var contentHeight: CGFloat = 0
    private var touchIDOffered = false
    /// True while the system Touch ID sheet is up. That sheet is another process and must not close this panel.
    private var touchIDPromptOpen = false
    private let positionKey = "panelTopLeft"
    private var recall = QuickAccessRecall()
    /// Replaced by tests, so the 10 seconds of `recall` need no real wait.
    var now: () -> Date = Date.init
    /// Debug builds can keep the panel open when focus moves elsewhere, so screenshots are stable.
    private var autoHideEnabled: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PASSWORDPIE_STICKY"] == nil
        #else
        return true
        #endif
    }

    var rootWindow: NSWindow { panel }
    /// The app that was in front when the panel opened: where Fill goes.
    var targetApp: NSRunningApplication? { previousApp }
    /// Whether `previousApp` really was the app in front when the panel opened. False when PasswordPie's own window was
    /// (Preferences): `previousApp` is then only where the panel goes back to. False once it closed.
    private(set) var targetInFront = false
    /// Set while what Return did before runs after the panel closed (`menuKeepingTarget`).
    private var heldTarget: (app: NSRunningApplication?, inFront: Bool)?
    /// The app in front, for `fillTarget` with the panel closed. Replaced in tests.
    var frontmostApp: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    /// The app a fill is for, and whether it is in front. While the panel is open: the app it opened over. With the
    /// panel closed (a pinned account's Open and Fill; that window never takes the focus): the app in front now. When
    /// that is PasswordPie itself, the app the panel last went back to, which is then not in front.
    var fillTarget: (app: NSRunningApplication?, inFront: Bool) {
        if let heldTarget { return heldTarget }
        if panel.isVisible { return (previousApp, targetInFront) }
        if let front = frontmostApp(), front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            return (front, true)
        }
        return (previousApp, false)
    }
    var isVisible: Bool { panel.isVisible }

    var onPanelHidden: (() -> Void)?

    init(session: VaultSession) {
        self.session = session
        menu = MenuController(session: session)
        panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.lockCardHeight),
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        lockHost = NSHostingView(rootView: DoorsView(session: session, lock: lockModel))
        super.init()
        buildPanel()
        menu.host = self
        header.delegate = self
        bind()
    }

    // MARK: Construction

    private func buildPanel() {
        panel.isFloatingPanel = true
        // isFloatingPanel puts the panel at the floating level and turns hidesOnDeactivate back on. Set both after,
        // or the panel opens under another app's modal dialog (the Microsoft Teams sign-in window) with the keyboard.
        panel.level = PanelLevel.level(ownDialogOpen: false)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.onEscape = { [weak self] in self?.closeAsDone() }
        panel.onKeyEquivalent = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
        panel.onDragEnded = { [weak self] in self?.dragEnded() }
        NotificationCenter.default.addObserver(self, selector: #selector(panelResignedKey), name: NSWindow.didResignKeyNotification, object: panel)
        NotificationCenter.default.addObserver(self, selector: #selector(panelBecameKey), name: NSWindow.didBecomeKeyNotification, object: panel)

        container.frame = NSRect(x: 0, y: 0, width: Metrics.width, height: Metrics.lockCardHeight)
        container.autoresizingMask = [.width, .height]
        panel.contentView = container

        effect.frame = container.bounds
        effect.autoresizingMask = [.width, .height]
        effect.layer?.cornerRadius = Self.menuRadius
        container.addSubview(effect)

        let scroll = menu.root.scroll
        scroll.autoresizingMask = []
        header.autoresizingMask = []
        effect.addSubview(scroll)
        effect.addSubview(header)
        effect.addSubview(banner)
        effect.addSubview(batchRow)
        effect.batchRow = batchRow
        effect.header = header
        effect.list = scroll
        effect.banner = banner
        banner.onClick = { [weak self] in self?.installBannerExtension() }
        batchRow.onReview = { [weak self] in
            guard let self else { return }
            self.hide(refocusPrevious: false)
            switch self.shownNotice {
            case .liveAgentRequests?: self.reviewLiveAgentRequests()
            case .chrome?: AppDelegate.shared?.showChromeBatchReview()
            case .requests?: self.reviewRequests()
            case .merge?, nil: self.session.performMergeNotice()
            }
        }
        batchRow.onDismiss = { [weak self] in
            guard let self else { return }
            switch self.shownNotice {
            case .liveAgentRequests?: self.dismissLiveAgentRequestsNotice()
            case .chrome?: self.session.dismissChromeBatch()
            case .requests?: self.announceRequests()
            case .merge?, nil: self.session.dismissMergeNotice()
            }
        }
        session.$chromeBatch
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.noticeRowChanged() }
            .store(in: &cancellables)
        session.$mergeNotice
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.noticeRowChanged() }
            .store(in: &cancellables)
        menu.siteSection = { [weak self] in self?.siteSectionRows() ?? [] }

        lockHost.frame = container.bounds
        lockHost.autoresizingMask = [.width, .height]
        lockHost.wantsLayer = true
        lockHost.layer?.cornerRadius = Self.lockRadius
        lockHost.layer?.masksToBounds = true
        container.addSubview(lockHost)
        lockHost.layoutSubtreeIfNeeded()
        applyLayout(locked: session.locked)
    }

    private func bind() {
        session.$locked
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] locked in self?.lockedChanged(to: locked) }
            .store(in: &cancellables)
        session.$searchAll
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.menu.refresh() } }
            .store(in: &cancellables)
        // The session builds the menu and the search index in the background; each finished piece refreshes the list it feeds.
        session.$topLevelRows
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.menu.catalogUpdated(topLevel: true) } }
            .store(in: &cancellables)
        session.$searchIndex
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.menu.catalogUpdated(topLevel: false) } }
            .store(in: &cancellables)
        session.$indexing
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.menu.catalogUpdated(topLevel: false) } }
            .store(in: &cancellables)
        session.$creating
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.applyLayout(locked: self?.session.locked ?? true) } }
            .store(in: &cancellables)
        // The lock form is as tall as what it holds: a long error, the Touch ID row or the key-file row resize it.
        // Each stream skips its own current value, so adding one cannot shift what is skipped.
        Publishers.Merge4(session.$message.dropFirst().map { _ in () }, session.$touchIDAvailable.dropFirst().map { _ in () },
                          session.$keyFileName.dropFirst().map { _ in () }, session.$databaseURL.dropFirst().map { _ in () })
            .sink { [weak self] in DispatchQueue.main.async { self?.lockFormChanged() } }
            .store(in: &cancellables)
        // An agent's request starts or stops waiting for the unlock: its line comes and goes under the database name.
        session.$agentWaitingLine
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.lockFormChanged() } }
            .store(in: &cancellables)
        session.$touchIDBusy
            .removeDuplicates()
            .sink { [weak self] busy in
                guard let self else { return }
                if busy {
                    self.touchIDPromptOpen = true
                    return
                }
                guard self.touchIDPromptOpen else { return }
                self.restoreLockPanelAfterTouchID()
            }
            .store(in: &cancellables)
        session.$unlocking
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] busy in
                guard let self, self.panel.isVisible else { return }
                // The form is dimmed and disabled while the database decrypts; no keystroke should land in it.
                if busy {
                    self.panel.makeFirstResponder(nil)
                } else {
                    // A failed unlock brings the form back. The success path is handled by the lock animation.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.session.locked, !self.touchIDPromptOpen else { return }
                        self.focusInitialField()
                    }
                }
            }
            .store(in: &cancellables)
        session.onWrongPassword = { [weak self] in self?.wrongPassword() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
    }

    // MARK: Showing and hiding

    /// The shortcut during the lock scene keeps the lock screen up, ready for the password.
    func toggle(_ anchor: PanelAnchor) {
        if panel.isVisible, !lockingOut { hide() } else { show(anchor) }
    }

    /// The panel is open: make it key again, as the click that asked for it went to another app.
    func bringForward() {
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func show(_ anchor: PanelAnchor) {
        #if PP_DIRECT
        // Opening the menu is the next chance to check whether an activation ran out while the Mac slept.
        Task { [session] in await session.premium.refresh() }
        #endif
        let front = NSWorkspace.shared.frontmostApplication
        let another = front.map { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier } ?? false
        if another, let front { previousApp = front }
        // An open panel makes PasswordPie the app in front; showing it again says nothing new about what it is over.
        if !panel.isVisible { targetInFront = another }
        // Before the menu is built: the site group at its top comes from what the bridge knows about the front tab.
        bridge?.panelWillShow(over: FrontApp(previousApp, inFront: targetInFront), pid: previousApp?.processIdentifier)
        // Before the panel takes the keyboard, off the main thread; Return goes by it ("Return types into an app's
        // password box", docs/UX.md). Over a browser there is no linkable app, and nothing is read. Showing an open
        // panel again keeps what was read as it opened: the app no longer has the keyboard to say.
        if !panel.isVisible { passwordField.panelOpening(over: menuLinkableApp, pid: previousApp?.processIdentifier) }
        updateBanner()
        // Within 10 seconds of closing, the search and the selected account come back. Otherwise: empty search,
        // initial menu, first row selected. Locking forgets it, so a locked panel never has one.
        let recalled = session.locked ? nil : recall.take(at: now())
        header.searchField.stringValue = recalled?.searchText ?? ""
        header.showsSeparator = true
        touchIDOffered = false
        // The shortcut during the lock scene grows the card into the lock form instead of jumping.
        let growing = lockingOut && panel.isVisible
        endLockScene()
        animatingLock = false
        lockModel.turned = false
        lockModel.open = false
        if !session.locked {
            session.refreshDueReminders()
            if let recalled { menu.restore(recalled.place) } else { menu.reset() }
        }
        applyLayout(locked: session.locked, animated: growing)

        // A test process can have no screens. Still compare Chrome; there is nowhere to place the panel.
        guard let screen = screen(for: anchor) else {
            session.noteChromePanelShown()
            // No panel came up, so none will close: give back what `panelWillShow` holds.
            bridge?.panelDidHide()
            passwordField.panelClosed()
            targetInFront = false
            return
        }
        var origin: NSPoint
        switch anchor {
        case .statusItem(let rect):
            attached = true
            origin = NSPoint(x: rect.minX, y: screen.visibleFrame.maxY)
        case .hotkey:
            attached = false
            origin = savedTopLeft() ?? MenuGeometry.centeredTopLeft(screenFrame: screen.frame)
        }
        topLeft = origin
        effect.layer?.maskedCorners = menuMaskedCorners
        panel.isMovableByWindowBackground = !attached
        setFrame(animated: growing, screen: screen)

        // Activation is a request that macOS may decline while another app is frontmost; the panel is
        // non-activating, so it still becomes key and the first responder below receives the keys.
        NSApp.activate()
        // The other app is then still active and its modal dialog still above ordinary panels: see `PanelLevel`.
        applyLevel()
        panel.makeKeyAndOrderFront(nil)
        focusInitialField()
        if recalled != nil {
            menu.reopenSubmenus()
            // Selected, so the first typed letter starts a new search.
            header.searchField.currentEditor()?.selectAll(nil)
        }
        panel.invalidateShadow()
        // Compare Chrome after the menu is up. A locked panel returns immediately, so the keychain prompt waits for unlock.
        session.noteChromePanelShown()
        if session.locked, session.touchIDAvailable, !session.creating, !touchIDOffered {
            touchIDOffered = true
            session.unlockWithTouchID()
        }
    }

    /// The search field when unlocked, the master-password field when locked.
    func focusInitialField() {
        // The lock scene shows the locked card, not the form; nothing may take the keys until it ends.
        guard !lockingOut else { return }
        if session.locked {
            // While the database decrypts the form is dimmed and disabled; the end of unlocking focuses it again on failure.
            guard !session.unlocking else {
                panel.makeFirstResponder(nil)
                return
            }
            lockHost.layoutSubtreeIfNeeded()
            if let field = lockModel.fields.primary {
                panel.makeFirstResponder(field)
            } else {
                // The hosting view creates its field lazily; try again on the next pass.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.panel.isVisible, let field = self.lockModel.fields.primary else { return }
                    self.panel.makeFirstResponder(field)
                }
            }
        } else {
            panel.makeFirstResponder(header.searchField)
        }
    }

    func hide(refocusPrevious: Bool = true) {
        guard panel.isVisible else { return }
        // Before anything closes: the open levels and the field editor are what gets remembered.
        if !session.locked, !animatingLock {
            recall.remember(QuickAccessSnapshot(searchText: searchText, place: menu.place), at: now())
        }
        menu.closeAll()
        panel.orderOut(nil)
        // The panel no longer holds the keyboard: the browser's own word about its focus counts again.
        bridge?.panelDidHide()
        passwordField.panelClosed()
        targetInFront = false
        endLockScene()
        header.searchField.stringValue = ""
        // A half-typed master password must not wait in the field for whoever opens the panel next.
        if session.locked {
            session.passwordDraft = ""
            session.confirmDraft = ""
        }
        if refocusPrevious, NSApp.isActive, let previous = previousApp, !previous.isTerminated {
            previous.activate()
        }
        onPanelHidden?()
    }

    /// Escape closes for good: the next showing starts empty, however soon it comes.
    private func closeAsDone() {
        hide()
        recall.forget()
    }

    /// Runs `body` (a modal file chooser, a question, a menu) without the panel hiding when it loses key status.
    /// `underDialog` is false for a menu: it is not a dialog the panel could cover, and the panel stays on top.
    func keepOpen<T>(underDialog: Bool = true, _ body: () -> T) -> T {
        keepOpenDepth += 1
        if underDialog { ownDialogDepth += 1 }
        defer {
            if underDialog { ownDialogDepth -= 1 }
            keepOpenDepth -= 1
            if panel.isVisible {
                panel.makeKeyAndOrderFront(nil)
                focusInitialField()
            }
        }
        return body()
    }

    /// Presents a file panel after the app is active.
    ///
    /// This panel is non-activating, so the app is often inactive when Open Database
    /// is clicked. The first open panel built then selects the current folder and
    /// ignores clicks. The modal session activates the app, which is why cancelling
    /// and opening again works. Activation is requested first, and the panel is
    /// created on the next turn.
    func presentFilePanel(_ show: @escaping () -> Void) {
        guard !filePanelQueued else { return }
        let deferral = FilePanelTiming.deferPresentation(
            appIsActive: NSApp.isActive,
            hasPresentedFilePanel: hasPresentedFilePanel
        )
        hasPresentedFilePanel = true
        if !deferral {
            keepOpen(show)
            return
        }
        filePanelQueued = true
        keepOpenDepth += 1
        ownDialogDepth += 1
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.filePanelQueued = false
            self.keepOpen(show)
            self.ownDialogDepth -= 1
            self.keepOpenDepth -= 1
        }
    }

    /// Puts the panel and the menu's other windows at the level `PanelLevel` gives. A modal window of PasswordPie's
    /// that did not come through `keepOpen` counts as its own dialog too.
    private func applyLevel() {
        let level = PanelLevel.level(ownDialogOpen: ownDialogDepth > 0 || NSApp.modalWindow != nil)
        if panel.level != level { panel.level = level }
        menu.windowLevel = level
    }

    /// Touch ID cancel returns focus to another app. Stay open until the password field is key again.
    private func restoreLockPanelAfterTouchID() {
        DispatchQueue.main.async { [weak self] in
            self?.focusLockPanelIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.focusLockPanelIfNeeded()
                self?.touchIDPromptOpen = false
            }
        }
    }

    private func focusLockPanelIfNeeded() {
        guard panel.isVisible, session.locked else { return }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        focusInitialField()
    }

    /// A pinned window never takes key, so a click on it does not reach `panelResignedKey`.
    func pinnedWindowClicked() {
        guard PanelPresence.hidesOnFocusLoss(
            keepOpenDepth: keepOpenDepth,
            touchIDBusy: touchIDPromptOpen,
            recordingHotKey: session.recordingHotKey,
            autoHideEnabled: autoHideEnabled
        ) else { return }
        hide()
    }

    @objc private func panelBecameKey() {
        applyLevel()
    }

    @objc private func panelResignedKey() {
        applyLevel()
        guard PanelPresence.hidesOnFocusLoss(
            keepOpenDepth: keepOpenDepth,
            touchIDBusy: touchIDPromptOpen,
            recordingHotKey: session.recordingHotKey,
            autoHideEnabled: autoHideEnabled
        ) else { return }
        // Resign key closes the panel on the next pass, unless a child window, the popover or Large Type took key.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible, !self.panel.isKeyWindow, self.keepOpenDepth == 0, NSApp.modalWindow == nil else { return }
            guard PanelPresence.hidesOnFocusLoss(
                keepOpenDepth: self.keepOpenDepth,
                touchIDBusy: self.touchIDPromptOpen,
                recordingHotKey: self.session.recordingHotKey,
                autoHideEnabled: self.autoHideEnabled
            ) else { return }
            if let key = NSApp.keyWindow, self.isAuxiliary(key) { return }
            self.hide(refocusPrevious: false)
        }
    }

    private func isAuxiliary(_ window: NSWindow) -> Bool {
        window === AppDelegate.shared?.largeTypeWindow || menu.auxiliaryWindows.contains { $0 === window }
    }

    @objc private func appActivated(_ note: Notification) {
        guard panel.isVisible, PanelPresence.hidesOnFocusLoss(
            keepOpenDepth: keepOpenDepth,
            touchIDBusy: touchIDPromptOpen,
            recordingHotKey: session.recordingHotKey,
            autoHideEnabled: autoHideEnabled
        ) else { return }
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        hide(refocusPrevious: false)
    }

    // MARK: Layout and placement

    private func screen(for anchor: PanelAnchor) -> NSScreen? {
        switch anchor {
        case .statusItem(let rect):
            return NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main ?? NSScreen.screens.first
        case .hotkey:
            let mouse = NSEvent.mouseLocation
            return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
        }
    }

    private var currentScreen: NSScreen? {
        panel.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func applyLayout(locked: Bool, animated: Bool = false) {
        lockHost.isHidden = !(locked || animatingLock)
        effect.isHidden = locked && !animatingLock
        if locked, !animatingLock, let screen = currentScreen { setFrame(animated: animated, screen: screen) }
    }

    /// What the lock screen shows right now; its height is the locked panel's.
    var lockPresentation: LockScreenPresentation {
        LockScreenPresentation(session: session, locking: lockModel.locking)
    }

    private func lockFormChanged() {
        guard session.locked, !lockingOut, !animatingLock, panel.isVisible, let screen = currentScreen else { return }
        setFrame(animated: true, screen: screen)
    }

    private var panelSize: NSSize {
        if lockingOut {
            return NSSize(width: lockCardWidth, height: Metrics.lockCardHeight)
        }
        if session.locked || animatingLock {
            return NSSize(width: Metrics.width, height: LockScreenContent.fittedHeight(lockPresentation))
        }
        let visible = currentScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let area = MenuGeometry.confinement(visibleFrame: visible)
        let top = HeaderView.height + effect.bannerHeight + effect.batchRowHeight
        let height = top + min(max(contentHeight, MenuMetrics.minimumListHeight), max(area.height - top, 0))
        return NSSize(width: max(contentWidth, MenuGeometry.rootWidth), height: height)
    }

    private func setFrame(animated: Bool, screen: NSScreen) {
        let area = MenuGeometry.confinement(visibleFrame: screen.visibleFrame)
        let frame = MenuGeometry.frame(topLeft: topLeft, size: panelSize, in: area)
        if animated, panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.075
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
        effect.needsLayout = true
        menu.root.list.setFrameSize(NSSize(width: frame.width, height: menu.root.list.contentHeight))
        // An animated frame settles later and lays out as it goes. Otherwise the list is final as of now, for whatever is placed against it next.
        if !animated { effect.layoutSubtreeIfNeeded() }
        panel.invalidateShadow()
    }

    func menuRootNeedsLayout(contentWidth: CGFloat, contentHeight: CGFloat) {
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight
        header.showsSeparator = headerSeparatorVisible
        guard !session.locked, !animatingLock, let screen = currentScreen else { return }
        setFrame(animated: panel.isVisible && !menu.isReopeningSubmenus, screen: screen)
    }

    /// Only the ungrouped browsing list needs a line under the search field.
    private var headerSeparatorVisible: Bool {
        menu.query.isEmpty && menu.root.rows.first?.kind != .header
    }

    // MARK: Browser extension

    private func bindBridge() {
        guard let bridge else { return }
        bridge.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.bridgeStateChanged() } }
            .store(in: &cancellables)
        bridge.onPageChanged = { [weak self] in
            guard let self, self.panel.isVisible, !self.session.locked else { return }
            self.menu.siteSectionChanged()
        }
    }

    /// The banner follows the front browser's extension state while the panel is open, so it goes once the extension connects.
    private func bridgeStateChanged() {
        guard panel.isVisible else { return }
        updateBanner()
        if !session.locked, !animatingLock, let screen = currentScreen { setFrame(animated: true, screen: screen) }
    }

    private func updateBanner() {
        shownBanner = session.locked ? nil : bridge?.banner(for: previousApp, inFront: targetInFront)
        if let shownBanner { banner.show(shownBanner, browser: previousApp?.bundleURL) }
        effect.bannerHeight = shownBanner == nil ? 0 : ExtensionBannerView.height
    }

    /// A row in the panel, not a window: the rest of the panel keeps working while the question waits. One line: live
    /// agent requests waiting right now, or Chrome changes, or database notices (`MergeNotice`), or other-Mac requests.
    func noticeRowChanged() {
        let live = visibleLiveAgentRequests
        let requests = unannouncedRequests
        shownNotice = Self.notice(chromeBatch: session.chromeBatch, mergeNotice: session.mergeNotice, requests: requests, liveRequests: live)
        let line = Self.noticeLine(chromeBatch: session.chromeBatch, mergeNotice: session.mergeNotice, requests: requests, liveRequests: live)
        let badge = shownNotice == .liveAgentRequests ? live : 0
        batchRow.show(line?.summary, action: line?.action ?? ChromeBatchRowView.reviewTitle, badgeCount: badge)
        effect.batchRowHeight = line == nil ? 0 : ChromeBatchRowView.height
        if panel.isVisible, !session.locked, !animatingLock, let screen = currentScreen { setFrame(animated: true, screen: screen) }
    }

    /// What the one notice row is about.
    enum Notice: Equatable {
        case liveAgentRequests, chrome, merge, requests
    }

    private var shownNotice: Notice?
    private var dismissedLiveAgentCount: Int = 0

    /// Live local agent requests (120s timeout) first; then Chrome's question; then a database file that cannot be read;
    /// then requests from other Macs not yet announced (docs/WAITING_REQUESTS.md, "Saying so once"); then other merge notices.
    static func notice(chromeBatch: ChromeBatch?, mergeNotice: MergeNotice?, requests: Int = 0, liveRequests: Int = 0) -> Notice? {
        if liveRequests > 0 { return .liveAgentRequests }
        if chromeBatch != nil { return .chrome }
        if case .unreadable? = mergeNotice { return .merge }
        if requests > 0 { return .requests }
        return mergeNotice == nil ? nil : .merge
    }

    static func noticeLine(chromeBatch: ChromeBatch?, mergeNotice: MergeNotice?, requests: Int = 0, liveRequests: Int = 0) -> (summary: String, action: String)? {
        switch notice(chromeBatch: chromeBatch, mergeNotice: mergeNotice, requests: requests, liveRequests: liveRequests) {
        case .liveAgentRequests?: return (liveAgentRequestsNotice(liveRequests), ChromeBatchRowView.reviewTitle)
        case .chrome?: return chromeBatch.map { ($0.summary, ChromeBatchRowView.reviewTitle) }
        case .merge?: return mergeNotice.map { ($0.summary, $0.actionTitle) }
        case .requests?: return (requestsNotice(requests), ChromeBatchRowView.reviewTitle)
        case nil: return nil
        }
    }

    static func liveAgentRequestsNotice(_ count: Int) -> String {
        count == 1 ? "1 agent request waiting" : "\(count) agent requests waiting"
    }

    private var visibleLiveAgentRequests: Int {
        #if PP_DIRECT
        let live = AppDelegate.shared?.agentAccess?.inbox.liveCount ?? 0
        if live == 0 {
            dismissedLiveAgentCount = 0
            return 0
        }
        return live == dismissedLiveAgentCount ? 0 : live
        #else
        return 0
        #endif
    }

    private func reviewLiveAgentRequests() {
        #if PP_DIRECT
        AppDelegate.shared?.openAgentRequestPanel()
        #endif
    }

    /// Dismissing the Quick Access notice row only hides the row until the count changes; never denies requests.
    private func dismissLiveAgentRequestsNotice() {
        #if PP_DIRECT
        dismissedLiveAgentCount = AppDelegate.shared?.agentAccess?.inbox.liveCount ?? 0
        noticeRowChanged()
        #endif
    }

    /// "1 request from another Mac is waiting". Direct download only: other builds never have one.
    private static func requestsNotice(_ count: Int) -> String {
        #if PP_DIRECT
        return AgentAccess.requestsNotice(count)
        #else
        return ""
        #endif
    }

    /// Requests from other Macs this Mac has not announced: the notice row. Never any outside the direct download.
    private var unannouncedRequests: Int {
        #if PP_DIRECT
        return AppDelegate.shared?.agentAccess?.unannouncedRequests ?? 0
        #else
        return 0
        #endif
    }

    /// Review on the row, or the gear menu's Requests from Other Macs…: Preferences > Agents, and what is listed is
    /// announced.
    private func reviewRequests() {
        announceRequests()
        showPreferences(at: requestsSection)
    }

    /// × on the row: announced, and the row and the dot go.
    private func announceRequests() {
        #if PP_DIRECT
        AppDelegate.shared?.agentAccess?.announceRequests()
        #endif
    }

    private var requestsSection: PreferencesSection? {
        #if PP_DIRECT
        return .agents
        #else
        return nil
        #endif
    }

    private func installBannerExtension() {
        guard let shownBanner, shownBanner.isAction, let bridge else { return }
        hide(refocusPrevious: false)
        bridge.install(shownBanner, in: FrontApp(previousApp, inFront: targetInFront))
    }

    /// The app the panel opened over, when accounts can be linked to it. Nil over a browser and once the panel closed.
    var menuLinkableApp: LinkedApp? {
        AppIdentity.linkable(previousApp, inFront: targetInFront)
    }

    func menuCopyPrimary(of id: UUID) {
        runCopy(.copyPrimary, of: id)
    }

    var menuPasswordField: PasswordFieldTarget? {
        panel.isVisible && targetInFront ? passwordField.target : nil
    }

    func menuKeepingTarget() -> (() -> Void) -> Void {
        let held = (app: previousApp, inFront: targetInFront)
        return { [weak self] body in
            guard let self else { return body() }
            let saved = self.heldTarget
            self.heldTarget = held
            defer { self.heldTarget = saved }
            body()
        }
    }

    /// The front browser's site and its accounts, for the top of the initial menu. Over any other app: the accounts
    /// linked to that app.
    private func siteSectionRows() -> [MenuRow] {
        if let app = menuLinkableApp {
            return MenuBuilder.appRows(app: app, entries: session.appEntries(for: app), sources: session.entrySources)
        }
        guard let bridge, let browser = BrowserBridge.browser(forBundleID: previousApp?.bundleIdentifier),
              let page = bridge.pageURL(for: browser, app: previousApp?.bundleIdentifier, inFront: targetInFront), let site = BrowserSite(url: page) else { return [] }
        let entries = SiteSuggestions.entries(session.allEntries, pageURL: page, lastUsed: session.lastUsedMap)
        return MenuBuilder.siteRows(site: site.key, entries: entries, sources: session.entrySources)
    }

    // MARK: Dragging

    private func savedTopLeft() -> NSPoint? {
        guard let text = UserDefaults.standard.string(forKey: positionKey) else { return nil }
        let point = NSPointFromString(text)
        return NSScreen.screens.contains { $0.frame.contains(point) } ? point : nil
    }

    private func dragEnded() {
        menu.closeAll()
        guard !attached, let screen = currentScreen else { return }
        let origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let centered = MenuGeometry.centeredTopLeft(screenFrame: screen.frame)
        topLeft = origin
        if MenuGeometry.shouldSnapToCenter(topLeft: origin, centered: centered) {
            UserDefaults.standard.removeObject(forKey: positionKey)
            topLeft = centered
            setFrame(animated: true, screen: screen)
        } else {
            UserDefaults.standard.set(NSStringFromPoint(origin), forKey: positionKey)
        }
    }

    // MARK: Lock and unlock

    private func lockedChanged(to locked: Bool) {
        updateBanner()
        if locked {
            recall.forget()
            lockAnimation()
        } else {
            // An unlock can land while the lock scene still plays (Open Database… then a quick Touch ID).
            // End the scene first, so the panel is opaque again and its fade cannot hide the open menu.
            endLockScene()
            unlockAnimation()
        }
    }

    /// The locked card fades in over the menu while the panel folds to it, the logo settles as the padlock clicks,
    /// and the card lifts and fades out. A lock with the panel closed is silent.
    private func lockAnimation() {
        sceneGeneration &+= 1
        guard panel.isVisible else {
            applyLayout(locked: true)
            return
        }
        menu.closeAll()
        animatingLock = true
        lockingOut = true
        lockCardWidth = panel.frame.width
        lockModel.locking = true
        lockModel.open = true
        lockModel.turned = true
        // The locked card replaces the form; no keystroke should land in it.
        panel.makeFirstResponder(nil)
        applyLayout(locked: true)
        // The card starts with the menu's corners, so none of the menu shows past it.
        lockHost.layer?.cornerRadius = Self.menuRadius
        // The backdrop follows the card, so the menu's square top corners do not show through its rounded ones.
        effect.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        let scene = lockScene
        sceneStep(after: 0) { controller in
            controller.lockModel.open = false
            controller.foldIntoCard(duration: scene.fold)
        }
        sceneStep(after: scene.settle) {
            $0.lockModel.turned = false
            $0.playSound(.lock)
        }
        sceneStep(after: scene.fadeStart) { controller in
            let generation = controller.sceneGeneration
            var lifted = controller.panel.frame
            lifted.origin.y += LockScene.lift
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = scene.fadeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                controller.panel.animator().alphaValue = 0
                controller.panel.animator().setFrame(lifted, display: true)
            }, completionHandler: { [weak controller] in
                MainActor.assumeIsolated {
                    guard let controller, controller.sceneGeneration == generation else { return }
                    controller.hide()
                }
            })
        }
    }

    /// The panel folds from the menu's frame to the locked card, from the same top-left corner, as both layers round
    /// their corners from the menu's to the card's.
    private func foldIntoCard(duration: TimeInterval) {
        guard let screen = currentScreen else { return }
        let area = MenuGeometry.confinement(visibleFrame: screen.visibleFrame)
        let corner = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let card = MenuGeometry.frame(topLeft: corner, size: panelSize, in: area)
        for layer in [lockHost.layer, effect.layer].compactMap({ $0 }) {
            let rounding = CABasicAnimation(keyPath: "cornerRadius")
            rounding.fromValue = layer.cornerRadius
            rounding.toValue = Self.lockRadius
            rounding.duration = duration
            rounding.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.cornerRadius = Self.lockRadius
            layer.add(rounding, forKey: "cornerRadius")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(card, display: true)
        }
        panel.invalidateShadow()
    }

    /// An attached menu hangs from the status item, so only its bottom corners are rounded.
    private var menuMaskedCorners: CACornerMask {
        attached
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    static let menuRadius: CGFloat = 5
    static let lockRadius: CGFloat = 16

    /// Runs one step of the current lock scene, unless the scene has ended since.
    private func sceneStep(after delay: TimeInterval, _ body: @escaping (PanelController) -> Void) {
        let generation = sceneGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.lockingOut, self.sceneGeneration == generation else { return }
            body(self)
        }
    }

    /// Stops the lock scene where it is: the panel is opaque again and the form comes back.
    private func endLockScene() {
        guard lockingOut else { return }
        sceneGeneration &+= 1
        lockingOut = false
        lockModel.locking = false
        animatingLock = false
        lockModel.open = false
        lockModel.turned = false
        // A fold still in flight must not hold the presentation at a radius the model no longer has.
        lockHost.layer?.removeAnimation(forKey: "cornerRadius")
        effect.layer?.removeAnimation(forKey: "cornerRadius")
        lockHost.layer?.cornerRadius = Self.lockRadius
        effect.layer?.cornerRadius = Self.menuRadius
        effect.layer?.maskedCorners = menuMaskedCorners
        // A zero-length animation replaces a fade still in flight, which would otherwise finish at 0.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        // Still on screen, the card grows into the lock form; otherwise the next showing places it.
        applyLayout(locked: session.locked, animated: panel.isVisible)
    }

    /// The mark pulses, then the form fades for 0.3 s before the menu takes over.
    private func unlockAnimation() {
        header.searchField.stringValue = ""
        menu.reset()
        guard panel.isVisible else {
            applyLayout(locked: false)
            return
        }
        sceneGeneration &+= 1
        let generation = sceneGeneration
        // Unlocking in the open panel is the moment Chrome may ask. The menu stays up while the read runs.
        session.noteChromePanelShown()
        animatingLock = true
        effect.isHidden = false
        header.isHidden = false
        menu.root.scroll.isHidden = false
        lockHost.isHidden = false
        panel.makeFirstResponder(nil)
        lockModel.turned = true
        playSound(.unlock)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.sceneGeneration == generation else { return }
            self.lockModel.open = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.sceneGeneration == generation else { return }
                self.animatingLock = false
                self.applyLayout(locked: false)
                if let screen = self.currentScreen { self.setFrame(animated: true, screen: screen) }
                self.panel.makeFirstResponder(self.header.searchField)
            }
        }
    }

    private func wrongPassword() {
        shake()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.session.locked else { return }
            self.session.message = self.session.wrongPasswordMessage
            self.lockModel.fields.primary?.selectText(nil)
        }
    }

    /// Window shake: 8 px, three swings, 0.5 s.
    private func shake() {
        guard panel.isVisible else { return }
        let home = panel.frame.origin
        let start = CACurrentMediaTime()
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let t = (CACurrentMediaTime() - start) / 0.5
                if t >= 1 {
                    self.panel.setFrameOrigin(home)
                    timer.invalidate()
                } else {
                    self.panel.setFrameOrigin(NSPoint(x: home.x + 8 * sin(t * 3 * 2 * .pi), y: home.y))
                }
            }
        }
    }

    func passwordTyped() {
        if !session.message.isEmpty { session.message = "" }
    }

    // MARK: Header actions

    func headerSearchChanged(_ text: String) {
        menu.setQuery(text)
        header.showsSeparator = headerSeparatorVisible
    }

    func headerKey(_ key: MenuKey) -> Bool {
        guard !session.locked else { return false }
        return menu.handle(key)
    }

    func headerShortcut(_ shortcut: QuickAccessShortcut) -> Bool {
        guard !session.locked else { return true }
        runQuickAccess(shortcut)
        return true
    }

    func headerEscape() {
        switch quickAccessEscape(searchIsEmpty: searchText.isEmpty) {
        case .clearSearch:
            header.searchField.stringValue = ""
            header.searchField.currentEditor()?.string = ""
            headerSearchChanged("")
        case .close:
            closeAsDone()
        }
    }

    /// The field editor holds the text while the search field is focused.
    private var searchText: String {
        header.searchField.currentEditor()?.string ?? header.searchField.stringValue
    }

    func headerLogoClicked(_ view: NSView) {
        let menu = NSMenu()
        add(to: menu, "Open Database…", #selector(openDatabase))
        add(to: menu, "New Database…", #selector(newDatabase))
        popUp(menu, from: view)
    }

    func headerGearClicked(_ view: NSView) {
        popUp(gearMenu(), from: view)
    }

    func showGearMenu() {
        popUp(gearMenu(), from: header.subviews.last ?? header)
    }

    func menuHide() { hide() }

    /// The empty database's rows. Sync Chrome only opens its section: switching it on asks macOS for the Chrome key,
    /// which the user has not asked for yet.
    func menuPerform(_ action: MenuAction) {
        switch action {
        case .importPasswords: showPreferences(at: .importPasswords)
        case .syncChrome:
            #if PP_DIRECT
            showPreferences(at: .chrome)
            #else
            showPreferences(at: nil)
            #endif
        case .newItem(let kind): newItem(kind)
        }
    }

    private func showPreferences(at section: PreferencesSection?) {
        hide(refocusPrevious: false)
        AppDelegate.shared?.showPreferences(at: section)
    }

    private func popUp(_ menu: NSMenu, from view: NSView) {
        self.menu.root.list.selectedIndex = nil
        self.menu.closeAll()
        keepOpen(underDialog: false) { _ = menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: view.bounds.maxY), in: view) }
    }

    private func gearMenu() -> NSMenu {
        let gear = NSMenu()
        if session.locked {
            add(to: gear, "Preferences…", #selector(openPreferences))
            add(to: gear, browserExtensionsMenuTitle, #selector(openBrowserExtensions))
            add(to: gear, "Open Database…", #selector(openDatabase))
            gear.addItem(.separator())
            add(to: gear, "Quit \(AppNamespace.appName)", #selector(quit))
            return gear
        }
        let major = add(to: gear, "Search Major Fields", #selector(searchMajor))
        major.state = session.searchAll ? .off : .on
        let all = add(to: gear, "Search All Fields", #selector(searchAll))
        all.state = session.searchAll ? .on : .off
        gear.addItem(.separator())
        // The kinds New Item makes, as in the menu's New Item; ⌘N, typed in the menu, still makes a login.
        let kinds = NSMenu()
        for (index, kind) in ItemTemplate.creatable.enumerated() {
            let item = add(to: kinds, kind.singularName, #selector(newItemOfKind(_:)))
            item.tag = index
            item.image = NSImage(systemSymbolName: newItemSymbol(kind), accessibilityDescription: nil)
        }
        gear.addItem(withTitle: "New Item", action: nil, keyEquivalent: "").submenu = kinds
        add(to: gear, "Lock", #selector(lockNow), key: "l")
        #if PP_DIRECT
        // Beside Lock while an open database holds standing permissions of any Mac; asks first, as Revoke All does.
        if let agents = AppDelegate.shared?.agentAccess {
            agents.refreshStanding()
            if agents.anyGrants { add(to: gear, "Revoke Agent Permissions", #selector(revokeAgentPermissions)) }
        }
        #endif
        gear.addItem(.separator())
        add(to: gear, "Preferences…", #selector(openPreferences), key: ",")
        add(to: gear, browserExtensionsMenuTitle, #selector(openBrowserExtensions))
        add(to: gear, importPasswordsMenuTitle, #selector(openImport))
        add(to: gear, "Open Database…", #selector(openDatabase))
        add(to: gear, "New Database…", #selector(newDatabase))
        // docs/UX.md, "The same database on two Macs".
        add(to: gear, mergeFromFileMenuTitle, #selector(mergeFromFile))
        if session.hasItemsChangedOnBoth { add(to: gear, changedOnBothMenuTitle, #selector(showChangedOnBoth)) }
        #if PP_DIRECT
        // While any request from another Mac waits (docs/WAITING_REQUESTS.md, "Saying so once").
        if let agents = AppDelegate.shared?.agentAccess, !agents.otherMacRequests.isEmpty {
            add(to: gear, otherMacRequestsMenuTitle, #selector(showOtherMacRequests))
        }
        #endif
        gear.addItem(.separator())
        add(to: gear, "Quit \(AppNamespace.appName)", #selector(quit))
        return gear
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func searchMajor() { session.searchAll = false }
    @objc private func searchAll() { session.searchAll = true }
    private func newItem(_ kind: ItemCategory = .login) { hide(refocusPrevious: false); session.newEntry(kind) }
    @objc private func newItemOfKind(_ sender: NSMenuItem) {
        newItem(ItemTemplate.creatable.indices.contains(sender.tag) ? ItemTemplate.creatable[sender.tag] : .login)
    }
    @objc private func lockNow() { session.lock() }
    #if PP_DIRECT
    /// Asks the same question as Preferences > Agents > Revoke All before ending every standing permission.
    @objc private func revokeAgentPermissions() {
        guard let agents = AppDelegate.shared?.agentAccess else { return }
        let alert = NSAlert()
        alert.messageText = "Revoke all standing permissions?"
        alert.informativeText = agents.revokeAllQuestion
        alert.addButton(withTitle: "Revoke All")
        alert.addButton(withTitle: "Cancel")
        if keepOpen({ alert.runModal() }) == .alertFirstButtonReturn { agents.revokeAll() }
    }
    #endif
    @objc private func openPreferences() { hide(refocusPrevious: false); AppDelegate.shared?.showPreferences() }
    @objc private func openBrowserExtensions() { showPreferences(at: .browserExtensions) }
    @objc private func openImport() { showPreferences(at: .importPasswords) }
    @objc private func openDatabase() { session.chooseDatabase() }
    @objc private func mergeFromFile() { session.mergeFromFile() }
    @objc private func showOtherMacRequests() { hide(refocusPrevious: false); reviewRequests() }
    @objc private func showChangedOnBoth() { hide(refocusPrevious: false); AppDelegate.shared?.showChangedOnBoth() }
    @objc private func newDatabase() { session.newDatabase() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Key equivalents

    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if key == "\r", flags == .command, !session.locked, menu.handleCommandReturn() { return true }
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        let control = flags.contains(.control)
        if !session.locked,
           let shortcut = quickAccessShortcut(QuickAccessKeyPress(
               key: key,
               command: true,
               shift: shift,
               option: option,
               control: control
           )) {
            runQuickAccess(shortcut)
            return true
        }
        // No main menu is relied on: the standard edit commands go straight down the responder chain.
        // Item shortcuts above already consumed ⌥⌘C. Plain ⌘C copies the search text.
        if !shift, let action = Self.editActions[key] {
            let selection = (panel.firstResponder as? NSTextView)?.selectedRange().length
            if editCommandWouldEmptyClipboard(key: key, selectionLength: selection) { return true }
            return NSApp.sendAction(action, to: nil, from: nil)
        }
        if key == "z", shift { return NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
        guard !session.locked else { return key == "," ? { showGearMenu(); return true }() : false }
        switch (key, shift) {
        case (",", false):
            showGearMenu()
        case ("n", false):
            newItem()
        case ("l", false):
            lockNow()
        case ("e", _):
            guard let id = menu.currentEntryID else { return true }
            hide(refocusPrevious: false)
            session.edit(id)
        default:
            return false
        }
        return true
    }

    private func runCopy(_ shortcut: QuickAccessShortcut, of id: UUID) {
        switch session.runCopyShortcut(shortcut, of: id) {
        case .copied: hide()
        // The plans take the keyboard, so focus does not go back to the app underneath.
        case .premiumRequired: hide(refocusPrevious: false)
        case .nothingToCopy: break
        }
    }

    /// Copies dismiss Quick Access only when there is something to put on the clipboard.
    /// Large Type opens over it and leaves it open, as it does from the password's arrow.
    private func runQuickAccess(_ shortcut: QuickAccessShortcut) {
        guard let id = menu.currentEntryID else { return }
        switch shortcut {
        case .copyPrimary, .copyPassword, .copyOneTimePassword:
            runCopy(shortcut, of: id)
        case .pinItem:
            session.pinEntry(id)
        case .largeTypePassword:
            session.runLargeTypeShortcut(of: id)
        case .openAndFill:
            let website = session.entry(id).flatMap { otherWebsite(of: $0, matching: menu.query) }
            session.fill(id, .openAndFill, website: website)
        case .fillFocusedApp:
            session.fill(id, .fill)
        }
    }

    private static let editActions: [String: Selector] = [
        "x": #selector(NSText.cut(_:)),
        "c": #selector(NSText.copy(_:)),
        "v": #selector(NSText.paste(_:)),
        "a": #selector(NSText.selectAll(_:)),
        "z": Selector(("undo:"))
    ]
}
