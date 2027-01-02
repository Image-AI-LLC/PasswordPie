import Darwin
import Foundation
import XCTest
@testable import PasswordPieAgent

/// A database with a few items, some shared. Values are planted so tests can grep for them.
@MainActor
final class FakeVault: AgentVault {
    var locked = false
    var items: [AgentItem] = []
    var shared: Set<UUID> = []
    var values: [UUID: [AgentField: Data]] = [:]
    var sites: [UUID: [String]] = [:]
    var secretReads = 0
    /// How many databases that may serve agents are closed while locked: by default the one database, as before.
    var hinted = 1
    /// Databases that are open, but whose switch is off.
    var switchedOff: Set<String> = []

    static let path = "/tmp/test.kdbx"

    var agentVaultLocked: Bool { agentOpenDatabases.isEmpty && (locked || agentLockedDatabases > 0) }
    var agentOpenDatabases: [String] { locked ? [] : Array(Set(items.map(\.database)).union([Self.path]).subtracting(switchedOff)).sorted() }
    var agentLockedDatabases: Int { locked ? hinted : 0 }
    func agentDatabaseIsOpen(_ path: String) -> Bool { !locked }

    func agentSharedItems() -> [AgentItem] {
        let open = Set(agentOpenDatabases)
        return items.filter { shared.contains($0.id) && open.contains($0.database) }
    }

    func agentItems(matchingSite site: String) -> [AgentItem] {
        let open = Set(agentOpenDatabases)
        let needle = site.lowercased()
        return items.filter { item in
            guard open.contains(item.database), !item.isWallet else { return false }
            return (sites[item.id] ?? []).contains { $0.lowercased() == needle }
        }
    }

    func agentSecret(_ item: AgentItem, field: AgentField) -> Data? {
        secretReads += 1
        return values[item.id]?[field]
    }

    func agentSiteSecret(_ item: AgentItem, field: AgentField) -> Data? {
        let open = Set(agentOpenDatabases)
        guard open.contains(item.database), !item.isWallet else { return nil }
        secretReads += 1
        return values[item.id]?[field]
    }

    func agentUsername(_ item: AgentItem) -> String? {
        guard let data = values[item.id]?[.username], let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    @discardableResult
    func add(_ title: String, folder: [String] = ["Agents"], password: String, username: String = "user", url: String = "", sites matchingSites: [String] = [], fields: [String: String] = [:], attachments: [String: Data] = [:], shared isShared: Bool = true) -> AgentItem {
        let item = AgentItem(id: UUID(), database: Self.path, folder: folder, title: title, fields: fields.keys.sorted(), attachments: attachments.keys.sorted())
        items.append(item)
        if isShared { shared.insert(item.id) }
        if !matchingSites.isEmpty { sites[item.id] = matchingSites }
        var stored: [AgentField: Data] = [.password: Data(password.utf8), .username: Data(username.utf8), .url: Data(url.utf8), .notes: Data()]
        for (key, value) in fields { stored[.custom(key)] = Data(value.utf8) }
        for (key, value) in attachments { stored[.attachment(key)] = value }
        values[item.id] = stored
        return item
    }
}

/// Answers prompts from a script. With nothing scripted it never answers, as an owner who is away.
@MainActor
final class FakeApprover: AgentApprover {
    var script: [AgentApprovalDecision] = []
    var prompts: [AgentApprovalPrompt] = []
    var withdrawn: [UUID] = []
    /// Called when a prompt is shown, before it is answered.
    var onPresent: ((AgentApprovalPrompt) -> Void)?
    private var open: [UUID: CheckedContinuation<AgentApprovalDecision, Never>] = [:]
    /// How many prompts are on screen now.
    var showing: Int { open.count }

    func present(_ prompt: AgentApprovalPrompt) async -> AgentApprovalDecision {
        prompts.append(prompt)
        onPresent?(prompt)
        if !script.isEmpty { return script.removeFirst() }
        return await withCheckedContinuation { open[prompt.id] = $0 }
    }

    func withdraw(_ id: UUID) {
        withdrawn.append(id)
        open.removeValue(forKey: id)?.resume(returning: .dismissed)
    }

    /// Answers the prompt on screen.
    func answer(_ decision: AgentApprovalDecision) {
        guard let (id, continuation) = open.first else { return }
        open[id] = nil
        continuation.resume(returning: decision)
    }
}

/// Grants everything that is not raw, to show which requests never consult it.
@MainActor
final class GrantEverything: AgentGrantStore {
    var asked = 0
    func grant(covering query: AgentGrantQuery) -> String? {
        asked += 1
        return "test grant"
    }
    func grants(for caller: AgentCaller) -> [String] { ["test grant"] }
    func covers(_ item: AgentItem, for caller: AgentCaller) -> Bool { true }
    func approved(_ query: AgentGrantQuery, decision: AgentApprovalDecision) -> String? { nil }
}

final class MemoryActivity: AgentActivityLogging, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AgentActivityRecord] = []

    var records: [AgentActivityRecord] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ record: AgentActivityRecord) {
        lock.lock()
        stored.append(record)
        lock.unlock()
    }
}

enum Callers {
    static func make(session: String = "agent:100:1", agent: String = "claude", project: String = "/tmp/project") -> AgentCaller {
        let agentProcess = AgentProcess(pid: 100, startTime: 1, path: "/usr/local/bin/\(agent)", name: AgentHosts.byName[agent] ?? agent)
        return AgentCaller(
            cli: AgentProcess(pid: 200, startTime: 2, path: "/Applications/PasswordPie.app/Contents/Helpers/passwordpie", name: "passwordpie"),
            chain: [AgentProcess(pid: 150, startTime: 1, path: "/bin/zsh", name: "zsh"), agentProcess],
            agent: agentProcess,
            sessionKey: session,
            cwd: project,
            project: project
        )
    }
}

extension AgentRequest {
    static func use(_ secrets: [AgentSecretRequest], argv: [String] = ["Scripts/release.sh"], masking: Bool = true, wait: Int? = 0, reason: String? = nil) -> AgentRequest {
        var request = AgentRequest(type: .use, id: 7)
        request.secrets = secrets
        request.program = "/tmp/project/Scripts/release.sh"
        request.argv = argv
        request.masking = masking
        request.wait = wait
        request.reason = reason
        request.environment = []
        return request
    }

    static func read(_ ref: String, wait: Int? = 0) -> AgentRequest {
        var request = AgentRequest(type: .read, id: 8)
        request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .shown)]
        request.wait = wait
        return request
    }
}

/// A folder under /tmp short enough for a socket path (104 bytes).
func shortTemporaryFolder(_ prefix: String) throws -> URL {
    let url = URL(fileURLWithPath: "/tmp").appendingPathComponent("\(prefix)-\(getpid())-\(Int.random(in: 0..<1_000_000))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Waits on the main actor without blocking it, so main-actor work (the broker) keeps running.
@MainActor
func eventually(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

/// The browser side of `login`, scripted. Sites are compared by host with one leading `www.` dropped; a website and a page
/// match when their hosts do and the page does not step down from https to http.
@MainActor
final class FakeLogins: AgentBrowserLogins {
    /// The tab in front; nil target means no extension is connected.
    var target: AgentLoginTarget? = AgentLoginTarget(browser: .chrome, profile: "the profile in use", link: 3, page: .unknown)
    var websites: [UUID: [String]] = [:]
    var usernames: [UUID: String] = [:]
    var codePlans: [UUID: AgentLoginCodePlan] = [:]
    /// What `login` answers. Nil: it waits until `finish` (or the task is cancelled).
    var end: AgentLoginEnd? = .finished(.submitted, code: AgentLoginCode.none, detail: nil)
    /// Answered first, one per `login`, before `end`.
    var ends: [AgentLoginEnd] = []
    var plans: [AgentLoginPlan] = []
    var targetsAsked: [AgentBrowserName?] = []
    var withdrawn = 0
    private var waiting: CheckedContinuation<AgentLoginEnd, Never>?

    func loginTarget(_ browser: AgentBrowserName?) async -> AgentLoginTarget? {
        targetsAsked.append(browser)
        guard var target else { return nil }
        if let browser { target.browser = browser }
        return target
    }

    func loginOverview(_ item: AgentItem) -> AgentLoginOverview? {
        AgentLoginOverview(title: item.title, username: usernames[item.id] ?? "user", websites: websites[item.id] ?? [])
    }

    func loginWebsite(of item: AgentItem, for page: String?) -> String? {
        let all = websites[item.id] ?? []
        guard let page else { return all.first }
        return all.first { loginAllows(website: $0, on: page) }
    }

    func loginSite(_ address: String) -> String? {
        Self.host(address)
    }

    func loginAllows(website: String, on page: String) -> Bool {
        guard let site = Self.host(website), let other = Self.host(page), site == other else { return false }
        return !(website.hasPrefix("https:") && page.hasPrefix("http:"))
    }

    func loginCodePlan(_ item: AgentItem) -> AgentLoginCodePlan {
        codePlans[item.id] ?? .none
    }

    func login(_ plan: AgentLoginPlan) async -> AgentLoginEnd {
        plans.append(plan)
        if !ends.isEmpty { return ends.removeFirst() }
        if let end { return end }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting = $0 }
        } onCancel: {
            Task { @MainActor in
                self.withdrawn += 1
                self.finish(.finished(.timedOut, code: nil, detail: "withdrawn"))
            }
        }
    }

    func finish(_ end: AgentLoginEnd) {
        waiting?.resume(returning: end)
        waiting = nil
    }

    static func host(_ address: String) -> String? {
        let text = address.contains("://") ? address : "https://" + address
        guard let url = URL(string: text), let scheme = url.scheme, scheme == "http" || scheme == "https", var host = url.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}

extension AgentRequest {
    static func login(_ ref: String?, url: String? = nil, submit: Bool = true, browser: String? = nil, wait: Int? = 0, reason: String? = nil) -> AgentRequest {
        var request = AgentRequest(type: .login, id: 9)
        request.secrets = ref.map { [AgentSecretRequest(name: nil, ref: $0, delivery: .fill)] }
        request.url = url
        request.submit = submit
        request.browser = browser
        request.wait = wait
        request.reason = reason
        return request
    }
}

/// Keeps proposals in memory and writes a saved one into a `FakeVault`, as the app's store writes the database.
@MainActor
final class FakeSaves: AgentSaveStore {
    var kept: [AgentProposal] = []
    var locked = false
    /// Every `propose` fails, as a database that cannot be written.
    var failWrites = false
    /// Every `saveNow` fails, as an item that went away while the window was open.
    var failSaveNow = false
    let vault: FakeVault
    var clock: () -> Date = Date.init
    /// Every call that writes, in order: "propose", "save", "saveNow", "reject", "rejectAll".
    private(set) var writes: [String] = []

    init(vault: FakeVault) {
        self.vault = vault
    }

    var proposals: [AgentProposal]? {
        guard !locked else { return nil }
        return AgentProposals(kept).current(now: clock())
    }

    /// Every proposal is kept together; nil while the database it would go into (nil: `FakeVault.path`) is not open to
    /// agents, as the app's store.
    func proposals(in database: String?) -> [AgentProposal]? {
        vault.agentOpenDatabases.contains(database ?? FakeVault.path) ? proposals : nil
    }

    /// Runs between a `propose` call and its write, where a request that arrived meanwhile can be made.
    var beforeKeeping: (() async -> Void)?

    func propose(_ proposal: AgentProposal, in database: String?) async -> AgentProposeResult {
        writes.append("propose")
        await beforeKeeping?()
        guard !failWrites else { return .notWritten }
        if let refusal = AgentProposals(kept).refusal(keeping: proposal, now: clock()) { return refusal }
        kept.append(proposal)
        return .kept
    }

    func save(_ id: String) async -> AgentSaveResult {
        writes.append("save")
        return write(id)
    }

    func saveNow(_ proposal: AgentProposal, in database: String?) async -> AgentSaveResult {
        writes.append("saveNow")
        guard !failSaveNow else { return .failed("The item is no longer in the agents database, or no longer shared with agents.") }
        kept.append(proposal)
        let result = write(proposal.id)
        if let index = kept.firstIndex(where: { $0.id == proposal.id }) {
            if case .saved = result { kept[index].savedInWindow = true } else { kept.remove(at: index) }
        }
        return result
    }

    private func write(_ id: String) -> AgentSaveResult {
        guard let index = kept.firstIndex(where: { $0.id == id && $0.state == .pending }), let bytes = kept[index].bytes else {
            return .failed("It is no longer waiting.")
        }
        let proposal = kept[index]
        let field = proposal.fieldValue
        let change: AgentSaveChange
        let item: UUID
        if let target = proposal.item ?? vault.agentSharedItems().first(where: { $0.folder == proposal.folder && $0.title == proposal.title })?.id,
           let at = vault.items.firstIndex(where: { $0.id == target }) {
            change = (vault.values[target]?[field]?.isEmpty ?? true) ? .newField : .changed
            vault.values[target, default: [:]][field] = bytes
            if case .custom(let name) = field, !vault.items[at].fields.contains(name) { vault.items[at].fields.append(name) }
            if case .attachment(let name) = field, !vault.items[at].attachments.contains(name) { vault.items[at].attachments.append(name) }
            item = target
        } else {
            var fields: [String: String] = [:]
            var attachments: [String: Data] = [:]
            switch field {
            case .custom(let name): fields[name] = String(decoding: bytes, as: UTF8.self)
            case .attachment(let name): attachments[name] = bytes
            default: break
            }
            let made = vault.add(proposal.title, folder: proposal.folder, password: field == .password ? String(decoding: bytes, as: UTF8.self) : "", fields: fields, attachments: attachments)
            if field == .username || field == .url || field == .notes { vault.values[made.id]?[field] = bytes }
            change = .newItem
            item = made.id
        }
        kept[index] = proposal.answered(.saved, at: clock(), item: item)
        return .saved(item: item, change: change)
    }

    func reject(_ id: String) async -> Bool {
        writes.append("reject")
        guard let index = kept.firstIndex(where: { $0.id == id && $0.state == .pending }) else { return false }
        kept[index] = kept[index].answered(.rejected, at: clock())
        return true
    }

    func rejectAll() async -> [AgentProposal]? {
        let waiting = AgentProposals(kept).pending(now: clock())
        guard !waiting.isEmpty else { return [] }
        writes.append("rejectAll")
        guard !failWrites else { return nil }
        for proposal in waiting {
            if let index = kept.firstIndex(where: { $0.id == proposal.id }) { kept[index] = proposal.answered(.rejected, at: clock()) }
        }
        return waiting
    }
}

extension AgentRequest {
    static func save(_ ref: String, value: String, wait: Int? = 0, reason: String? = nil, client: String? = nil) -> AgentRequest {
        var request = AgentRequest(type: .save, id: 11)
        request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        request.setSaved(Data(value.utf8))
        request.wait = wait
        request.reason = reason
        request.client = client
        return request
    }
}

extension AgentRequest {
    /// `passwordpie_save`'s first request: the command, no value.
    static func saveCommand(
        _ ref: String, argv: [String] = ["openssl", "rand", "-hex", "32"], program: String = "/usr/bin/openssl", seconds: Int? = 120,
        wait: Int? = 0, reason: String? = "Webhook signing key"
    ) -> AgentRequest {
        var request = AgentRequest(type: .save, id: 12)
        request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        request.argv = argv
        request.program = program
        request.commandSeconds = seconds
        request.wait = wait
        request.reason = reason
        request.client = "mcp"
        return request
    }

    /// `passwordpie_save`'s second request: the ticket, and the value or why there is none.
    static func saveOutput(_ ref: String, ticket: String?, value: String? = nil, failed: AgentSaveCommandFailure? = nil, wait: Int? = 0) -> AgentRequest {
        var request = AgentRequest(type: .save, id: 13)
        request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        request.ticket = ticket
        if let value { request.setSaved(Data(value.utf8)) }
        request.commandFailed = failed
        request.wait = wait
        request.client = "mcp"
        return request
    }
}
