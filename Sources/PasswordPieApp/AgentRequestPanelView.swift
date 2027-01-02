#if PP_DIRECT
import AppKit
import Combine
import PasswordPieAgent
import PasswordPieCore
import SwiftUI

/// How the unified review panel is currently presented.
enum AgentReviewPresentation: Equatable {
    /// Hung flush beneath the menu bar badge (square top corners, 12pt rounded bottom).
    case anchored
    /// Auto-shown non-activating floating card at top-right of the screen (all 4 corners 12pt rounded).
    case floatingPopUp
}

/// Non-activating NSPanel that never steals keyboard focus when appearing, collapses on Escape (never denies),
/// and can still accept keyboard input once the user clicks into the Wallet Master Password field.
final class AgentReviewNSPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        // Sit above normal and pinned windows while keeping Premium Paywall (.modalPanel) and Touch ID in front.
        level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue - 1)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Manages the single reusable review panel (anchored under the menu bar badge, or floating at top-right in
/// Pop Up Window mode). Click-outside and Escape collapse the panel back to the menu bar without denying.
@MainActor
final class AgentRequestPanelController: NSObject, NSWindowDelegate {
    private let inbox: AgentRequestInbox
    private let statusItemRect: () -> NSRect?
    private let onUnlockRequested: () -> Void
    private let onOpenOtherMacs: () -> Void

    private var panel: AgentReviewNSPanel?
    private var host: NSHostingController<AgentRequestPanelRootView>?
    private var presentation: AgentReviewPresentation = .anchored
    private var pinnedTopY: CGFloat?
    private var adjustingFrame = false
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []

    init(
        inbox: AgentRequestInbox,
        statusItemRect: @escaping () -> NSRect?,
        onUnlockRequested: @escaping () -> Void,
        onOpenOtherMacs: @escaping () -> Void
    ) {
        self.inbox = inbox
        self.statusItemRect = statusItemRect
        self.onUnlockRequested = onUnlockRequested
        self.onOpenOtherMacs = onOpenOtherMacs
        super.init()

        inbox.$panelVisible
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                if !visible { self?.hidePanelWindow() }
            }
            .store(in: &cancellables)

        inbox.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.repositionIfVisible()
            }
            .store(in: &cancellables)
    }

    deinit {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
    }

    var isVisible: Bool { panel?.isVisible == true }

    func showAnchored() {
        presentation = .anchored
        present(activateApp: true)
    }

    func showFloatingPopUp() {
        // Never teleport an already-open anchored or authenticating panel when a second request arrives.
        if isVisible && (presentation == .anchored || inbox.isAuthenticating) {
            repositionIfVisible()
            return
        }
        presentation = .floatingPopUp
        // Never activate or steal focus when popping up automatically!
        present(activateApp: false)
    }

    func toggleAnchored() {
        if isVisible {
            collapse()
        } else {
            inbox.openFromBadge()
        }
    }

    func collapse() {
        guard !inbox.isAuthenticating else { return }
        // Hide the window BEFORE updating inbox state so `onBadgeChanged` sees `isVisible == false`.
        hidePanelWindow()
        inbox.collapse()
    }

    private func present(activateApp: Bool) {
        guard inbox.hasActiveContent else {
            hidePanelWindow()
            return
        }
        let rootView = AgentRequestPanelRootView(
            inbox: inbox,
            presentation: presentation,
            onUnlock: { [weak self] in
                self?.collapse()
                self?.onUnlockRequested()
            },
            onOpenAsync: { [weak self] in
                self?.collapse()
                self?.onOpenOtherMacs()
            },
            onClose: { [weak self] in self?.collapse() }
        )
        let panel: AgentReviewNSPanel
        if let existing = self.panel, let host = self.host {
            host.rootView = rootView
            panel = existing
        } else {
            let hosting = NSHostingController(rootView: rootView)
            hosting.sizingOptions = [.preferredContentSize]
            let created = AgentReviewNSPanel(contentRect: .zero)
            created.contentViewController = hosting
            created.delegate = self
            created.onEscape = { [weak self] in self?.collapse() }
            self.host = hosting
            self.panel = created
            panel = created
        }

        layout(panel: panel)
        installMonitors()

        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            // Non-activating presentation: visible above windows, zero keyboard focus theft.
            panel.orderFrontRegardless()
        }
    }

    private func repositionIfVisible() {
        guard let panel, panel.isVisible else { return }
        guard inbox.hasActiveContent else {
            hidePanelWindow()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            self.layout(panel: panel)
        }
    }

    private func layout(panel: AgentReviewNSPanel) {
        panel.contentView?.layoutSubtreeIfNeeded()
        let fitting = host?.view.fittingSize ?? NSSize(width: 440, height: 360)
        let width = max(fitting.width, 380)
        let screen = targetScreen()
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height = min(max(fitting.height, 140), max(240, visible.height - 24))
        let frame = Self.panelFrame(
            size: NSSize(width: width, height: height),
            presentation: presentation,
            statusItemRect: statusItemRect(),
            visibleFrame: visible
        )
        pinnedTopY = frame.maxY
        adjustingFrame = true
        panel.setFrame(frame, display: true)
        adjustingFrame = false
    }

    func windowDidResize(_ notification: Notification) {
        guard !adjustingFrame, let panel, panel.isVisible, let topY = pinnedTopY else { return }
        let visible = targetScreen()?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var frame = panel.frame
        let clampedHeight = min(frame.height, max(240, visible.height - 24))
        let y = max(visible.minY + 8, (topY - clampedHeight).rounded())
        let x = min(max(frame.origin.x, visible.minX + 8), visible.maxX - frame.width - 8)
        frame = NSRect(x: x.rounded(), y: y, width: frame.width, height: clampedHeight)
        if frame != panel.frame {
            adjustingFrame = true
            panel.setFrame(frame, display: true)
            adjustingFrame = false
        }
    }

    static func panelFrame(
        size: NSSize,
        presentation: AgentReviewPresentation,
        statusItemRect: NSRect?,
        visibleFrame: NSRect
    ) -> NSRect {
        switch presentation {
        case .anchored:
            if let anchor = statusItemRect {
                // Align panel right edge comfortably near the menu bar badge, clamped inside visible screen bounds.
                let idealX = anchor.maxX - size.width + 18
                let x = min(max(idealX, visibleFrame.minX + 8), visibleFrame.maxX - size.width - 8)
                let y = anchor.minY - size.height
                return NSRect(x: x.rounded(), y: max(visibleFrame.minY + 8, y.rounded()), width: size.width, height: size.height)
            }
            let x = visibleFrame.maxX - size.width - 16
            let y = visibleFrame.maxY - size.height
            return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        case .floatingPopUp:
            let x = visibleFrame.maxX - size.width - 16
            let y = visibleFrame.maxY - size.height - 10
            return NSRect(x: x.rounded(), y: max(visibleFrame.minY + 8, y.rounded()), width: size.width, height: size.height)
        }
    }

    private func targetScreen() -> NSScreen? {
        if let anchor = statusItemRect() {
            let center = NSPoint(x: anchor.midX, y: anchor.midY)
            if let match = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                return match
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func hidePanelWindow() {
        removeMonitors()
        pinnedTopY = nil
        panel?.orderOut(nil)
    }

    private func installMonitors() {
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isVisible, !self.inbox.isAuthenticating else { return }
                    let mouse = NSEvent.mouseLocation
                    if let frame = self.panel?.frame, frame.contains(mouse) { return }
                    if let anchor = self.statusItemRect(), anchor.contains(mouse) { return }
                    self.collapse()
                }
            }
        }
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, self.isVisible, !self.inbox.isAuthenticating else { return event }
                guard let clickedWindow = event.window else { return event }
                if clickedWindow === self.panel { return event }
                if clickedWindow.level.rawValue >= NSWindow.Level.popUpMenu.rawValue { return event }
                let mouse = NSEvent.mouseLocation
                if let anchor = self.statusItemRect(), anchor.contains(mouse) { return event }
                self.collapse()
                return event
            }
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }
}

// MARK: - Unified SwiftUI Panel (r02 Design)

struct AgentRequestPanelRootView: View {
    @ObservedObject var inbox: AgentRequestInbox
    let presentation: AgentReviewPresentation
    let onUnlock: () -> Void
    let onOpenAsync: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var dark: Bool { colorScheme == .dark }

    private var panelWidth: CGFloat {
        if inbox.items.count == 1, inbox.items.first?.isWallet == true { return 460 }
        if inbox.items.isEmpty, inbox.unlockWaiting != nil { return 380 }
        return 440
    }

    private var shape: UnevenRoundedRectangle {
        let top: CGFloat = presentation == .anchored ? 0 : 12
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: 12,
            bottomTrailingRadius: 12,
            topTrailingRadius: top
        )
    }

    private var needsLiveClock: Bool {
        inbox.panelVisible && (!inbox.items.isEmpty || inbox.unlockWaiting != nil)
    }

    var body: some View {
        Group {
            if needsLiveClock {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    panelContent(now: context.date)
                }
            } else {
                panelContent(now: Date())
            }
        }
    }

    private func panelContent(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let expired = inbox.expiredNotice {
                expiredBanner(expired)
            } else if !inbox.items.isEmpty {
                if inbox.items.count >= 2 {
                    queueSection(now: now)
                    divider
                }
                if let active = inbox.selectedItem ?? inbox.items.first {
                    activeCard(active, showStandaloneHeader: inbox.items.count == 1, now: now)
                }
            } else if let waiting = inbox.unlockWaiting {
                lockedCard(waiting, now: now)
            }

            if inbox.asyncCount > 0 && inbox.expiredNotice == nil && !inbox.items.isEmpty {
                divider
                asyncFooter
            }
        }
        .frame(width: panelWidth, alignment: .leading)
        .background(Palette.windowSurface(dark: dark), in: shape)
        .overlay(
            shape.strokeBorder(
                dark ? Color(hex: 0xFFF6E7, opacity: 0.14) : Color(hex: 0x302A24, opacity: 0.13),
                lineWidth: 1
            )
        )
        .clipShape(shape)
    }

    private var divider: some View {
        Rectangle()
            .fill(dark ? Color(hex: 0xFFF6E7, opacity: 0.10) : Color(hex: 0x302A24, opacity: 0.10))
            .frame(height: 1)
    }

    // MARK: Multi-request queue (only when >= 2 live requests)

    private func queueSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PasswordPieMark(size: 18)
                Text("Agent Requests")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.secondaryText(dark: dark))
                Spacer()
                Text("\(inbox.items.count) waiting")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.secondaryText(dark: dark))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule().fill(dark ? Color(hex: 0xFFF6E7, opacity: 0.08) : Color(hex: 0x302A24, opacity: 0.07))
                    )
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            let listContent = VStack(spacing: 2) {
                ForEach(inbox.items) { item in
                    queueRow(item, selected: item.id == inbox.selectedID, now: now)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)

            if inbox.items.count > 3 {
                ScrollView(.vertical) { listContent }
                    .frame(maxHeight: 112)
            } else {
                listContent
            }
        }
    }

    private func queueRow(_ item: AgentRequestInbox.PendingItem, selected: Bool, now: Date) -> some View {
        Button {
            inbox.select(item.id)
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(selected ? Palette.focus(dark: dark) : Color.clear)
                    .frame(width: 3, height: 18)
                Image(systemName: item.isWallet ? "wallet.bifold" : "key")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(selected ? Palette.focus(dark: dark) : Palette.secondaryText(dark: dark))
                    .frame(width: 15)
                Text(item.agentName)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(Palette.text(dark: dark))
                    .lineLimit(1)
                Text(item.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText(dark: dark))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(AgentRequestInbox.countdownString(until: item.deadline, now: now))
                    .font(.system(size: 11.5, weight: AgentRequestInbox.isUrgentCountdown(until: item.deadline, now: now) ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(AgentRequestInbox.isUrgentCountdown(until: item.deadline, now: now) ? Palette.text(dark: dark) : Palette.secondaryText(dark: dark))
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? (dark ? Color(hex: 0x3B332C) : Color(hex: 0xF2E5D2)) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(inbox.isAuthenticating)
        .accessibilityIdentifier("agents.inbox.queue.\(item.id.uuidString)")
    }

    @ViewBuilder
    private func activeCard(_ item: AgentRequestInbox.PendingItem, showStandaloneHeader: Bool, now: Date) -> some View {
        switch item.kind {
        case .secret(let model):
            AgentSecretReviewCard(
                model: model,
                deadline: item.deadline,
                now: now,
                showStandaloneHeader: showStandaloneHeader
            )
            .id(item.id)
        case .wallet(let model):
            AgentWalletReviewCard(
                model: model,
                deadline: item.deadline,
                now: now,
                showStandaloneHeader: showStandaloneHeader
            )
            .id(item.id)
        }
    }

    // MARK: Vault Locked State

    private func lockedCard(_ waiting: AgentRequestInbox.UnlockWaitingState, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Agent Request")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.secondaryText(dark: dark))
                Spacer()
                CountdownLabel(deadline: waiting.deadline, now: now)
            }

            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(dark ? Color(hex: 0x3A312A) : Color(hex: 0xF3E6D4))
                        .frame(width: 48, height: 48)
                    Image(systemName: "lock")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Palette.focus(dark: dark))
                }
                Text("Unlock to review")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.text(dark: dark))
                Text("A local agent is waiting for access.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText(dark: dark))
                Button("Unlock\u{2026}", action: onUnlock)
                    .buttonStyle(FormPrimaryButtonStyle())
                    .padding(.top, 4)
                    .accessibilityIdentifier("agents.inbox.unlock")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .padding(18)
    }

    // MARK: Expired Notice

    private func expiredBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                PasswordPieMark(size: 22)
                Text("Agent Request")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text(dark: dark))
                Spacer()
            }
            HStack(spacing: 10) {
                Image(systemName: "clock")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.secondaryText(dark: dark))
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.text(dark: dark))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card(dark: dark), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.text(dark: dark).opacity(0.11), lineWidth: 0.8))

            HStack {
                Spacer()
                if !inbox.items.isEmpty {
                    Button("View Waiting (\(inbox.items.count))") {
                        inbox.dismissExpiredNotice()
                    }
                    .buttonStyle(FormPrimaryButtonStyle())
                } else {
                    Button("Close") {
                        inbox.dismissExpiredNotice()
                        onClose()
                    }
                    .buttonStyle(FormQuietButtonStyle())
                }
            }
        }
        .padding(18)
    }

    // MARK: Async Footer

    private var asyncFooter: some View {
        let label: String = {
            if inbox.otherMacRequestsCount > 0 && inbox.waitingSavesCount > 0 {
                return "Other Macs & saves \u{00B7} \(inbox.asyncCount) pending"
            } else if inbox.otherMacRequestsCount > 0 {
                return "Other Macs \u{00B7} \(inbox.otherMacRequestsCount) pending"
            } else {
                return "Saved secrets \u{00B7} \(inbox.waitingSavesCount) pending"
            }
        }()
        return HStack {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.secondaryText(dark: dark))
            Spacer()
            Button {
                onOpenAsync()
            } label: {
                HStack(spacing: 3) {
                    Text("Review")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.accentText(dark: dark))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agents.inbox.reviewAsync")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }
}

// MARK: - Countdown Label

private struct CountdownLabel: View {
    let deadline: Date
    let now: Date
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let urgent = AgentRequestInbox.isUrgentCountdown(until: deadline, now: now)
        HStack(spacing: 4) {
            Image(systemName: "clock")
                .font(.system(size: 11))
            Text(AgentRequestInbox.countdownString(until: deadline, now: now))
                .font(.system(size: 12, weight: urgent ? .semibold : .regular, design: .monospaced))
        }
        .foregroundStyle(urgent ? Palette.text(dark: dark) : Palette.secondaryText(dark: dark))
    }
}

// MARK: - Secret Request Review Card (r02 Panel 03 & Panel 07)

struct AgentSecretReviewCard: View {
    @ObservedObject var model: AgentApprovalModel
    let deadline: Date
    let now: Date
    let showStandaloneHeader: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var detailsExpanded = false

    private var dark: Bool { colorScheme == .dark }
    private var ink: Color { Palette.text(dark: dark) }
    private var secondary: Color { Palette.secondaryText(dark: dark) }
    private var risk: Color { Palette.error(dark: dark) }

    private var isVerifiedAgent: Bool { model.prompt.isVerified }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow
            evidenceCard

            if let note = model.prompt.pageNote {
                warningStrip(note)
            }
            if model.prompt.raw {
                warningStrip(AgentApprovalModel.rawWarning)
            }
            if let note = model.note {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.isCheck {
                Text(AgentApprovalModel.checkNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.isCommandSave {
                commandSaveCard
            }

            if let reason = model.prompt.reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Agent note")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(secondary)
                    Text("\u{201C}\(WalletSignApprovalModel.singleLine(reason))\u{201D}")
                        .font(.system(size: 12))
                        .foregroundStyle(ink)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Rectangle()
                .fill(ink.opacity(0.09))
                .frame(height: 0.7)

            detailsDisclosure

            if model.notConfirmed {
                Text("Not confirmed. Nothing was allowed.")
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
            }

            actionBar

            if let why = model.lastingUnavailable {
                Text("No standing permission for this one: \(why)")
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let scope = model.lastingScope {
                Text(scope)
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agents.lastingScope")
            }
        }
        .padding(18)
        .foregroundStyle(ink)
    }

    private var commandSaveCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let cmd = model.prompt.command {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Command")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(secondary)
                    Text(verbatim: cmd)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let prog = model.programRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Program")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(secondary)
                    Text(verbatim: abbreviated(prog))
                        .font(.system(size: 11.5, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let folder = model.prompt.folder {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Folder")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(secondary)
                    Text(verbatim: abbreviated(folder))
                        .font(.system(size: 11.5, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card(dark: dark), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ink.opacity(0.11), lineWidth: 0.8))
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            if showStandaloneHeader {
                PasswordPieMark(size: 24)
            }
            Text(model.title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if isVerifiedAgent {
                Text(Image(systemName: "checkmark.shield"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.focus(dark: dark))
                    .help(model.prompt.signature)
            }
            Spacer(minLength: 4)
            if showStandaloneHeader {
                CountdownLabel(deadline: deadline, now: now)
            }
        }
    }

    private var evidenceCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isDomainRateLimit, let info = model.prompt.rateLimit {
                rateLimitContent(info)
            } else if model.picksOneAccount {
                siteAccountPickerContent
            } else if model.prompt.rows.count == 1 && !model.isLogin, let row = model.prompt.rows.first {
                singleSecretContent(row)
            } else {
                multiSecretContent
            }

            if !model.prompt.raw && !model.isSave && !model.isCheck && !model.isLogin && !model.isDomainRateLimit {
                Rectangle()
                    .fill(ink.opacity(0.09))
                    .frame(height: 0.7)
                    .padding(.horizontal, 12)
                HStack(spacing: 6) {
                    Image(systemName: "lock")
                        .font(.system(size: 10.5))
                        .foregroundStyle(secondary)
                    Text("The agent won\u{2019}t see the secret value.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card(dark: dark), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ink.opacity(0.11), lineWidth: 0.8))
    }

    private func rateLimitContent(_ info: AgentDomainRateLimitInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.focus(dark: dark))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(info.requestCount) website account requests in \(info.windowSeconds)s")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                    Text(model.agentLine)
                        .font(.system(size: 11.5))
                        .foregroundStyle(secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Paused request")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(secondary)
                    Text(verbatim: info.currentDomain)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if !info.recentDomains.isEmpty {
                    Text("Recent domains: \(info.recentDomains.joined(separator: ", "))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Rectangle()
                .fill(ink.opacity(0.09))
                .frame(height: 0.7)

            Text("PasswordPie paused this request to prevent account scanning. Allow resumes this request and grants up to \(info.nextAllowance) more domain lookups; Deny blocks further requests.")
                .font(.system(size: 11.5))
                .foregroundStyle(secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
    }

    private var siteAccountPickerContent: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Choose an account for \(model.prompt.site ?? "this website"):")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(secondary)
                ForEach(model.groups) { group in
                    let selected = model.tick(of: group) == .all
                    let firstRow = model.prompt.rows[group.rows[0]]
                    let fields = group.rows.map { model.prompt.rows[$0].field }.joined(separator: ", ")
                    Button {
                        model.toggle(group: group)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? Palette.accentText(dark: dark) : secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(group.title).font(.system(size: 13, weight: .medium)).foregroundStyle(ink)
                                    if !group.folder.isEmpty {
                                        Text("(\(group.folder))").font(.system(size: 11)).foregroundStyle(secondary)
                                    }
                                    if let database = group.database {
                                        Text("in \(database)").font(.system(size: 11)).foregroundStyle(secondary)
                                    }
                                }
                                let who = firstRow.username.flatMap { $0.isEmpty ? nil : $0 + " \u{00B7} " } ?? ""
                                Text("\(who)\(fields)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(secondary)
                                if group.rows.contains(where: { model.prompt.rows[$0].tooShortToMask }) {
                                    Text("Shorter than 6 characters: not hidden in command output.")
                                        .font(.system(size: 11))
                                        .foregroundStyle(risk)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .frame(maxHeight: 190)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func singleSecretContent(_ row: AgentApprovalRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "key")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(secondary)
                Text(row.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if !row.folder.isEmpty {
                    Text("(\(row.folder))")
                        .font(.system(size: 11))
                        .foregroundStyle(secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(ink.opacity(dark ? 0.09 : 0.06))
                        )
                }
                if let database = row.database {
                    Text("in \(database)")
                        .font(.system(size: 11))
                        .foregroundStyle(secondary)
                }
            }
            Text(deliverySummary(row))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(secondary)
                .lineLimit(2)
                .padding(.leading, 18)
            if let note = row.note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 18)
            }
            if row.tooShortToMask {
                Text("Shorter than 6 characters: not hidden in command output.")
                    .font(.system(size: 11))
                    .foregroundStyle(risk)
                    .padding(.leading, 18)
            }
        }
        .padding(12)
    }

    private var multiSecretContent: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(model.prompt.rows.enumerated()), id: \.offset) { index, row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if model.isLogin {
                            Image(systemName: model.ticked.contains(index) ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(model.ticked.contains(index) ? Palette.accentText(dark: dark) : secondary)
                                .onTapGesture { model.toggle(index) }
                        } else {
                            Toggle("", isOn: Binding(get: { model.ticked.contains(index) }, set: { _ in model.toggle(index) }))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(row.title).font(.system(size: 13, weight: .medium))
                                if !row.folder.isEmpty {
                                    Text("(\(row.folder))").font(.system(size: 11)).foregroundStyle(secondary)
                                }
                                if let database = row.database {
                                    Text("in \(database)").font(.system(size: 11)).foregroundStyle(secondary)
                                }
                            }
                            Text(model.rowLine(row)).font(.system(size: 11)).foregroundStyle(secondary)
                            if let note = row.note {
                                Text(note).font(.system(size: 11)).foregroundStyle(secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if row.tooShortToMask {
                                Text("Shorter than 6 characters: not hidden in command output.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(risk)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .frame(maxHeight: 190)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func deliverySummary(_ row: AgentApprovalRow) -> String {
        let projectName = URL(fileURLWithPath: model.prompt.project).lastPathComponent
        switch row.delivery {
        case .env:
            if let name = row.name, !name.isEmpty {
                return "\(projectName) \u{00B7} $\(name)"
            }
        case .file:
            if let name = row.name, !name.isEmpty {
                return "\(projectName) \u{00B7} file in $\(name)"
            }
        default:
            break
        }
        return "\(row.field) \u{00B7} \(model.deliveryText(row))"
    }

    private var detailsDisclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { detailsExpanded.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Image(systemName: detailsExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(secondary)
                            .frame(width: 10)
                        Text("Request details")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ink)
                        Spacer()
                    }
                    if !detailsExpanded {
                        Text(collapsedDetailsSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.leading, 15)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if detailsExpanded {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    if model.isLogin || model.isDomainRateLimit || model.picksOneAccount {
                        if let site = model.prompt.site, !site.isEmpty { detailRow("Site", site) }
                        if let page = model.prompt.page { detailRow("Page", page) }
                        if let browser = model.prompt.browser { detailRow("Browser", browser) }
                    }
                    if let cmd = model.prompt.command { detailRow("Command", cmd, mono: true, lineLimit: model.commandLineLimit) }
                    if let prog = model.programRow { detailRow("Program", abbreviated(prog), mono: true, lineLimit: 2) }
                    if let folder = model.prompt.folder { detailRow("Folder", abbreviated(folder), mono: true) }
                    if !model.isLogin { detailRow("Project", abbreviated(model.prompt.project), mono: true) }
                    detailRow("Agent", model.agentLine)
                    if let via = model.prompt.via { detailRow("Via", via) }
                }
                .padding(.leading, 15)
            }
        }
    }

    private var collapsedDetailsSummary: String {
        var parts: [String] = []
        if let cmd = model.prompt.command, !cmd.isEmpty { parts.append(cmd) }
        if !model.isLogin { parts.append(abbreviated(model.prompt.project)) }
        else if let site = model.prompt.site { parts.append(site) }
        parts.append(model.prompt.signature)
        return parts.joined(separator: " \u{00B7} ")
    }

    private func detailRow(_ label: String, _ value: String, mono: Bool = false, lineLimit: Int? = 3) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(secondary)
            Text(value)
                .font(.system(size: 11.5, design: mono ? .monospaced : .default))
                .foregroundStyle(ink)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func warningStrip(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(risk)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(risk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(risk.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(risk.opacity(0.28), lineWidth: 0.8))
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            Button(model.denyTitle) { model.deny() }
                .buttonStyle(FormQuietButtonStyle())
                .disabled(model.confirming)
                .accessibilityIdentifier("agents.inbox.deny")

            Spacer()

            if model.offersLater {
                Button("Decide Later") { model.later() }
                    .buttonStyle(FormQuietButtonStyle())
                    .disabled(model.confirming)
            }

            if model.offersLasting {
                Menu {
                    ForEach(model.lengths, id: \.self) { choice in
                        Button(model.lengthTitle(choice)) { model.allow(for: choice) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("Allow for\u{2026}")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(secondary)
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Palette.card(dark: dark), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border(dark: dark), lineWidth: 0.8))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!model.canAllowLasting)
                .help(model.lastingHelp)
                .accessibilityIdentifier("agents.inbox.allowFor")
            }

            Button {
                model.allow()
            } label: {
                HStack(spacing: 6) {
                    Text(Image(systemName: "touchid"))
                        .font(.system(size: 14, weight: .medium))
                    Text(model.confirming ? "Confirming\u{2026}" : model.allowTitle)
                }
                .foregroundStyle(Palette.onAccent)
                .padding(.horizontal, 4)
            }
            .buttonStyle(FormPrimaryButtonStyle())
            .disabled(!model.canAllow)
            .help("Confirm with Touch ID or your login password")
            .accessibilityIdentifier("agents.inbox.allowOnce")
        }
    }

    private func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: - Crypto Payment Review Card (r02 Panel 04 & Panel 05)

struct AgentWalletReviewCard: View {
    @ObservedObject var model: WalletSignApprovalModel
    let deadline: Date
    let now: Date
    let showStandaloneHeader: Bool

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var passwordFocused: Bool
    @State private var detailsExpanded = false

    private var dark: Bool { colorScheme == .dark }
    private var ink: Color { Palette.text(dark: dark) }
    private var secondary: Color { Palette.secondaryText(dark: dark) }
    private var risk: Color { Palette.error(dark: dark) }

    private var headerTitle: String {
        let caller = WalletSignApprovalModel.singleLine(model.prompt.caller.agentName)
        switch model.prompt.request.action {
        case .nativeTransfer, .erc20Transfer:
            return "\(caller) requests a transfer"
        case .erc20Approve:
            return "Approve token spending?"
        case .unverifiedApprove:
            return "Approve unverified spending?"
        case .contractCall:
            return model.title
        case .eip712TypedData:
            return "Sign typed data?"
        }
    }

    private var shortChainName: String {
        guard let id = model.prompt.request.chainID else { return "No chain" }
        return WalletChain.name(id)
    }

    private var heroAmount: String {
        if model.prompt.request.action == .erc20Approve,
           let raw = model.prompt.request.amount,
           raw.count >= 50,
           let symbol = model.prompt.request.token?.symbol {
            return "Unlimited \(symbol)"
        }
        return model.amount
    }

    private var isUnverifiedSpender: Bool {
        if case .walletPassword(let risks) = model.prompt.decision {
            return risks.contains {
                switch $0 {
                case .unverifiedApprove, .unpricedToken, .contractCall: return true
                default: return false
                }
            }
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow
            transactionCard

            if model.touchID {
                dailyLimitBlock
            } else {
                riskWarningBanner
                walletPasswordField
            }

            detailsDisclosure
            actionBar
        }
        .padding(18)
        .foregroundStyle(ink)
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 10) {
            if showStandaloneHeader {
                PasswordPieMark(size: 26)
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    if model.verified {
                        Text(Image(systemName: "checkmark.shield"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(secondary)
                    }
                    Text(callerSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let notice = model.reconfirmationNotice {
                    Text(notice)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(risk)
                }
            }
            Spacer(minLength: 6)
            if showStandaloneHeader {
                CountdownLabel(deadline: deadline, now: now)
                    .padding(.top, 2)
            }
        }
    }

    private var callerSubtitle: String {
        let caller = model.prompt.caller
        let sig = WalletSignApprovalModel.singleLine(caller.signatureText)
        let project = WalletSignApprovalModel.singleLine(caller.project)
        if !model.touchID {
            let name = WalletSignApprovalModel.singleLine(caller.agentName)
            return "\(name) \u{00B7} \(sig) \u{00B7} \(project)"
        }
        return "Decoded on this Mac \u{00B7} \(sig)"
    }

    private var transactionCard: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .firstTextBaseline) {
                    Text(heroAmount)
                        .font(.system(size: 21, weight: .semibold))
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text(shortChainName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(dark ? Color(hex: 0xFFF6E7, opacity: 0.08) : Color(hex: 0xF3EAE0))
                        )
                }

                Rectangle()
                    .fill(ink.opacity(0.09))
                    .frame(height: 0.7)

                VStack(alignment: .leading, spacing: 9) {
                    if let recipient = model.prompt.request.recipient {
                        let label = (model.prompt.request.action == .erc20Approve || model.prompt.request.action == .unverifiedApprove) ? "Spender" : "To"
                        HStack(alignment: .top, spacing: 12) {
                            Text(label)
                                .font(.system(size: 11.5))
                                .foregroundStyle(secondary)
                                .frame(width: 58, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(AgentRequestInbox.groupedAddressLines(recipient), id: \.self) { line in
                                    Text(verbatim: line)
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                            }
                            Spacer(minLength: 4)
                            if isUnverifiedSpender {
                                Text("Unverified")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(risk)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(risk.opacity(0.11)))
                            }
                        }
                    }

                    if let contract = model.prompt.request.contract,
                       model.prompt.request.action != .erc20Transfer || model.prompt.request.token == nil {
                        let contractLabel = model.prompt.request.token.map { "\($0.symbol) contract" } ?? "Contract"
                        HStack(alignment: .top, spacing: 12) {
                            Text(contractLabel)
                                .font(.system(size: 11.5))
                                .foregroundStyle(secondary)
                                .frame(width: 58, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(AgentRequestInbox.groupedAddressLines(contract), id: \.self) { line in
                                    Text(verbatim: line)
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }

                    if let rawArg = model.prompt.request.rawApprovalArgument {
                        securityFieldBlock("Raw uint256 argument", rawArg)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("From")
                            .font(.system(size: 11.5))
                            .foregroundStyle(secondary)
                            .frame(width: 58, alignment: .leading)
                        HStack(spacing: 5) {
                            Text(WalletSignApprovalModel.singleLine(model.prompt.item.title))
                                .font(.system(size: 12.5, weight: .medium))
                            Text("\u{00B7}")
                                .foregroundStyle(secondary)
                            Text(AgentRequestInbox.shortAddress(model.prompt.wallet.address))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(secondary)
                        }
                    }

                    if let tx = model.prompt.request.transaction {
                        if model.prompt.request.action != .nativeTransfer && model.prompt.request.nativeValueWei != "0" {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text("Native value")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(secondary)
                                    .frame(width: 58, alignment: .leading)
                                Text(model.nativeValue)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(risk)
                            }
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("Max fee")
                                .font(.system(size: 11.5))
                                .foregroundStyle(secondary)
                                .frame(width: 58, alignment: .leading)
                            HStack(spacing: 5) {
                                Text(model.fee)
                                    .font(.system(size: 12, design: .monospaced))
                                if CryptoWalletPolicy.hasUnboundedL1DataFee(chainID: model.prompt.request.chainID) {
                                    Text("(+ L1 data)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(secondary)
                                }
                            }
                        }
                        if model.prompt.request.action == .contractCall {
                            securityFieldBlock("Call data \u{00B7} \(tx.calldata.count) bytes", "0x" + tx.calldata.ethereumHex)
                        }
                        forEachAccessList(tx.accessList)
                    }

                    if let typed = model.prompt.request.typedData {
                        securityFieldBlock("Domain", typed.domain)
                        securityFieldBlock("Primary type", typed.primaryType)
                        securityFieldBlock("Message", typed.message)
                        securityFieldBlock("Type definition", typed.encodedType)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.visible)
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.card(dark: dark), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ink.opacity(0.11), lineWidth: 0.8))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func securityFieldBlock(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(secondary)
            Text(verbatim: value)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func forEachAccessList(_ list: [EthereumTransaction.Access]) -> some View {
        if !list.isEmpty {
            ForEach(Array(list.enumerated()), id: \.offset) { _, entry in
                securityFieldBlock(
                    "Access list \u{00B7} address and storage keys",
                    ([entry.address] + entry.storageKeys).joined(separator: "\n")
                )
            }
        }
    }

    @ViewBuilder
    private var dailyLimitBlock: some View {
        let limit = Double(max(model.prompt.wallet.dailyLimitMicros, 1))
        let existing = Double(model.prompt.signedToday ?? 0)
        let current = Double(CryptoWalletPolicy.quote(model.prompt.request) ?? 0)
        let existingFrac = min(max(existing / limit, 0), 1)
        let addedFrac = min(max(current / limit, 0), max(0, 1 - existingFrac))

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Today after signing")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(dailyTotalSummary)
                    .font(.system(size: 12, design: .monospaced))
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(ink.opacity(0.10))
                    HStack(spacing: 0) {
                        if existingFrac > 0 {
                            Rectangle()
                                .fill(dark ? Color(hex: 0x7A6D60) : Color(hex: 0xC4B39F))
                                .frame(width: geo.size.width * existingFrac)
                        }
                        if addedFrac > 0 {
                            Rectangle()
                                .fill(Palette.brandAccent)
                                .frame(width: geo.size.width * addedFrac)
                        }
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 5)

            if let breakdown = dailyBreakdownLine {
                Text(breakdown)
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
            }
            Text("Counts when signed, even if not broadcast.")
                .font(.system(size: 11))
                .foregroundStyle(secondary)
        }
    }

    private static func formatDollars(_ micros: UInt64) -> String {
        let base = CryptoWallet.dollars(micros)
        guard let dot = base.firstIndex(of: ".") else { return base }
        let fracCount = base.distance(from: base.index(after: dot), to: base.endIndex)
        return fracCount == 1 ? base + "0" : base
    }

    private var dailyTotalSummary: String {
        guard let today = model.prompt.signedToday, let amount = CryptoWalletPolicy.quote(model.prompt.request) else {
            return model.dailyMath ?? "Daily total unavailable"
        }
        let (total, overflow) = today.addingReportingOverflow(amount)
        let after = overflow ? "over \(Self.formatDollars(.max))" : Self.formatDollars(total)
        return "\(after) of \(Self.formatDollars(model.prompt.wallet.dailyLimitMicros))"
    }

    private var dailyBreakdownLine: String? {
        guard let today = model.prompt.signedToday, let amount = CryptoWalletPolicy.quote(model.prompt.request) else {
            return nil
        }
        return "\(Self.formatDollars(today)) used + \(Self.formatDollars(amount)) this transfer"
    }

    private var riskWarningBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 13))
                .foregroundStyle(risk)
            VStack(alignment: .leading, spacing: 3) {
                Text("Wallet Master Password required")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(risk)
                ForEach(Array(model.warnings.enumerated()), id: \.offset) { _, reason in
                    Text(reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(risk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let math = model.dailyMath {
                    Text(math)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(risk.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(risk.opacity(0.28), lineWidth: 0.8))
    }

    private var walletPasswordField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("Wallet Master Password")
                    .font(.system(size: 12.5, weight: .medium))
                Text("(not your database password)")
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "lock")
                    .font(.system(size: 12))
                    .foregroundStyle(secondary)
                SecureField("", text: $model.password)
                    .textFieldStyle(.plain)
                    .disabled(model.busy)
                    .focused($passwordFocused)
                    .onSubmit { model.sign() }
                    .accessibilityLabel("Wallet Master Password")
            }
            .padding(.horizontal, 10)
            .modifier(FormBox(focused: passwordFocused))
            if let error = model.error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(risk)
            }
        }
        .onChange(of: model.error) { _, error in
            if error != nil { passwordFocused = true }
        }
    }

    private var detailsDisclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { detailsExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: detailsExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(secondary)
                        .frame(width: 10)
                    Text("Transaction details")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ink)
                    Spacer(minLength: 6)
                    if !detailsExpanded {
                        Text(collapsedTxSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if detailsExpanded {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let tx = model.prompt.request.transaction {
                            txDetail("Nonce", String(tx.nonce))
                            txDetail("Gas limit", String(tx.gasLimit))
                            txDetail(tx.isDynamic ? "Max fee per gas" : "Gas price", "\(tx.feePerGas) wei")
                            if let tip = tx.maxPriorityFeePerGas { txDetail("Max priority fee", "\(tip) wei") }
                            txDetail("Native value", model.nativeValue)
                        }
                        if let contract = model.prompt.request.contract {
                            txDetail("Contract", contract)
                        }
                        if let typed = model.prompt.request.typedData {
                            txDetail("Domain", typed.domain)
                            txDetail("Message", typed.message)
                        }
                        if let via = model.prompt.via {
                            txDetail("Via", WalletSignApprovalModel.singleLine(via))
                        }
                        if let note = model.note, !note.isEmpty {
                            txDetail("Agent note (unverified)", "\u{201C}\(note)\u{201D}")
                        }
                        txDetail("Project", WalletSignApprovalModel.singleLine(model.prompt.caller.project))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 15)
                }
                .frame(maxHeight: 150)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var collapsedTxSummary: String {
        if let contract = model.prompt.request.contract {
            return "Gas limit, nonce, contract \(AgentRequestInbox.shortAddress(contract))"
        }
        return "Gas limit, nonce, project"
    }

    private func txDetail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(secondary)
            Text(verbatim: value)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionBar: some View {
        HStack {
            Button("Deny") { model.deny() }
                .buttonStyle(FormQuietButtonStyle())
                .disabled(model.busy)
                .accessibilityIdentifier("agents.inbox.walletDeny")
            Spacer()
            Button {
                model.sign()
            } label: {
                HStack(spacing: 6) {
                    if model.touchID {
                        Text(Image(systemName: "touchid"))
                            .font(.system(size: 14, weight: .medium))
                    }
                    Text(model.busy ? "Checking\u{2026}" : "Sign Once")
                }
                .foregroundStyle(Palette.onAccent)
                .padding(.horizontal, 6)
            }
            .buttonStyle(FormPrimaryButtonStyle())
            .disabled(!model.canSign)
            .accessibilityIdentifier("agents.inbox.signOnce")
        }
    }
}

// MARK: - Preferences > Agents > Notifications (r02 Panel 01)

struct AgentNotificationSettingsRow: View {
    @ObservedObject var access: AgentAccess
    @ObservedObject var inbox: AgentRequestInbox
    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agent requests")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.text(dark: dark))
                    Text("Pending requests always appear in the menu bar.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                }
                Spacer(minLength: 12)
                PaneMenu(title: "Agent requests", value: access.notificationMode.title) {
                    Picker(
                        "Agent requests",
                        selection: Binding(
                            get: { access.notificationMode },
                            set: { access.setNotificationMode($0) }
                        )
                    ) {
                        ForEach(AgentRequestNotificationMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.inline)
                }
                .accessibilityIdentifier("agents.notificationMode")
            }

            if access.notificationMode == .systemNotification && inbox.notificationAuthorization == .denied {
                HStack(spacing: 8) {
                    Image(systemName: "bell.slash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                    Text("Notifications are disabled in System Settings.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.secondaryText(dark: dark))
                    Spacer(minLength: 8)
                    Button("Open Settings\u{2026}") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.accentText(dark: dark))
                    .accessibilityIdentifier("agents.openNotificationSettings")
                }
                .padding(.top, 2)
            }
        }
    }
}
#endif
