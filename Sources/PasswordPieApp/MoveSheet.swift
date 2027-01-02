import PasswordPieCore
import SwiftUI

/// Every sentence of Move to Another Database… (docs/UX.md, "Move an item to another database"), from the facts alone,
/// so tests can read them without a window.
@MainActor
enum MoveWording {
    static let actionTitle = "Move to Another Database…"
    static let windowTitle = "Move to Another Database"
    static let withHistory = "With its earlier versions"
    static let currentOnly = "The current version only"
    static let grantsEnd = "Standing permissions for it end; an agent asks once more."
    static let advice = "For an account you also use yourself, make a separate token for agents instead of moving the account's own password to a Mac nobody sits at."

    static func heading(_ facts: MoveFacts) -> String {
        "Move “\(facts.title.isEmpty ? "Untitled" : facts.title)” from \(facts.sourceName)"
    }

    /// Where it goes in the other database.
    static func folder(_ path: [String]) -> String {
        path.isEmpty ? "It stays at the top level." : "It keeps its folder, \(path.joined(separator: " / ")), made there if it is missing."
    }

    static func history(source: String) -> String {
        "The current version only leaves its earlier versions and previous passwords behind: they are deleted with the item from \(source)."
    }

    /// What the move means for agents, nil in the App Store app.
    static func agents(_ facts: MoveFacts) -> String? {
        guard let agents = facts.agents else { return nil }
        let there = facts.destinationName
        switch agents {
        case .sharedThere:
            return "Agents can still ask for it: it will be visible to agents in \(there)."
        case .sharedByFolder(let folder):
            return "Agents can ask for it in \(there): the folder \(folder.joined(separator: " / ")) is visible to agents there."
        case .notAllowed(let folder):
            let line = "Agents may not use \(there), so it will not be visible there."
            return folder.map { line + " Once they may, the folder \($0.joined(separator: " / ")) makes it visible." } ?? line
        case .notShared:
            return "It is not visible to agents, here or there."
        }
    }

    /// The advice line, shown when agents may use the other database.
    static func showsAdvice(_ facts: MoveFacts) -> Bool {
        switch facts.agents {
        case .sharedThere?, .sharedByFolder?, .notShared?: return true
        case .notAllowed?, nil: return false
        }
    }

    static func refusal(_ refusal: MoveRefusal, source: String, destination: String) -> String {
        switch refusal {
        case .locked: return "PasswordPie locked first. Unlock, then try again."
        case .notStored: return "Only an item saved in a KeePass database can be moved."
        case .notKeePass: return "Only an item of a KeePass database can be moved, and only into another one."
        case .noOtherDatabase: return "Open another KeePass database to move this item into it."
        case .inRecycleBin: return "An item in the Recycle Bin cannot be moved."
        case .editing: return "Save or cancel the changes to this item first."
        case .unreadable(let why): return why
        case .problem(let problem):
            switch problem {
            case .notADatabase: return "Only an item of a KeePass database can be moved, and only into another one."
            case .sameDatabase: return "\(destination) is a copy of this database, not another one."
            case .notFound: return VaultSession.itemGoneText
            case .inRecycleBin: return "An item in the Recycle Bin cannot be moved."
            case .differentVersionThere: return "\(destination) already has another version of this item. Keep one of the two first."
            case .unreadableRecord: return "This database has a record of moved items from a newer PasswordPie. Update PasswordPie to move items out of it."
            case .unreadableRecordThere: return "\(destination) has a record of moved items from a newer PasswordPie. Update PasswordPie to move items into it."
            case .attachmentsNotSupported: return "An attachment of this item cannot be carried into another database."
            }
        }
    }

    static func moved(to destination: String) -> String { "Moved to \(destination)." }

    static func destinationNotWritten(_ destination: String) -> String {
        "Nothing was moved: \(destination) could not be saved."
    }

    static func sourceNotWritten(title: String, source: String, destination: String, agents: Bool) -> String {
        let line = "“\(title.isEmpty ? "Untitled" : title)” is in \(destination) now, but \(source) could not be saved, so it is still there too. Choose \(actionTitle) again to finish."
        return agents ? line + " Until then agents are given neither copy." : line
    }
}

/// The window's state: the choices, what they mean, and how the move went.
@MainActor
final class MoveSheetModel: ObservableObject {
    enum Phase: Equatable {
        case choosing
        case moving
        case moved(listID: UUID)
        /// A write failed or the move was refused when it ran; the text says what.
        case failed(String)
    }

    let session: VaultSession
    let listID: UUID
    let destinations: [String]
    @Published var destination: String {
        didSet {
            guard destination != oldValue else { return }
            keepingHistory = session.moveKeepsHistoryAtFirst(to: destination)
            refresh()
        }
    }
    @Published var keepingHistory: Bool {
        didSet { if keepingHistory != oldValue { refresh() } }
    }
    @Published private(set) var facts: MoveFacts?
    /// Why Move is grey, from a dry run on the open files.
    @Published private(set) var refusal: String?
    @Published private(set) var phase: Phase = .choosing

    init(session: VaultSession, listID: UUID) {
        self.session = session
        self.listID = listID
        destinations = session.moveDestinations(for: listID)
        let first = destinations.first ?? ""
        destination = first
        keepingHistory = session.moveKeepsHistoryAtFirst(to: first)
        refresh()
    }

    func name(of path: String) -> String { session.moveDatabaseName(path) }

    var canMove: Bool { phase == .choosing && refusal == nil && facts != nil }

    func refresh() {
        facts = session.moveFacts(listID, to: destination)
        let sourceName = facts?.sourceName ?? ""
        refusal = session.moveRefusal(listID, to: destination, keepingHistory: keepingHistory).map {
            MoveWording.refusal($0, source: sourceName, destination: name(of: destination))
        }
    }

    func move() {
        guard canMove, let facts else { return }
        phase = .moving
        session.moveEntry(listID, to: destination, keepingHistory: keepingHistory) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .moved(let listID):
                self.phase = .moved(listID: listID)
            case .refused(let refusal):
                self.phase = .failed(MoveWording.refusal(refusal, source: facts.sourceName, destination: facts.destinationName))
            case .destinationNotWritten:
                self.phase = .failed(MoveWording.destinationNotWritten(facts.destinationName))
            case .sourceNotWritten:
                self.phase = .failed(MoveWording.sourceNotWritten(
                    title: facts.title, source: facts.sourceName, destination: facts.destinationName, agents: facts.agents != nil
                ))
            }
        }
    }
}

/// Move to Another Database…, from an item's details.
struct MoveSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: MoveSheetModel
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let facts = model.facts {
                Text(MoveWording.heading(facts)).font(.system(size: 13, weight: .semibold))
                switch model.phase {
                case .moved(let listID):
                    done(listID, facts)
                default:
                    choices(facts)
                }
            } else {
                Text(VaultSession.itemGoneText).font(.system(size: 12))
                HStack {
                    Spacer()
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(16)
        .frame(width: 440)
        .background(Palette.windowSurface(dark: colorScheme == .dark))
        .onChange(of: model.session.locked) { _, locked in
            if locked { close() }
        }
    }

    @ViewBuilder
    private func choices(_ facts: MoveFacts) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.destinations.count > 1 {
                Picker("To", selection: $model.destination) {
                    ForEach(model.destinations, id: \.self) { Text(model.name(of: $0)).tag($0) }
                }
                .accessibilityIdentifier("move.destination")
                .disabled(model.phase != .choosing)
            } else {
                Text("To \(facts.destinationName)").font(.system(size: 12))
                    .accessibilityIdentifier("move.destination")
            }
            note(MoveWording.folder(facts.folder))
        }
        VStack(alignment: .leading, spacing: 4) {
            Picker("", selection: $model.keepingHistory) {
                Text(MoveWording.withHistory).tag(true)
                Text(MoveWording.currentOnly).tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("move.history")
            .disabled(model.phase != .choosing)
            note(MoveWording.history(source: facts.sourceName))
        }
        if let agents = MoveWording.agents(facts) {
            VStack(alignment: .leading, spacing: 4) {
                Text(agents + " " + MoveWording.grantsEnd).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                if MoveWording.showsAdvice(facts) { note(MoveWording.advice) }
            }
        }
        if let problem = failure ?? model.refusal {
            Text(problem).font(.system(size: 11)).foregroundStyle(Palette.error(dark: colorScheme == .dark))
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("Cancel", action: close)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("move.cancel")
            Button("Move") { model.move() }
                .buttonStyle(BrandPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canMove)
                .accessibilityIdentifier("move.confirm")
        }
    }

    private var failure: String? {
        if case .failed(let text) = model.phase { return text }
        return nil
    }

    @ViewBuilder
    private func done(_ listID: UUID, _ facts: MoveFacts) -> some View {
        Text(MoveWording.moved(to: facts.destinationName)).font(.system(size: 12))
        HStack {
            Spacer()
            Button("Show Item") {
                close()
                model.session.pinEntry(listID)
            }
            Button("Done", action: close)
                .buttonStyle(BrandPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
