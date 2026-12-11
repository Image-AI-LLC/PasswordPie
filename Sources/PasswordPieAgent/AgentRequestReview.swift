import Foundation

// What the dialog for a request from another Mac shows (docs/WAITING_REQUESTS.md, "On the owner's Mac"): every part of
// the approval window on the Mac that asked, and the Mac, the time, what will run and what this is for. Built from the
// record and this Mac's copy of the items; the view only draws it.

public extension AgentField {
    /// The field a reference spells as `suffix` after the item: ["password"], ["Key ID"], ["attachment", "AuthKey.p8"].
    init(referenceSuffix suffix: [String]) {
        switch suffix {
        case ["password"]: self = .password
        case ["username"]: self = .username
        case ["url"]: self = .url
        case ["notes"]: self = .notes
        case ["otp"]: self = .otp
        default:
            if suffix.count == 2, suffix[0] == "attachment" { self = .attachment(suffix[1]) } else { self = .custom(suffix.joined(separator: "/")) }
        }
    }
}

public struct AgentRequestReview: Equatable, Sendable {
    /// One bound file under "What will run": its text, or why there is none, in plain words.
    public struct File: Equatable, Sendable {
        public var path: String
        /// The text, as it is drawn: control and direction-changing characters shown as their codes. Nil when not shown.
        public var text: String?
        public var note: String?
    }

    public var id: String
    public var shortID: String
    /// "Claude Code on M2 wants to use 2 secrets".
    public var heading: String
    /// "Asked on M2 today 02:14, 7 hours ago. Nobody answered there."
    public var asked: String
    public var agent: String
    public var signature: String
    public var agentPID: Int32?
    public var startedIn: String?
    public var via: String?
    public var reason: String?
    public var command: String?
    /// The program's path, in view.
    public var program: String
    /// The project, as a path on that Mac.
    public var project: String
    /// The rows, as the window draws them, read from this Mac's copy of each item. Nil when an item is not there or no
    /// longer shared: the request cannot be approved here.
    public var rows: [AgentApprovalRow]?
    /// What a permission is bound to, and what is not; with the names of the bound variables.
    public var bound: [String]
    public var notBound: String?
    public var variables: [String]
    public var whatWillRun: [File]
    /// The lengths offered, and why the lasting ones are not (grey, with this reason), when they are not.
    public var lengths: [AgentRequestLength]
    public var lastingNote: String?
    /// What this is for, in three points.
    public static let whatItIsFor = [
        "This serves a job that runs again from the same project folder: once you approve here, its next run there passes without a prompt.",
        "A job that has already exited is not started again, and a job that starts in a new folder (a fresh git worktree) asks again.",
        "The approval reaches that Mac only after the database file has travelled both ways through your sync tool.",
    ]

    /// `items` are this Mac's items shared with agents, by id; `length(of:field:)` gives a value's length for "shorter than
    /// 6 characters". `hasPremium` is this Mac's.
    public init(
        record: AgentWaitingRequest, items: [UUID: AgentItem], length: (AgentItem, AgentField) -> Int?, now: Date, hasPremium: Bool
    ) {
        let ask = record.ask
        id = record.id
        shortID = record.shortID
        let count = ask.secrets.count
        heading = "\(ask.agentName) on \(ask.macName) wants to use \(count == 1 ? "1 secret" : "\(count) secrets")"
        asked = "Asked on \(ask.macName) \(Self.when(record.askedDate, now: now)). Nobody answered there in 2 minutes."
        agent = ask.agentName
        signature = ask.signature
        agentPID = ask.pid
        startedIn = ask.startedIn
        via = ask.via
        reason = ask.reason
        command = ask.command
        program = Self.drawnPath(ask.program.program)
        project = Self.drawnPath(ask.project)
        var rows: [AgentApprovalRow] = []
        for secret in ask.secrets {
            guard let item = items[secret.item] else {
                rows = []
                break
            }
            let field = AgentField(referenceSuffix: secret.field)
            let value = length(item, field)
            guard let value else {
                rows = []
                break
            }
            rows.append(AgentApprovalRow(
                title: item.title, folder: item.folderText, field: field.label, delivery: secret.delivery, name: secret.name,
                tooShortToMask: value < AgentConstants.minimumMaskedLength, item: item.id
            ))
        }
        self.rows = rows.count == ask.secrets.count ? rows : nil
        bound = ask.program.scope?.bound ?? []
        notBound = ask.program.scope?.notBound
        variables = ((ask.program.environment ?? [:]).keys.sorted() + (ask.program.added ?? [:]).keys.sorted())
        whatWillRun = Self.files(record)
        lengths = WaitingRequests.lengths(for: record)
        if !ask.longGrants {
            lastingNote = "Only Allow Once: no known agent asked, or one without a signature of its own, so a longer permission could not be bound to it."
        } else if ask.premium != true {
            lastingNote = "7 and 30 days would not count: \(ask.macName) did not have PasswordPie Premium when it asked."
        } else if !hasPremium {
            lastingNote = "7 and 30 days need PasswordPie Premium on this Mac."
        }
    }

    /// The lengths that may be chosen now; the others are drawn grey with `lastingNote`.
    public var choosable: [AgentRequestLength] {
        lastingNote == nil ? lengths : lengths.filter { !$0.needsPremium }
    }

    /// Every file the binding binds, by path, the entry first: its text when it was carried and still matches the
    /// binding's SHA-256, else why not.
    static func files(_ record: AgentWaitingRequest) -> [File] {
        let binding = record.ask.program
        let mac = record.ask.macName
        let order = [binding.program] + binding.targets + binding.contents.keys.sorted()
        var seen = Set<String>()
        var files: [File] = []
        for path in order where seen.insert(path).inserted {
            guard let bound = binding.contents[path] else { continue }
            let name = Self.drawnPath(Self.display(path, project: record.ask.project))
            guard bound.hasPrefix("sha256:") else {
                files.append(File(path: path, note: "\(name) is a program, not a script. It is bound by its identity on \(mac)'s disk; PasswordPie cannot show what it does."))
                continue
            }
            if let text = record.texts?[path], "sha256:" + AgentEnvironment.digest(bytes: Data(text.utf8)) == bound {
                files.append(File(path: path, text: Self.drawn(text)))
                continue
            }
            let why: String
            switch record.withoutText?[path] {
            case .notCarried?:
                files.append(File(path: path, note: "\(name) on \(mac) is bound by its content and is not shown: such a file can hold credentials, or it is outside the project."))
                continue
            case .tooLarge?: why = "it is larger than 16 KiB"
            case .notText?: why = "it is not text"
            case .unreadable?: why = "it could not be read"
            case nil: why = record.texts?[path] == nil ? "it was not carried" : "the text carried is not the text bound"
            }
            files.append(File(path: path, note: "PasswordPie could not copy \(name) from \(mac) (\(why)). You cannot see here what will run. If you allow it, you allow the file as it was on \(mac) when it asked."))
        }
        // A path is a name on the other Mac that any process there can choose: drawn as text, whatever it holds.
        return files.map { file in
            var shown = file
            shown.path = Self.drawnPath(file.path)
            return shown
        }
    }

    /// A path inside the project relative to it; else in full.
    static func display(_ path: String, project: String) -> String {
        path.hasPrefix(project + "/") ? String(path.dropFirst(project.count + 1)) : path
    }

    /// Text drawn as text: control and direction-changing characters, except tab and newline, shown as their codes.
    static func drawn(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            let control = scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\t"
            let format = scalar.properties.generalCategory == .format
            if control || format || scalar == "\u{2028}" || scalar == "\u{2029}" {
                out += String(format: "<U+%04X>", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// A path drawn as text: every control, format and line-separating character, a newline and a tab too, shown as its code,
    /// so a folder named with one cannot add a line or turn the text around in the dialog.
    static func drawnPath(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
            if hidden.contains(scalar.properties.generalCategory) {
                out += String(format: "<U+%04X>", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// "today 02:14, 7 hours ago", "on 9 Dec 23:40, 2 days ago".
    public static func when(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "today \(time.string(from: date))"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            day = "yesterday \(time.string(from: date))"
        } else {
            let full = DateFormatter()
            full.dateFormat = "d MMM HH:mm"
            day = "on \(full.string(from: date))"
        }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        let ago = minutes < 60 ? "\(minutes) minute\(minutes == 1 ? "" : "s") ago" : minutes < 48 * 60 ? "\(minutes / 60) hour\(minutes / 60 == 1 ? "" : "s") ago" : "\(minutes / 1440) days ago"
        return "\(day), \(ago)"
    }
}
