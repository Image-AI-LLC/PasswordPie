#if PP_DIRECT
import AppKit
import PasswordPieAgent
import SwiftUI

/// The dialog for a request from another Mac (docs/WAITING_REQUESTS.md, "On the owner's Mac"): what the window on that
/// Mac showed, the Mac, the time, what will run and what this is for, with Reject, Allow Once and Allow for 7 or 30 days.
/// Opened only by Review… in Preferences > Agents: no dialog opens by itself.
@MainActor
final class AgentRequestDialogModel: ObservableObject {
    let row: AgentAccess.RequestRow
    /// The review as the dialog opened.
    private let opened: AgentRequestReview
    /// The review now: Premium bought from this dialog's Premium window frees 7 and 30 days at once.
    var review: AgentRequestReview {
        var now = opened
        if now.lastingNote == AgentRequestReview.premiumHereNote, hasPremium() { now.lastingNote = nil }
        return now
    }
    /// Why the last answer did not work, in plain words. Nil while there is nothing to say.
    @Published private(set) var problem: String?
    /// An answer is being written (or Touch ID is up): no second one.
    @Published private(set) var working = false
    private let approve: (AgentRequestLength) async -> String?
    private let rejectAction: () async -> String?
    private let hasPremium: () -> Bool
    private let showPremium: () -> Void
    /// Takes the dialog away. Set by whoever puts it on screen.
    var close: () -> Void = {}

    /// `approve` and `reject` return nil when done, else a sentence to show.
    init(
        row: AgentAccess.RequestRow, review: AgentRequestReview, approve: @escaping (AgentRequestLength) async -> String?,
        reject: @escaping () async -> String?, hasPremium: @escaping () -> Bool, showPremium: @escaping () -> Void
    ) {
        self.row = row
        opened = review
        self.approve = approve
        rejectAction = reject
        self.hasPremium = hasPremium
        self.showPremium = showPremium
    }

    /// The app's: the review from this Mac's copy, the answers through `access` (Allow asks for Touch ID there), and
    /// the Premium window.
    convenience init(row: AgentAccess.RequestRow, access: AgentAccess) {
        self.init(
            row: row, review: access.review(row),
            approve: { [weak access] length in await access?.approveRequest(row, length: length) ?? "PasswordPie could not save the database. Nothing was approved." },
            reject: { [weak access] in
                guard let access else { return "PasswordPie could not write the database." }
                await access.rejectRequest(row)
                return access.requestsProblem
            },
            hasPremium: { [weak access] in access?.grants.hasPremium() ?? false },
            showPremium: { AppDelegate.shared?.showPaywall() }
        )
    }

    /// An item it asks for is missing here: only Reject.
    var itemMissing: Bool { review.rows == nil }

    static let itemMissingLine = "A secret it asks for is not in this Mac's copy of the database, or is no longer shared with agents."

    /// "Allow Once", "Allow for 7 days".
    static func title(_ length: AgentRequestLength) -> String {
        length == .once ? "Allow Once" : "Allow for \(length.label)"
    }

    /// 7 or 30 days, where the only thing missing is Premium on this Mac: choosing it opens the Premium window.
    func opensPremiumWindow(_ length: AgentRequestLength) -> Bool {
        length.needsPremium && review.lengths.contains(length) && !hasPremium() && row.record.ask.longGrants && row.record.ask.premium
    }

    /// The button can be pressed. A length the caller may not hold, or that would not count on the Mac that asked, is
    /// grey; one that needs Premium here only opens the Premium window.
    func canChoose(_ length: AgentRequestLength) -> Bool {
        !working && !itemMissing && (review.choosable.contains(length) || opensPremiumWindow(length))
    }

    /// Allow: without Premium here, 7 and 30 days open the Premium window and approve nothing. Otherwise Touch ID (in
    /// `approve`), one write, and the dialog closes; or it says why not and stays.
    func allow(_ length: AgentRequestLength) {
        guard canChoose(length) else { return }
        if opensPremiumWindow(length) {
            showPremium()
            return
        }
        working = true
        problem = nil
        Task { @MainActor in
            let why = await approve(length)
            working = false
            if let why { problem = why } else { close() }
        }
    }

    /// Reject: no Touch ID, as Deny needs none. Closes once written.
    func reject() {
        guard !working else { return }
        working = true
        problem = nil
        Task { @MainActor in
            let why = await rejectAction()
            working = false
            if let why { problem = why } else { close() }
        }
    }
}

/// One dialog per request: Review… on a request whose dialog is open brings that one forward.
@MainActor
final class AgentRequestDialogs {
    static let shared = AgentRequestDialogs()
    private var open: [String: (window: NSWindow, model: AgentRequestDialogModel, observer: NSObjectProtocol)] = [:]

    func show(_ row: AgentAccess.RequestRow, access: AgentAccess) {
        if let shown = open[row.id] {
            NSApp.activate(ignoringOtherApps: true)
            shown.window.makeKeyAndOrderFront(nil)
            return
        }
        let model = AgentRequestDialogModel(row: row, access: access)
        let host = NSHostingController(rootView: AgentRequestDialogView(model: model))
        host.sizingOptions = [.preferredContentSize]
        // The parts of the approval window, but opened by the owner from Preferences: it can be closed, and it does not
        // float over everything.
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.titled, .closable, .fullSizeContentView]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.title = "Request from \(row.record.ask.macName)"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.center()
        let id = row.id
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated { AgentRequestDialogs.shared.forget(id) }
        }
        model.close = { [weak panel] in panel?.close() }
        open[id] = (panel, model, observer)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func forget(_ id: String) {
        guard let shown = open.removeValue(forKey: id) else { return }
        NotificationCenter.default.removeObserver(shown.observer)
    }
}

struct AgentRequestDialogView: View {
    @ObservedObject var model: AgentRequestDialogModel
    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }
    private var review: AgentRequestReview { model.review }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                PasswordPieMark(size: 30)
                Text(review.heading).font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(review.asked)
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryText(dark: dark))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agents.request.asked")
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    rows
                    details
                    if let reason = review.reason {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("The agent says:").font(.system(size: 11)).foregroundStyle(.secondary)
                            Text("“\(reason)”")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.secondaryText(dark: dark))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    boundSection
                    whatWillRun
                    whatItIsFor
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
            .scrollIndicators(.visible)
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            if let problem = model.problem {
                Text(problem)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.error(dark: dark))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agents.request.problem")
            }
            buttons
            if let note = review.lastingNote {
                Text(note)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(20)
        .frame(width: 580, alignment: .leading)
        .background(Palette.windowSurface(dark: dark))
    }

    // MARK: Rows

    /// The secrets, as the window on the other Mac drew them. Every one is ticked and none can be unticked: the
    /// permission is for exactly the secrets asked for.
    @ViewBuilder
    private var rows: some View {
        if let rows = review.rows {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Toggle("", isOn: .constant(true))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .disabled(true)
                            .help("The permission is for exactly the secrets asked for: a permission for fewer would not cover the job's next run.")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(row.title).font(.system(size: 13, weight: .medium))
                                if !row.folder.isEmpty { Text("(\(row.folder))").font(.system(size: 12)).foregroundStyle(.secondary) }
                            }
                            Text("\(row.field) · \(Self.deliveryText(row))").font(.system(size: 11)).foregroundStyle(.secondary)
                            if row.tooShortToMask {
                                Text("Shorter than 6 characters: not hidden in the command's output.").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            Text(AgentRequestDialogModel.itemMissingLine)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.error(dark: dark))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agents.request.itemMissing")
        }
    }

    /// How a secret is handed to the command, in the words of the approval window.
    static func deliveryText(_ row: AgentApprovalRow) -> String {
        switch row.delivery {
        case .env: return "environment variable \(row.name ?? "")"
        case .file: return "a file for the command, path in $\(row.name ?? "")"
        case .stdin: return "the command's standard input"
        case .shown: return "shown to the agent"
        case .fill: return "filled in"
        case .compare: return "compared with the file"
        case .save: return "saved into PasswordPie"
        }
    }

    // MARK: Details

    /// "Claude Code, signed by Anthropic PBC, started in Terminal (pid 4182)".
    static func agentLine(_ review: AgentRequestReview) -> String {
        var line = "\(review.agent), \(review.signature)"
        if let startedIn = review.startedIn { line += ", started in \(startedIn)" }
        if let pid = review.agentPID { line += "   (pid \(pid))" }
        return line
    }

    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 5) {
            if let command = review.command {
                detail("Command", command, monospaced: true)
            }
            // In view, not only on hover: the owner is not at the Mac that will run it.
            detail("Program", review.program, monospaced: true)
            detail("Project", review.project)
            detail("Agent", Self.agentLine(review))
            if let via = review.via {
                GridRow {
                    Text("")
                    Text(via).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func detail(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        GridRow {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, design: monospaced ? .monospaced : .default))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: What a permission is bound to

    @ViewBuilder
    private var boundSection: some View {
        if !review.bound.isEmpty || review.notBound != nil || !review.variables.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if !review.bound.isEmpty {
                    Text("A permission is bound to: \(review.bound.joined(separator: ", ")).")
                }
                if let notBound = review.notBound {
                    Text("Not bound: \(notBound).")
                }
                if !review.variables.isEmpty {
                    Text("Variables bound by their values: \(review.variables.joined(separator: ", ")).")
                }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("agents.request.bound")
        }
    }

    // MARK: What will run

    @ViewBuilder
    private var whatWillRun: some View {
        if !review.whatWillRun.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("What will run").font(.system(size: 12, weight: .semibold))
                ForEach(Array(review.whatWillRun.enumerated()), id: \.offset) { _, file in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(file.path)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if let text = file.text {
                            ScrollView([.vertical, .horizontal]) {
                                Text(text)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: true, vertical: true)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                            .scrollIndicators(.visible)
                            .frame(height: 160)
                            .background(Palette.secondaryText(dark: dark).opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        if let note = file.note {
                            Text(note)
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .accessibilityIdentifier("agents.request.whatWillRun")
        }
    }

    private var whatItIsFor: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(AgentRequestReview.whatItIsFor, id: \.self) { line in
                Text(line)
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack {
            Button("Reject") { model.reject() }
                .disabled(model.working)
                .accessibilityIdentifier("agents.request.reject")
            Spacer()
            ForEach(review.lengths, id: \.self) { length in
                Button {
                    model.allow(length)
                } label: {
                    if length == .once {
                        Label(AgentRequestDialogModel.title(length), systemImage: "touchid")
                    } else {
                        Text(AgentRequestDialogModel.title(length))
                    }
                }
                .disabled(!model.canChoose(length))
                .help(help(length))
                .accessibilityIdentifier("agents.request.allow.\(length.rawValue)")
            }
        }
    }

    private func help(_ length: AgentRequestLength) -> String {
        if model.itemMissing { return AgentRequestDialogModel.itemMissingLine }
        if model.opensPremiumWindow(length) { return "Needs PasswordPie Premium on this Mac: opens the Premium window." }
        if !review.choosable.contains(length) { return review.lastingNote ?? "" }
        return "Confirm with Touch ID or your login password"
    }
}
#endif
