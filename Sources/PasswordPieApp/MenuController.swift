import AppKit
import Combine
import PasswordPieCore
import SwiftUI

/// Keys the search field forwards to the deepest open menu level.
enum MenuKey {
    case up, down, left, right, enter
}

@MainActor
protocol MenuHost: AnyObject {
    var rootWindow: NSWindow { get }
    /// The root list needs `width` x `height` (list only, no header).
    func menuRootNeedsLayout(contentWidth: CGFloat, contentHeight: CGFloat)
    func menuHide()
    /// An action row ran. The host hides the panel if the action leaves it.
    func menuPerform(_ action: MenuAction)
    /// The app the menu is over, when accounts can be linked to it.
    var menuLinkableApp: LinkedApp? { get }
    /// Return on an account linked to the app in front: copy its username and close, as ⌃⌘C does.
    func menuCopyPrimary(of id: UUID)
    /// The app the menu is over had its caret in a password box as the menu opened (`PasswordFieldSnapshot`).
    var menuPasswordField: PasswordFieldTarget? { get }
    /// Runs what Return did before as if the menu were still open over the same app, after it has closed: a fill or a
    /// copy goes by the app the menu was over, not whatever is in front by then.
    func menuKeepingTarget() -> (() -> Void) -> Void
}

extension MenuHost {
    var menuPasswordField: PasswordFieldTarget? { nil }
    func menuKeepingTarget() -> (() -> Void) -> Void { { $0() } }
}

/// A child window that never takes key status, so the search field in the root panel keeps the keyboard.
final class MenuChildPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class MenuLevel {
    enum Content {
        case rows
        case generator(GeneratorModel)
    }

    var rows: [MenuRow]
    let list: MenuListView
    let scroll: NSScrollView
    var window: MenuChildPanel?
    var content: Content = .rows
    /// Screen-space top of the parent row that opened this level.
    var anchorTop: CGFloat = 0
    var parentIndex: Int?

    init(rows: [MenuRow]) {
        self.rows = rows
        list = MenuListView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        list.autoresizingMask = [.width]
        scroll = NSScrollView(frame: list.frame)
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = list
        scroll.autoresizingMask = [.width, .height]
        list.setRows(rows)
    }

    var selectedRow: MenuRow? {
        list.selectedIndex.map { rows[$0] }
    }

    var firstSelectable: Int? { rows.firstIndex { $0.isSelectable } }
}

/// Drives the menu: levels of rows (the root list plus cascading child windows), hover timers, keys, and the details popover.
@MainActor
final class MenuController: NSObject, MenuListDelegate, NSPopoverDelegate {
    unowned let session: VaultSession
    weak var host: MenuHost?
    /// Rows for the top of the initial menu: the site the browser is on and its accounts. Empty when there are none.
    var siteSection: (() -> [MenuRow])?
    private(set) var levels: [MenuLevel] = []
    private(set) var query = ""
    /// The level of the submenus: the panel's own, which `PanelController` moves with it (`PanelLevel`).
    var windowLevel = PanelLevel.level(ownDialogOpen: false) {
        didSet {
            guard windowLevel != oldValue else { return }
            levels.forEach { $0.window?.level = windowLevel }
        }
    }
    private var popover: NSPopover?
    private var details: DetailsModel?
    private var detailsLevel: MenuLevel?
    private var detailsIndex: Int?
    private var popoverShownThisSession = false
    private var pendingOpen: DispatchWorkItem?
    /// The row `pendingOpen` will open.
    private var pendingOpenRow: (level: ObjectIdentifier, index: Int)?
    private var pendingSelect: DispatchWorkItem?
    private var widest: CGFloat = MenuGeometry.rootWidth
    private var lastPointerScreen: NSPoint?
    /// Below the root: the rows `reopenSubmenus()` still has to walk to.
    private var submenusToReopen: [MenuRowRef] = []

    var root: MenuLevel { levels[0] }
    var deepest: MenuLevel { levels[levels.count - 1] }
    var popoverIsOpen: Bool { popover?.isShown ?? false }
    /// The details beside the menu, while they are open.
    var openDetails: DetailsModel? { popoverIsOpen ? details : nil }

    private var badgeSubscription: AnyCancellable?

    init(session: VaultSession) {
        self.session = session
        super.init()
        badgeSubscription = session.$chromeBadgeIDs
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.levels.forEach { $0.list.chromeAccountsChanged() } }
        let level = MenuLevel(rows: [])
        level.list.delegate = self
        levels = [level]
    }

    // MARK: Building

    /// A showing with nothing to recall starts from the initial menu with the first row selected.
    func reset() {
        closeAll()
        query = ""
        widest = MenuGeometry.rootWidth
        submenusToReopen = []
        rebuildRoot(selectFirst: true)
    }

    func setQuery(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != query else { return }
        query = trimmed
        closeAll()
        rebuildRoot(selectFirst: true)
    }

    /// Entries changed (favorite toggled, item saved): rebuild without losing the query or the selected row.
    /// While the popover is open (its star toggles a favorite) the rebuild waits for the next showing instead of closing it.
    func refresh() {
        guard !popoverIsOpen else { return }
        rebuild(at: place)
        // A hidden panel has no parent to hang a child window from.
        if host?.rootWindow.isVisible == true { reopenSubmenus() }
    }

    /// Child windows do not follow the panel, so while submenus wait to reopen the panel must take its final size at once.
    var isReopeningSubmenus: Bool { !submenusToReopen.isEmpty }

    /// Where the keyboard is now. Stops at the first level with no selected row.
    var place: MenuPlace {
        var path: [MenuRowRef] = []
        for level in levels {
            guard let row = level.selectedRow else { break }
            path.append(MenuRowRef(row))
        }
        return MenuPlace(query: query, path: path)
    }

    /// Brings back `place` in the root list. Child windows are placed against the panel's final frame, so call
    /// `reopenSubmenus()` once the panel is on screen.
    func restore(_ place: MenuPlace) {
        widest = MenuGeometry.rootWidth
        rebuild(at: place)
    }

    private func rebuild(at place: MenuPlace) {
        closeAll()
        query = place.query
        // Set before the rebuild lays out the panel: see `isReopeningSubmenus`.
        submenusToReopen = Array(place.path.dropFirst())
        rebuildRoot(selectFirst: false)
        guard let first = place.path.first, let index = reveal(first, in: root) else {
            selectFirst(in: root)
            submenusToReopen = []
            return
        }
        root.list.selectedIndex = index
    }

    /// Opens the submenus `restore` could not, each with its row selected, and scrolls the selection into view.
    /// A row that is gone ends the walk at its parent, with the first row of that list selected.
    func reopenSubmenus() {
        let path = submenusToReopen
        submenusToReopen = []
        for ref in path {
            let parent = deepest
            guard let index = parent.list.selectedIndex, parent.rows[index].kind == .submenu else { break }
            parent.list.scrollToVisible(row: index)
            openChild(of: parent, at: index, rows: parent.rows[index].children, content: .rows, selectFirst: false)
            guard let found = reveal(ref, in: deepest) else {
                selectFirst(in: deepest)
                break
            }
            deepest.list.selectedIndex = found
        }
        for level in levels {
            if let index = level.list.selectedIndex { level.list.scrollToVisible(row: index) }
        }
    }

    /// The row's index in `level`, expanding the "Show N more" row that hides it if there is one.
    private func reveal(_ ref: MenuRowRef, in level: MenuLevel) -> Int? {
        if let index = level.rows.firstIndex(where: ref.matches) { return index }
        guard let more = level.rows.firstIndex(where: { row in
            row.kind == .showMore && row.children.contains(where: ref.matches)
        }) else { return nil }
        expand(level, at: more)
        return level.rows.firstIndex(where: ref.matches)
    }

    private func rebuildRoot(selectFirst first: Bool) {
        let rows = query.isEmpty ? topLevelRows() : searchRows()
        root.rows = rows
        root.list.setRows(rows)
        if first { selectFirst(in: root) }
        layoutRoot()
    }

    /// Built in the background by the session. Until the first build for this unlock is done, one placeholder row shows.
    /// Above it, the accounts for the site the browser is on, when there are any.
    private func topLevelRows() -> [MenuRow] {
        (siteSection?() ?? []) + (session.topLevelRows ?? [MenuRow(kind: .disabled, title: "Loading…")])
    }

    /// The tab the browser is on changed while the panel is open. The site group appears, changes or goes; the first
    /// row is selected again only if the keyboard has not moved yet.
    func siteSectionChanged() {
        guard query.isEmpty, !popoverIsOpen else { return }
        let untouched = levels.count == 1 && (root.list.selectedIndex == nil || root.list.selectedIndex == root.firstSelectable)
        if untouched {
            rebuildRoot(selectFirst: true)
        } else {
            refresh()
        }
    }

    /// Searches what the session has indexed so far. More results appear as indexing goes on.
    private func searchRows() -> [MenuRow] {
        let rows = MenuBuilder.searchResults(
            index: session.searchIndex,
            query: query,
            scope: session.searchAll ? .allFields : .major,
            lastUsed: session.lastUsedMap,
            sources: session.entrySources
        )
        guard session.indexing, rows.count == 1, rows[0].kind == .disabled else { return rows }
        return [MenuRow(kind: .disabled, title: "Searching…")]
    }

    /// The session finished more background work. Only the visible list is rebuilt, so an open submenu is not closed by
    /// indexing that does not change it.
    func catalogUpdated(topLevel: Bool) {
        guard topLevel == query.isEmpty else { return }
        refresh()
    }

    private func layoutRoot() {
        let screenWidth = (host?.rootWindow.screen ?? NSScreen.main)?.frame.width ?? 1440
        let preferred = MenuListView.preferredWidth(of: root.rows)
        let width = MenuGeometry.width(widestRow: preferred, minimum: MenuGeometry.rootWidth, screenWidth: screenWidth)
        // The width never shrinks while the panel is open.
        widest = max(widest, width)
        host?.menuRootNeedsLayout(contentWidth: widest, contentHeight: root.list.contentHeight)
    }

    private func selectFirst(in level: MenuLevel) {
        level.list.selectedIndex = level.firstSelectable
    }

    // MARK: Keys

    /// ⌘Return on a previous password restores it. Anywhere else it is not this key's business.
    func handleCommandReturn() -> Bool {
        guard popoverIsOpen, let details else { return false }
        return details.restoreFocused()
    }

    /// Returns true when the key was consumed; false lets the text field handle it (caret movement).
    func handle(_ key: MenuKey) -> Bool {
        cancelPending()
        if popoverIsOpen, let details {
            switch key {
            case .up: details.move(-1); return true
            case .down: details.move(1); return true
            case .left: closePopover(); return true
            case .right: return true
            case .enter: details.activateFocused(); return true
            }
        }
        if case .generator(let model) = deepest.content {
            switch key {
            case .left: closeChildren(after: levels.count - 2); return true
            case .enter: model.copyAndHide(); return true
            default: return true
            }
        }
        let level = deepest
        switch key {
        case .up: move(in: level, by: -1); return true
        case .down: move(in: level, by: 1); return true
        case .right:
            guard let index = level.list.selectedIndex else { return false }
            return open(level, index, selectFirst: true)
        case .enter:
            guard let index = level.list.selectedIndex else { return true }
            _ = activate(level, index, viaKeyboard: true)
            return true
        case .left:
            guard levels.count > 1 else { return false }
            closeChildren(after: levels.count - 2)
            return true
        }
    }

    private func move(in level: MenuLevel, by delta: Int) {
        let rows = level.rows
        guard !rows.isEmpty else { return }
        guard let current = level.list.selectedIndex else {
            if delta > 0 { level.list.selectedIndex = level.firstSelectable }
            return
        }
        var next = current + delta
        while rows.indices.contains(next), !rows[next].isSelectable { next += delta }
        guard rows.indices.contains(next) else { return }
        level.list.selectedIndex = next
        level.list.scrollToVisible(row: next)
    }

    // MARK: Opening

    /// Opens the submenu or details for `index` now. Returns false when the row opens nothing.
    @discardableResult
    private func open(_ level: MenuLevel, _ index: Int, selectFirst first: Bool) -> Bool {
        let row = level.rows[index]
        switch row.kind {
        case .submenu:
            openChild(of: level, at: index, rows: row.children, content: .rows, selectFirst: first)
            return true
        case .generator:
            openChild(of: level, at: index, rows: [], content: .generator(GeneratorModel(session: session)), selectFirst: false)
            return true
        case .entry(let id):
            showDetails(for: id, in: level, at: index)
            return true
        case .showMore:
            expand(level, at: index)
            return true
        default:
            return false
        }
    }

    private func activate(_ level: MenuLevel, _ index: Int, viaKeyboard: Bool) -> Bool {
        let row = level.rows[index]
        switch row.kind {
        case .submenu, .generator:
            // Return opens with the first row selected; a click only opens.
            return open(level, index, selectFirst: viaKeyboard)
        case .showMore:
            expand(level, at: index)
            return true
        case .entry(let id):
            blink(level, index) { [weak self] in self?.performAction(for: id) }
            return true
        case .action(let action):
            blink(level, index) { [weak self] in self?.host?.menuPerform(action) }
            return true
        default:
            return false
        }
    }

    /// Deselect, reselect after 50 ms, act 150 ms later.
    private func blink(_ level: MenuLevel, _ index: Int, then action: @escaping () -> Void) {
        level.list.selectedIndex = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak level] in
            level?.list.selectedIndex = index
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: action)
        }
    }

    private func hasDefaultAction(_ entry: VaultEntry) -> Bool {
        entry.category == .login || entry.category == .password
    }

    /// Login: fill the browser tab on its site, or open the site and fill. Password: fill the previous app. Everything else has no default action.
    /// Over an app whose password box had the caret as the menu opened, a login's password is typed there instead.
    private func performAction(for id: UUID) {
        guard let entry = session.entry(id) else { return }
        // Asked once: it reads the app's signature.
        let linkable = host?.menuLinkableApp
        let usual = usualAction(for: entry, over: linkable)
        // Only for the app the menu is over: a password box read in another app, or over a browser, does not count.
        if entry.category == .login, let app = linkable, let field = host?.menuPasswordField, field.app == app {
            let keepingTarget = host?.menuKeepingTarget() ?? { $0() }
            session.typePassword(id, into: field, otherwise: { keepingTarget(usual) })
            return
        }
        usual()
    }

    /// What Return did before there was a password box to type into. Decided now, while the menu is open: once it
    /// closes there is no app it is over and no search.
    private func usualAction(for entry: VaultEntry, over linkable: LinkedApp?) -> () -> Void {
        let id = entry.id
        // Over an app this account is linked to, Return is for that app: there is no page to open or fill.
        if entry.category == .login, session.isLinked(id, to: linkable) {
            return { [weak self] in self?.host?.menuCopyPrimary(of: id) }
        }
        let session = session
        switch entry.category {
        case .login:
            let website = otherWebsite(of: entry, matching: query)
            return { session.fill(id, .fillOrOpen, website: website) }
        case .password: return { session.fill(id, .fill) }
        default: return {}
        }
    }

    private func expand(_ level: MenuLevel, at index: Int) {
        let row = level.rows[index]
        level.rows.replaceSubrange(index...index, with: row.children)
        level.list.setRows(level.rows)
        level.list.selectedIndex = index
        if level === root {
            layoutRoot()
        } else {
            place(level)
        }
    }

    // MARK: Child windows

    private func levelIndex(_ level: MenuLevel) -> Int? { levels.firstIndex { $0 === level } }

    private func openChild(of parent: MenuLevel, at index: Int, rows: [MenuRow], content: MenuLevel.Content, selectFirst first: Bool) {
        guard let parentPosition = levelIndex(parent) else { return }
        // Already open for this row.
        if levels.count > parentPosition + 1, levels[parentPosition + 1].parentIndex == index {
            if first, case .rows = levels[parentPosition + 1].content { selectFirst(in: levels[parentPosition + 1]) }
            return
        }
        closeChildren(after: parentPosition)
        closePopover()
        parent.list.selectedIndex = index
        let child = MenuLevel(rows: rows)
        child.list.delegate = self
        child.content = content
        child.parentIndex = index
        let rowRect = screenRect(of: index, in: parent)
        child.anchorTop = rowRect.maxY
        let window = makeChildWindow(for: child)
        child.window = window
        levels.append(child)
        place(child)
        // A delayed hover must never put a floating panel on the desktop without its visible parent.
        if let parentWindow = parent.window ?? host?.rootWindow, parentWindow.isVisible {
            parentWindow.addChildWindow(window, ordered: .above)
            window.orderFront(nil)
        }
        if first, case .rows = content { selectFirst(in: child) }
    }

    private func makeChildWindow(for level: MenuLevel) -> MenuChildPanel {
        let window = MenuChildPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        window.isFloatingPanel = true
        // After isFloatingPanel, which resets both (see `PanelController.buildPanel`).
        window.level = windowLevel
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let effect = menuEffectView()
        effect.layer?.cornerRadius = 5
        window.contentView = effect
        switch level.content {
        case .rows:
            effect.addSubview(level.scroll)
        case .generator(let model):
            let hosting = NSHostingView(rootView: GeneratorView(model: model))
            hosting.frame = effect.bounds
            hosting.autoresizingMask = [.width, .height]
            effect.addSubview(hosting)
        }
        return window
    }

    private func place(_ level: MenuLevel) {
        guard let window = level.window, let parentPosition = levelIndex(level), parentPosition > 0 else { return }
        let parent = levels[parentPosition - 1]
        let parentFrame = (parent.window ?? host?.rootWindow)?.frame ?? .zero
        let screen = host?.rootWindow.screen ?? NSScreen.main
        let area = MenuGeometry.confinement(visibleFrame: screen?.visibleFrame ?? .zero)
        let inset = MenuGeometry.submenuInset
        var size: CGSize
        switch level.content {
        case .rows:
            let width = MenuGeometry.width(widestRow: MenuListView.preferredWidth(of: level.rows), minimum: 50, screenWidth: screen?.frame.width ?? 1440)
            size = CGSize(width: width, height: level.list.contentHeight + 2 * inset)
        case .generator:
            size = CGSize(width: 412, height: 300)
        }
        let frame = MenuGeometry.childFrame(parent: parentFrame, rowTop: level.anchorTop, size: size, in: area)
        window.setFrame(frame, display: true)
        if case .rows = level.content {
            level.scroll.frame = NSRect(x: 0, y: inset, width: frame.width, height: frame.height - 2 * inset)
            level.list.setFrameSize(NSSize(width: frame.width, height: level.list.contentHeight))
        }
    }

    private func screenRect(of index: Int, in level: MenuLevel) -> NSRect {
        let local = level.list.rect(of: index)
        let inWindow = level.list.convert(local, to: nil)
        let window = level.window ?? host?.rootWindow
        return window?.convertToScreen(inWindow) ?? .zero
    }

    func closeChildren(after position: Int) {
        pendingOpen?.cancel()
        while levels.count > position + 1 {
            let level = levels.removeLast()
            if let window = level.window {
                window.parent?.removeChildWindow(window)
                window.orderOut(nil)
            }
        }
        if levels.count == 1 || position < 0 {
            // Parent row stays selected after its child closes.
        }
    }

    func closeAll() {
        cancelPending()
        closePopover()
        closeChildren(after: 0)
    }

    private func cancelPending() {
        pendingOpen?.cancel()
        pendingOpen = nil
        pendingOpenRow = nil
        pendingSelect?.cancel()
        pendingSelect = nil
    }

    // MARK: Details popover

    private func showDetails(for id: UUID, in level: MenuLevel, at index: Int) {
        guard let entry = session.entry(id) else { return }
        guard let position = levelIndex(level) else { return }
        closeChildren(after: position)
        closePopover()
        level.list.selectedIndex = index
        let model = DetailsModel(
            entry: entry,
            session: session,
            done: { [weak self] in self?.host?.menuHide() },
            fill: hasDefaultAction(entry) ? { [weak self] in self?.performAction(for: id) } : nil
        )
        let controller = NSHostingController(rootView: DetailsView(model: model))
        controller.sizingOptions = [.preferredContentSize]
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .applicationDefined
        popover.animates = !popoverShownThisSession
        popover.delegate = self
        popoverShownThisSession = true
        self.popover = popover
        details = model
        detailsLevel = level
        detailsIndex = index
        popover.show(relativeTo: level.list.rect(of: index), of: level.list, preferredEdge: .maxX)
        // Behind the content, inside the popover's frame view, so the arrow takes the same fill.
        if let frameView = controller.view.window?.contentView?.superview {
            let backdrop = BackdropView(color: MenuPalette.backdrop)
            backdrop.frame = frameView.bounds
            frameView.addSubview(backdrop, positioned: .below, relativeTo: nil)
        }
    }

    func closePopover() {
        popover?.delegate = nil
        popover?.close()
        popover = nil
        details = nil
        detailsLevel = nil
        detailsIndex = nil
    }

    /// The window of the popover, so the panel does not hide when it becomes key.
    var popoverWindow: NSWindow? { popover?.contentViewController?.view.window }
    var auxiliaryWindows: [NSWindow] { levels.compactMap(\.window) + [popoverWindow].compactMap { $0 } }

    // MARK: Pointer

    func menuList(_ list: MenuListView, pointerMovedTo index: Int?) {
        guard let level = levels.first(where: { $0.list === list }), let position = levelIndex(level) else { return }
        guard let index else { return }
        if level.list.selectedIndex == index {
            // Back on the selected row: a selection change still waiting for the aim delay is no longer wanted.
            pendingSelect?.cancel()
            pendingSelect = nil
            // The keyboard or a fresh showing may have selected it without opening it. What is open stays open, and a
            // pending open keeps its timer; otherwise the row opens after the usual hover delay.
            if isOpen(level, position: position, index: index) || opensSoon(level, index) { return }
            hoverSelect(level, index)
            return
        }
        // NSMenu-style aim: heading for the open child delays the change of selection.
        if levels.count > position + 1, isAimingAtChild(of: level, position: position) {
            pendingSelect?.cancel()
            let item = DispatchWorkItem { [weak self, weak level] in
                guard let self, let level else { return }
                self.hoverSelect(level, index)
            }
            pendingSelect = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: item)
            return
        }
        pendingSelect?.cancel()
        hoverSelect(level, index)
    }

    /// The row's submenu, generator or details are on screen.
    private func isOpen(_ level: MenuLevel, position: Int, index: Int) -> Bool {
        if levels.count > position + 1, levels[position + 1].parentIndex == index { return true }
        return popoverIsOpen && detailsLevel === level && detailsIndex == index
    }

    private func opensSoon(_ level: MenuLevel, _ index: Int) -> Bool {
        guard let pendingOpen, !pendingOpen.isCancelled, let row = pendingOpenRow else { return false }
        return row.level == ObjectIdentifier(level) && row.index == index
    }

    private func isAimingAtChild(of level: MenuLevel, position: Int) -> Bool {
        let now = NSEvent.mouseLocation
        defer { lastPointerScreen = now }
        guard let last = lastPointerScreen, let childWindow = levels[position + 1].window else { return false }
        let dx = now.x - last.x
        let dy = now.y - last.y
        let childIsRight = childWindow.frame.minX >= (level.window ?? host?.rootWindow)?.frame.midX ?? 0
        let towards = childIsRight ? dx : -dx
        return towards > 0 && abs(dx) >= 0.25 * abs(dy)
    }

    private func hoverSelect(_ level: MenuLevel, _ index: Int) {
        guard let position = levelIndex(level) else { return }
        cancelPending()
        if levels.count > position + 1 || popoverIsOpen {
            closeChildren(after: position)
            closePopover()
        }
        level.list.selectedIndex = index
        let row = level.rows[index]
        let delay: TimeInterval
        switch row.kind {
        case .submenu, .generator: delay = 0.2
        case .entry: delay = popoverShownThisSession ? 0 : 0.7
        default: return
        }
        let item = DispatchWorkItem { [weak self, weak level] in
            guard let self else { return }
            self.pendingOpen = nil
            self.pendingOpenRow = nil
            guard let level, level.list.selectedIndex == index, level.rows.indices.contains(index) else { return }
            switch level.rows[index].kind {
            case .submenu: self.open(level, index, selectFirst: false)
            case .generator: self.open(level, index, selectFirst: false)
            case .entry: self.open(level, index, selectFirst: false)
            default: break
            }
        }
        pendingOpen = item
        pendingOpenRow = (ObjectIdentifier(level), index)
        if delay == 0 { item.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item) }
    }

    func menuList(_ list: MenuListView, pressed index: Int) {
        guard let level = levels.first(where: { $0.list === list }) else { return }
        cancelPending()
        level.list.selectedIndex = index
    }

    func menuList(_ list: MenuListView, released index: Int?) {
        guard let index, let level = levels.first(where: { $0.list === list }), level.list.selectedIndex == index else { return }
        _ = activate(level, index, viaKeyboard: false)
    }

    func menuListPointerExited(_ list: MenuListView) {
        // Leaving every window clears the selection unless a child is open.
        guard let level = levels.first(where: { $0.list === list }), let position = levelIndex(level) else { return }
        if levels.count == position + 1, !popoverIsOpen, pendingOpen == nil {
            let mouse = NSEvent.mouseLocation
            let inside = levels.contains { $0.window?.frame.contains(mouse) ?? false } || (host?.rootWindow.frame.contains(mouse) ?? false)
            if !inside { level.list.selectedIndex = nil }
        }
    }

    // MARK: Selection queries

    /// The entry the keyboard shortcuts act on: the one in the open popover, else the selected row.
    var currentEntryID: UUID? {
        if popoverIsOpen, let id = details?.entryID { return id }
        return deepest.selectedRow?.entryID
    }

    #if DEBUG
    /// Screenshot hook: acts on the details that are open.
    func debugDetails(_ configure: (DetailsModel) -> Void) {
        if let details { configure(details) }
    }
    #endif

    /// The popover's window (debug status: screenshots capture this window alone, never the screen behind it).
    var popoverWindowNumber: Int? { popoverIsOpen ? popover?.contentViewController?.view.window?.windowNumber : nil }

    /// Label of the focused details field (debug status and tests).
    var focusedFieldLabel: String? {
        guard popoverIsOpen, let details else { return nil }
        return details.focusedLabel
    }

    var selectedTitle: String? {
        if popoverIsOpen, let title = details?.title { return title }
        return deepest.selectedRow?.title
    }

    // MARK: Debug navigation

    #if DEBUG
    /// Moves the pointer onto the row titled `title` in the deepest level, through the same path a real mouse move takes.
    func debugHover(_ title: String) {
        let level = deepest
        guard let index = level.rows.firstIndex(where: { $0.title == title && $0.isSelectable }) else { return }
        menuList(level.list, pointerMovedTo: index)
    }

    /// Opens a path of row titles ("Logins/GitHub") the way the keyboard would.
    func debugOpen(path: [String]) {
        for title in path {
            let level = deepest
            guard let index = level.rows.firstIndex(where: { $0.title == title && $0.isSelectable }) else { return }
            level.list.selectedIndex = index
            if !open(level, index, selectFirst: false) { return }
        }
    }
    #endif
}

// MARK: Shared window pieces

let menuWindowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)

@MainActor
func menuEffectView() -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .menu
    view.blendingMode = .behindWindow
    view.state = .active
    view.wantsLayer = true
    view.layer?.masksToBounds = true
    view.applyMenuBackdrop()
    return view
}
