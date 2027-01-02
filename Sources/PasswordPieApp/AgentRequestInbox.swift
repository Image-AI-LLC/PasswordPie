#if PP_DIRECT
import Combine
import Foundation
import PasswordPieAgent
import PasswordPieCore
import UserNotifications

/// How PasswordPie alerts the owner when an AI agent requests access on this Mac.
/// Pending requests always appear in the menu bar badge; this controls additional alerts.
enum AgentRequestNotificationMode: String, CaseIterable, Equatable, Sendable {
    case menuBarOnly
    case systemNotification
    case popUpWindow

    static let defaultMode: Self = .systemNotification
    static let defaultsKey = "agentRequestNotificationMode"

    var title: String {
        switch self {
        case .menuBarOnly: return "Menu Bar Only"
        case .systemNotification: return "System Notification"
        case .popUpWindow: return "Pop Up Window"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let raw = defaults.string(forKey: defaultsKey),
              let mode = Self(rawValue: raw) else { return defaultMode }
        return mode
    }
}

/// Privacy-preserving macOS notification payload. Never carries secret titles, amounts, addresses, commands or notes.
struct AgentNotificationPayload: Equatable, Sendable {
    let identifier: String
    let title: String
    let subtitle: String
    let body: String
    let requestID: UUID?

    static let liveIdentifier = "passwordpie.agent.live"
    static let categoryIdentifier = "passwordpie.agent.review"
    static let reviewActionIdentifier = "passwordpie.agent.action.review"
    static let requestIDUserInfoKey = "requestID"
}

enum AgentNotificationAuthorization: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
}

@MainActor
protocol AgentNotificationDelivering: AnyObject {
    var onReview: ((UUID?) -> Void)? { get set }
    func authorizationStatus() async -> AgentNotificationAuthorization
    func requestAuthorization() async -> AgentNotificationAuthorization
    func deliver(_ payload: AgentNotificationPayload)
    func removeDelivered(identifier: String)
}

/// Wraps `UNUserNotificationCenter` safely so headless test binaries without a `.app` bundle never crash.
@MainActor
final class SystemAgentNotificationCenter: NSObject, AgentNotificationDelivering, UNUserNotificationCenterDelegate {
    var onReview: ((UUID?) -> Void)?
    private let available: Bool
    private var configured = false

    override init() {
        self.available = Bundle.main.bundleURL.pathExtension == "app"
        super.init()
    }

    private func center() -> UNUserNotificationCenter? {
        guard available else { return nil }
        let center = UNUserNotificationCenter.current()
        if !configured {
            configured = true
            center.delegate = self
            let review = UNNotificationAction(
                identifier: AgentNotificationPayload.reviewActionIdentifier,
                title: "Review",
                options: [.foreground]
            )
            let category = UNNotificationCategory(
                identifier: AgentNotificationPayload.categoryIdentifier,
                actions: [review],
                intentIdentifiers: [],
                options: []
            )
            center.setNotificationCategories([category])
        }
        return center
    }

    func authorizationStatus() async -> AgentNotificationAuthorization {
        guard let center = center() else { return .notDetermined }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    func requestAuthorization() async -> AgentNotificationAuthorization {
        guard let center = center() else { return .notDetermined }
        let current = await authorizationStatus()
        if current != .notDetermined { return current }
        let granted = (try? await center.requestAuthorization(options: [.alert])) ?? false
        return granted ? .authorized : .denied
    }

    func deliver(_ payload: AgentNotificationPayload) {
        guard let center = center() else { return }
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.subtitle = payload.subtitle
        content.body = payload.body
        content.sound = nil
        content.categoryIdentifier = AgentNotificationPayload.categoryIdentifier
        content.interruptionLevel = .active
        if let id = payload.requestID {
            content.userInfo = [AgentNotificationPayload.requestIDUserInfoKey: id.uuidString]
        }
        let request = UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
        center.add(request)
    }

    func removeDelivered(identifier: String) {
        guard let center = center() else { return }
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let rawID = response.notification.request.content.userInfo[AgentNotificationPayload.requestIDUserInfoKey] as? String
        let requestID = rawID.flatMap(UUID.init(uuidString:))
        if action == UNNotificationDefaultActionIdentifier || action == AgentNotificationPayload.reviewActionIdentifier {
            Task { @MainActor [weak self] in
                self?.onReview?(requestID)
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }
}

/// Coordinates all live local agent approval requests (secrets and crypto wallets), unlock-waiting state, queue
/// selection, authentication focus locking, and privacy-strict system notifications.
@MainActor
final class AgentRequestInbox: ObservableObject {
    enum PendingKind {
        case secret(AgentApprovalModel)
        case wallet(WalletSignApprovalModel)
    }

    struct PendingItem: Identifiable {
        let id: UUID
        let kind: PendingKind
        let createdAt: Date
        let deadline: Date
        let agentName: String
        let trustedAgentName: String
        let summary: String
        let isWallet: Bool
    }

    struct UnlockWaitingState: Equatable {
        let requestCount: Int
        let trustedAgentNames: [String]
        let deadline: Date
    }

    @Published private(set) var items: [PendingItem] = []
    @Published var selectedID: UUID?
    @Published private(set) var unlockWaiting: UnlockWaitingState?
    @Published private(set) var expiredNotice: String?
    @Published private(set) var otherMacRequestsCount: Int = 0
    @Published private(set) var waitingSavesCount: Int = 0
    @Published var panelVisible: Bool = false
    @Published private(set) var notificationAuthorization: AgentNotificationAuthorization = .notDetermined
    @Published private(set) var externalAuthenticatingIDs: Set<UUID> = []

    /// Requests the user collapsed back to the menu bar in Pop Up Window mode; they won't re-popup automatically.
    private(set) var collapsedIDs: Set<UUID> = []
    private var unlockNotificationCollapsed = false
    private let clock: () -> Date
    let notifications: AgentNotificationDelivering
    var modeProvider: () -> AgentRequestNotificationMode

    /// Called when an item arrives and Pop Up Window mode should present the floating panel (non-activating).
    var onAutoPopUp: (() -> Void)?
    /// Called when the user clicks a system notification (or Review action) to open the review panel.
    var onOpenPanel: (() -> Void)?
    /// Called whenever live count, async count, or visibility changes so the menu bar badge & Quick Access sync.
    var onBadgeChanged: (() -> Void)?

    init(
        notifications: AgentNotificationDelivering? = nil,
        mode: @escaping () -> AgentRequestNotificationMode = { .defaultMode },
        clock: @escaping () -> Date = Date.init
    ) {
        self.notifications = notifications ?? SystemAgentNotificationCenter()
        self.modeProvider = mode
        self.clock = clock
        self.notifications.onReview = { [weak self] requestID in
            self?.openFromNotification(requestID: requestID)
        }
    }

    var mode: AgentRequestNotificationMode { modeProvider() }

    /// Live count shown on the red menu bar badge. Async items (other Macs / Decide Later) are never included here.
    var liveCount: Int {
        if !items.isEmpty { return items.count }
        return unlockWaiting?.requestCount ?? 0
    }

    /// Async-only items (shown as a quiet monochrome dot when liveCount == 0, and as a footer inside the panel).
    var asyncCount: Int { otherMacRequestsCount + waitingSavesCount }

    var selectedItem: PendingItem? {
        guard let selectedID else { return nil }
        return items.first { $0.id == selectedID }
    }

    /// True while Touch ID (secret or wallet) or wallet master password verification is active; pauses collapse and tab switches.
    var isAuthenticating: Bool {
        if !externalAuthenticatingIDs.isEmpty { return true }
        return items.contains { item in
            switch item.kind {
            case .secret(let model): return model.confirming
            case .wallet(let model): return model.busy
            }
        }
    }

    func setExternalAuthenticating(_ id: UUID, active: Bool) {
        if active {
            externalAuthenticatingIDs.insert(id)
        } else {
            externalAuthenticatingIDs.remove(id)
        }
    }

    /// Clears stale notices and closes the panel when the vault locks.
    func clearForVaultLock() {
        for item in items { clearWalletPassword(in: item) }
        expiredNotice = nil
        panelVisible = false
        notifications.removeDelivered(identifier: AgentNotificationPayload.liveIdentifier)
        onBadgeChanged?()
    }

    var hasActiveContent: Bool {
        !items.isEmpty || unlockWaiting != nil || expiredNotice != nil
    }

    // MARK: Enqueue & Remove

    func enqueueSecret(_ model: AgentApprovalModel, deadline: Date? = nil) {
        let now = clock()
        let end = deadline ?? now.addingTimeInterval(AgentConstants.approvalSeconds)
        let summary = Self.secretSummary(model)
        let trusted = model.prompt.isVerified ? Self.trustedFallbackName(model.prompt.agent) : "Local agent"
        let item = PendingItem(
            id: model.id,
            kind: .secret(model),
            createdAt: now,
            deadline: end,
            agentName: model.prompt.agent,
            trustedAgentName: trusted,
            summary: summary,
            isWallet: false
        )
        enqueue(item)
    }

    func enqueueWallet(_ model: WalletSignApprovalModel, deadline: Date? = nil) {
        let now = clock()
        let end = deadline ?? now.addingTimeInterval(AgentConstants.approvalSeconds)
        let agentName = WalletSignApprovalModel.singleLine(model.prompt.caller.agentName)
        let trusted = model.verified ? Self.trustedFallbackName(agentName) : "Local agent"
        let summary = Self.walletSummary(model)
        let item = PendingItem(
            id: model.prompt.id,
            kind: .wallet(model),
            createdAt: now,
            deadline: end,
            agentName: agentName,
            trustedAgentName: trusted,
            summary: summary,
            isWallet: true
        )
        enqueue(item)
    }

    private func enqueue(_ item: PendingItem) {
        items.removeAll { $0.id == item.id }
        items.append(item)
        // Preserve an active expiration notice until the user explicitly dismisses it so a newly arrived request
        // never silently jumps under the user's cursor.
        let holdingExpiredNotice = panelVisible && expiredNotice != nil
        if !holdingExpiredNotice {
            expiredNotice = nil
            // Select earliest-expiring item if nothing is currently selected; never steal selection from an active review.
            if selectedID == nil || !items.contains(where: { $0.id == selectedID }) {
                selectedID = earliestExpiringID()
            }
        }
        onBadgeChanged?()
        dispatchAlertForNewItem(id: item.id)
    }

    /// Removes an item when answered, denied, cancelled, or expired.
    func remove(_ id: UUID, expired: Bool = false) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: index)
        collapsedIDs.remove(id)
        clearWalletPassword(in: removed)

        if selectedID == id {
            if expired && panelVisible {
                // Never silently pivot the user onto another request when the one they were reading expired.
                selectedID = nil
                expiredNotice = "This request has expired."
            } else {
                selectedID = earliestExpiringID()
                if selectedID == nil && expiredNotice == nil {
                    panelVisible = false
                }
            }
        } else if items.isEmpty && unlockWaiting == nil && expiredNotice == nil {
            panelVisible = false
        }

        syncDeliveredNotifications()
        onBadgeChanged?()
    }

    func updateUnlockWaiting(_ waiting: [AgentWaiting]) {
        let hadWaiting = unlockWaiting != nil
        if waiting.isEmpty {
            unlockWaiting = nil
            unlockNotificationCollapsed = false
            if items.isEmpty && expiredNotice == nil {
                panelVisible = false
            }
            syncDeliveredNotifications()
            onBadgeChanged?()
            return
        }
        let now = clock()
        let fallback = now.addingTimeInterval(Double(AgentConstants.defaultWaitSeconds))
        let sorted = waiting.sorted { lhs, rhs in
            let lDate = lhs.deadline ?? fallback
            let rDate = rhs.deadline ?? fallback
            if lDate != rDate { return lDate < rDate }
            return lhs.agent < rhs.agent
        }
        let earliest = sorted.compactMap(\.deadline).min() ?? fallback
        var trustedNames: [String] = []
        for entry in sorted {
            let name = entry.isVerified ? Self.trustedFallbackName(entry.agent) : "Local agent"
            if !trustedNames.contains(name) { trustedNames.append(name) }
        }
        unlockWaiting = UnlockWaitingState(
            requestCount: waiting.count,
            trustedAgentNames: trustedNames,
            deadline: earliest
        )
        onBadgeChanged?()
        if !hadWaiting && items.isEmpty {
            switch mode {
            case .menuBarOnly:
                break
            case .systemNotification:
                syncDeliveredNotifications()
            case .popUpWindow:
                if !unlockNotificationCollapsed {
                    panelVisible = true
                    onAutoPopUp?()
                }
            }
        } else if items.isEmpty {
            syncDeliveredNotifications()
        }
    }

    func updateAsyncCounts(otherMacs: Int, waitingSaves: Int) {
        guard otherMacRequestsCount != otherMacs || waitingSavesCount != waitingSaves else { return }
        otherMacRequestsCount = otherMacs
        waitingSavesCount = waitingSaves
        onBadgeChanged?()
    }

    // MARK: Navigation & Collapse (never denies)

    func select(_ id: UUID) {
        guard !isAuthenticating else { return }
        guard items.contains(where: { $0.id == id }) else { return }
        if let current = selectedItem, current.id != id {
            clearWalletPassword(in: current)
        }
        expiredNotice = nil
        selectedID = id
    }

    func openFromBadge() {
        expiredNotice = nil
        if selectedID == nil || !items.contains(where: { $0.id == selectedID }) {
            selectedID = earliestExpiringID()
        }
        panelVisible = true
        onOpenPanel?()
        onBadgeChanged?()
    }

    func openFromNotification(requestID: UUID?) {
        guard !isAuthenticating else { return }
        if let requestID {
            if items.contains(where: { $0.id == requestID }) {
                expiredNotice = nil
                if let current = selectedItem, current.id != requestID {
                    clearWalletPassword(in: current)
                }
                selectedID = requestID
            } else {
                // Stale notification: show explicit expiration notice; never silently swap to a different request.
                if let current = selectedItem { clearWalletPassword(in: current) }
                selectedID = nil
                expiredNotice = "This request has expired."
            }
        } else if !items.isEmpty {
            expiredNotice = nil
            if selectedID == nil || !items.contains(where: { $0.id == selectedID }) {
                selectedID = earliestExpiringID()
            }
        } else if unlockWaiting != nil {
            expiredNotice = nil
            selectedID = nil
        } else {
            selectedID = nil
            expiredNotice = "This request has expired."
        }
        panelVisible = true
        onOpenPanel?()
        onBadgeChanged?()
    }

    /// Collapses the review panel back to the menu bar badge without denying any pending request.
    func collapse() {
        guard !isAuthenticating else { return }
        for item in items {
            collapsedIDs.insert(item.id)
            clearWalletPassword(in: item)
        }
        if unlockWaiting != nil { unlockNotificationCollapsed = true }
        expiredNotice = nil
        panelVisible = false
        onBadgeChanged?()
    }

    func dismissExpiredNotice() {
        expiredNotice = nil
        if items.isEmpty && unlockWaiting == nil {
            panelVisible = false
        } else if selectedID == nil {
            selectedID = earliestExpiringID()
        }
        onBadgeChanged?()
    }

    // MARK: Notification Permissions & Dispatch

    func refreshNotificationAuthorization() async {
        notificationAuthorization = await notifications.authorizationStatus()
    }

    func requestNotificationAuthorizationIfNeeded() async {
        notificationAuthorization = await notifications.requestAuthorization()
    }

    func shouldAutoPopUp(for id: UUID) -> Bool {
        mode == .popUpWindow && !collapsedIDs.contains(id)
    }

    private func dispatchAlertForNewItem(id: UUID) {
        switch mode {
        case .menuBarOnly:
            notifications.removeDelivered(identifier: AgentNotificationPayload.liveIdentifier)
        case .systemNotification:
            if notificationAuthorization == .notDetermined {
                Task { await requestNotificationAuthorizationIfNeeded() }
            }
            if let payload = Self.notificationPayload(items: items, unlockWaiting: unlockWaiting) {
                notifications.deliver(payload)
            }
        case .popUpWindow:
            notifications.removeDelivered(identifier: AgentNotificationPayload.liveIdentifier)
            if shouldAutoPopUp(for: id) {
                panelVisible = true
                onAutoPopUp?()
            }
        }
    }

    private func syncDeliveredNotifications() {
        guard mode == .systemNotification else {
            notifications.removeDelivered(identifier: AgentNotificationPayload.liveIdentifier)
            return
        }
        if let payload = Self.notificationPayload(items: items, unlockWaiting: unlockWaiting) {
            notifications.deliver(payload)
        } else {
            notifications.removeDelivered(identifier: AgentNotificationPayload.liveIdentifier)
        }
    }

    /// Privacy-strict notification payload: never includes secret names, values, amounts, addresses, commands, or notes.
    static func notificationPayload(
        items: [PendingItem],
        unlockWaiting: UnlockWaitingState?
    ) -> AgentNotificationPayload? {
        if items.count == 1, let item = items.first {
            if item.isWallet {
                return AgentNotificationPayload(
                    identifier: AgentNotificationPayload.liveIdentifier,
                    title: "Wallet signature requested",
                    subtitle: item.trustedAgentName,
                    body: "Review the transaction before signing.",
                    requestID: item.id
                )
            }
            if case .secret(let model) = item.kind, model.isDomainRateLimit {
                return AgentNotificationPayload(
                    identifier: AgentNotificationPayload.liveIdentifier,
                    title: "Repeated account requests paused",
                    subtitle: item.trustedAgentName,
                    body: "Review this agent\u{2019}s requests in PasswordPie.",
                    requestID: item.id
                )
            }
            return AgentNotificationPayload(
                identifier: AgentNotificationPayload.liveIdentifier,
                title: "Secret access requested",
                subtitle: item.trustedAgentName,
                body: "Review this request in PasswordPie.",
                requestID: item.id
            )
        }
        if items.count >= 2 {
            let uniqueNames = items.reduce(into: [String]()) { result, item in
                if !result.contains(item.trustedAgentName) { result.append(item.trustedAgentName) }
            }
            let subtitle: String
            switch uniqueNames.count {
            case 0: subtitle = "Local agents"
            case 1: subtitle = uniqueNames[0]
            case 2: subtitle = "\(uniqueNames[0]) and \(uniqueNames[1])"
            default: subtitle = "\(uniqueNames[0]) and \(uniqueNames.count - 1) others"
            }
            return AgentNotificationPayload(
                identifier: AgentNotificationPayload.liveIdentifier,
                title: "\(items.count) requests waiting",
                subtitle: subtitle,
                body: "Review pending requests in PasswordPie.",
                requestID: nil
            )
        }
        if let unlockWaiting {
            let subtitle = unlockWaiting.trustedAgentNames.first ?? "Local agent"
            return AgentNotificationPayload(
                identifier: AgentNotificationPayload.liveIdentifier,
                title: "Unlock to review a request",
                subtitle: subtitle,
                body: "A local agent is waiting for access.",
                requestID: nil
            )
        }
        return nil
    }

    // MARK: Formatting Helpers

    static func countdownString(until deadline: Date, now: Date = Date()) -> String {
        let remaining = max(0, Int(ceil(deadline.timeIntervalSince(now))))
        let minutes = remaining / 60
        let seconds = remaining % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    static func isUrgentCountdown(until deadline: Date, now: Date = Date()) -> Bool {
        let remaining = deadline.timeIntervalSince(now)
        return remaining > 0 && remaining <= 15
    }

    /// Formats a 42-char EVM address into 4-character uppercase/checksummed groups on 2 lines for fast verification.
    static func groupedAddressLines(_ address: String) -> [String] {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 20 else { return [trimmed] }
        let prefix = trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") ? String(trimmed.prefix(2)) : ""
        let body = String(trimmed.dropFirst(prefix.count))
        var groups: [String] = []
        var idx = body.startIndex
        if !prefix.isEmpty, body.count >= 4 {
            let firstEnd = body.index(idx, offsetBy: 4)
            groups.append(prefix + String(body[idx..<firstEnd]))
            idx = firstEnd
        } else if !prefix.isEmpty {
            groups.append(prefix + body)
            idx = body.endIndex
        }
        while idx < body.endIndex {
            let next = body.index(idx, offsetBy: 4, limitedBy: body.endIndex) ?? body.endIndex
            groups.append(String(body[idx..<next]))
            idx = next
        }
        if groups.count <= 5 { return [groups.joined(separator: " ")] }
        let mid = (groups.count + 1) / 2
        return [
            groups[..<mid].joined(separator: " "),
            groups[mid...].joined(separator: " ")
        ]
    }

    static func shortAddress(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 12 else { return trimmed }
        return "\(trimmed.prefix(6))\u{2026}\(trimmed.suffix(4))"
    }

    private func earliestExpiringID() -> UUID? {
        items.min(by: { $0.deadline < $1.deadline })?.id
    }

    private func clearWalletPassword(in item: PendingItem) {
        if case .wallet(let model) = item.kind {
            model.password = ""
        }
    }

    private static func secretSummary(_ model: AgentApprovalModel) -> String {
        if model.isDomainRateLimit {
            if let info = model.prompt.rateLimit {
                return "Paused \u{00B7} \(info.requestCount) requests"
            }
            return "Repeated requests paused"
        }
        if model.isLogin, let site = model.prompt.site, !site.isEmpty {
            return "Sign in \u{00B7} \(site)"
        }
        if model.picksOneAccount, let site = model.prompt.site, !site.isEmpty {
            return "Choose account \u{00B7} \(site)"
        }
        if model.prompt.rows.count == 1, let first = model.prompt.rows.first {
            return first.title
        }
        if model.prompt.rows.count > 1 {
            let firstTitle = model.prompt.rows.first?.title ?? "Secrets"
            return "\(firstTitle) +\(model.prompt.rows.count - 1)"
        }
        return "Secret access"
    }

    private static func walletSummary(_ model: WalletSignApprovalModel) -> String {
        let chainName = model.prompt.request.chainID.map(WalletChain.name) ?? "EVM"
        return "\(model.amount) \u{00B7} \(chainName)"
    }

    private static func trustedFallbackName(_ rawName: String) -> String {
        let cleaned = WalletSignApprovalModel.singleLine(rawName).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned.lowercased() == "unknown" || cleaned.lowercased() == "an agent" {
            return "Local agent"
        }
        return cleaned
    }
}
#endif
