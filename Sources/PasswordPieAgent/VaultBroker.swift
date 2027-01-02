import Foundation
import PasswordPieBridge

// The broker: the one place in the app where a request that is not the owner clicking in PasswordPie is answered. It
// (1) takes the caller as the app worked it out from the kernel, (2) resolves references against shared items only,
// (3) decides through the grant store or the approval window, and (4) writes one activity line. The command-line tool,
// and later the MCP server and the browser login, are thin relays that hold no vault. See docs/AGENTS.md.

/// What the broker needs from the open database. The app's session implements it.
@MainActor
public protocol AgentVault: AnyObject {
    /// No database is open to agents, and PasswordPie is locked or a database that may serve agents is closed.
    var agentVaultLocked: Bool { get }
    /// The paths of the databases open to agents now: open, with their switch "Agents may use this database" on.
    var agentOpenDatabases: [String] { get }
    /// How many databases that may serve agents are closed: in the list, noted on this Mac as having their switch on when
    /// last open, and not open now. Only ever a reason to wait, never a reason to serve. Zero while PasswordPie is locked
    /// means no database on this Mac is known to serve agents: nothing waits, and no unlock is asked for.
    var agentLockedDatabases: Int { get }
    /// The database at `path` is decrypted now, whatever its switch says. Tells a database that closed from one whose
    /// switch was turned off.
    func agentDatabaseIsOpen(_ path: String) -> Bool
    /// The items shared with agents in every database open to agents, without the Recycle Bin, each with its database.
    func agentSharedItems() -> [AgentItem]
    /// The bytes of one field or attachment of a shared item, read from its own database while that is open to agents and
    /// the item is still shared there. Nil otherwise, or when it has none.
    func agentSecret(_ item: AgentItem, field: AgentField) -> Data?
    /// The name the owner knows the database at `path` by, for the approval window's rows. Never sent to an agent.
    func agentDatabaseName(_ path: String) -> String
    /// Non-trashed, non-wallet items matching a website domain across open agent-enabled databases
    /// (including items not listed by `list`). Used for on-demand domain requests.
    func agentItems(matchingSite site: String) -> [AgentItem]
    /// The bytes of one field or attachment of an item resolved via on-demand domain lookup, read from its own
    /// database while that database is open to agents and the item is still present and not trashed.
    func agentSiteSecret(_ item: AgentItem, field: AgentField) -> Data?
    /// Username preview of an item for the owner's approval prompt (never returned to an agent without approval).
    func agentUsername(_ item: AgentItem) -> String?
}

public extension AgentVault {
    func agentItems(matchingSite site: String) -> [AgentItem] { [] }
    func agentSiteSecret(_ item: AgentItem, field: AgentField) -> Data? { agentSecret(item, field: field) }
    func agentUsername(_ item: AgentItem) -> String? { nil }
}

/// One secret of a request, resolved.
public struct AgentResolvedSecret: Equatable, Sendable {
    public var item: AgentItem
    public var field: AgentField
    public var delivery: AgentDelivery
    /// The environment variable, for `env` and `file`.
    public var name: String?
    /// The reference as the agent typed it.
    public var ref: String
    /// True when resolved via an on-demand website domain lookup (`pp://site/<domain>`).
    public var viaSiteLookup: Bool = false
    /// The normalized domain used when `viaSiteLookup` is true.
    public var siteDomain: String? = nil

    /// For the activity log: "Developer/App Store Connect API key › attachment AuthKey.p8".
    public var logLabel: String {
        let place = item.folder.isEmpty ? item.title : item.folderText + "/" + item.title
        return "\(place) › \(field.label)"
    }

    public var deliveryLabel: String {
        switch delivery {
        case .env: return "env \(name ?? "")"
        case .file: return "file \(name ?? "")"
        case .stdin: return "stdin"
        case .shown: return "shown"
        case .fill: return "fill"
        case .compare: return "compare"
        case .save: return "save"
        }
    }
}

/// Everything a standing permission could be matched against.
public struct AgentGrantQuery: Sendable {
    var canGrant: Bool {
        (kind == .login || kind == .use) && secrets.allSatisfy { !$0.item.isWallet && !$0.field.isWalletMaterial }
    }

    public var caller: AgentCaller
    public var kind: AgentRequestKind
    /// The agent can end up with the value (a read, or masking off). Never covered or recorded by a standing permission.
    public var raw: Bool
    /// The resolved path of what the command runs, and the command as typed. From the tool: a claim, checked by the grant
    /// store against the file itself.
    public var program: String?
    public var argv: [String]
    public var secrets: [AgentResolvedSecret]
    /// What the tool sets in the command's environment besides the secrets: each name with the SHA-256 of its value
    /// (`AgentRequest.added`). Nil when the request did not say.
    public var added: [String: String]?
    /// Names this request, so what the grant store worked out when the window opened is what a lasting choice records.
    public var id = UUID()
    /// `login`: the site the fill is bound to ("github.com"). A login grant is bound to it instead of a program.
    public var site: String?
    /// `login`: the form is sent after the fill (`--submit`). A grant for filling does not cover it.
    public var submit = false

    public init(
        caller: AgentCaller, kind: AgentRequestKind, raw: Bool, program: String?, argv: [String], secrets: [AgentResolvedSecret],
        added: [String: String]? = [:]
    ) {
        self.caller = caller
        self.kind = kind
        self.raw = raw
        self.program = program
        self.argv = argv
        self.secrets = secrets
        self.added = added
    }
}

/// Standing permissions. `NoAgentGrants` never grants; the app's store keeps real ones in the database (docs/AGENTS.md,
/// "Standing permissions").
@MainActor
public protocol AgentGrantStore: AnyObject {
    /// The description of the standing permission that covers every secret of `query` ("7 days, this project"), or nil
    /// to ask. Never called for a raw request.
    func grant(covering query: AgentGrantQuery) -> String?
    /// The standing permissions that apply to this agent and project, described, for `status`.
    func grants(for caller: AgentCaller) -> [String]
    /// True when a standing permission covers `item` for this agent and project, for `list`.
    func covers(_ item: AgentItem, for caller: AgentCaller) -> Bool
    /// The owner allowed `query` in the approval window with `decision`. Where a lasting choice is recorded: returns the
    /// new standing permission's description, or nil when none was made. Never called for a raw request.
    @discardableResult
    func approved(_ query: AgentGrantQuery, decision: AgentApprovalDecision) -> String?
    /// Whether the window may offer a lasting choice for `query`, and if not, why. Never called for a raw request.
    func lastingChoice(for query: AgentGrantQuery) -> AgentLastingChoice
    /// What a lasting choice for `query` would be bound to and what not, in one line for the window. Asked after
    /// `lastingChoice(for:)`; nil when none is offered.
    func lastingScope(for query: AgentGrantQuery) -> String?
}

public extension AgentGrantStore {
    func lastingChoice(for query: AgentGrantQuery) -> AgentLastingChoice { .notOffered }
    func lastingScope(for query: AgentGrantQuery) -> String? { nil }
}

@MainActor
public final class NoAgentGrants: AgentGrantStore {
    public init() {}
    public func grant(covering query: AgentGrantQuery) -> String? { nil }
    public func grants(for caller: AgentCaller) -> [String] { [] }
    public func covers(_ item: AgentItem, for caller: AgentCaller) -> Bool { false }
    public func approved(_ query: AgentGrantQuery, decision: AgentApprovalDecision) -> String? { nil }
}

/// One row of the approval window: a secret, never its value.
public struct AgentApprovalRow: Equatable, Sendable {
    public var title: String
    public var folder: String
    /// "password", "field Key ID", "attachment AuthKey.p8".
    public var field: String
    public var delivery: AgentDelivery
    public var name: String?
    /// Shorter than `AgentConstants.minimumMaskedLength`: the command's output is not masked for it.
    public var tooShortToMask: Bool
    /// `login`: the account's username, shown so the owner can tell two accounts of a site apart.
    public var username: String? = nil
    /// `login`: what happens with the two-step code, when the item has one.
    public var note: String? = nil
    /// The item the secret is a field of. The window draws the rows of one item together: a request for many secrets is
    /// a short list of items, each opening to its fields.
    public var item: UUID? = nil
    /// The name of the item's database, only when the window's rows come from more than one (`naming`).
    public var database: String? = nil
}

/// Details shown when an agent exceeds the website domain lookup rate limit and the request is suspended.
public struct AgentDomainRateLimitInfo: Equatable, Sendable {
    public var requestCount: Int
    public var windowSeconds: Int
    public var recentDomains: [String]
    public var currentDomain: String
    public var nextAllowance: Int

    public init(requestCount: Int, windowSeconds: Int, recentDomains: [String], currentDomain: String, nextAllowance: Int) {
        self.requestCount = requestCount
        self.windowSeconds = windowSeconds
        self.recentDomains = recentDomains
        self.currentDomain = currentDomain
        self.nextAllowance = nextAllowance
    }
}

public struct AgentApprovalPrompt: Equatable, Sendable {
    public var id: UUID
    public var kind: AgentRequestKind
    /// The agent will see the value: "Show to Agent", never covered by a standing permission.
    public var raw: Bool
    public var agent: String
    public var signature: String
    public var agentPID: Int32?
    /// The terminal or app the agent runs in, when the chain shows one.
    public var startedIn: String?
    public var command: String?
    /// The resolved path of what the command runs, as the tool found it on the PATH.
    public var program: String?
    public var project: String
    /// The agent's `--reason`: its claim, shown in quotes and never reworded.
    public var reason: String?
    public var rows: [AgentApprovalRow]
    /// `login`: the site ("github.com"), the browser and profile, and whether the form is sent after the fill. With more
    /// than one row the owner picks exactly one.
    public var site: String? = nil
    public var browser: String? = nil
    public var submit: Bool = false
    /// `login`, when a standing permission's fill went nowhere: the page's path, and the line on why the owner is asked.
    public var page: String? = nil
    public var pageNote: String? = nil
    /// Whether "Allow for 7 days ▾" is offered beside Allow Once. Whether Premium is here is the app's own check, not
    /// the prompt's.
    public var lasting: AgentLastingChoice = .notOffered
    /// Under the lasting choice: what a standing permission for this command is bound to, and what it is not ("…bound to
    /// npm, the content of package.json… Not bound: the scripts package.json runs").
    public var lastingScope: String? = nil
    /// A secondary detail on how the request came: "through MCP; the client says it is “claude-code 2.1”". The agent's
    /// name above is always the process tree's, never the MCP client's own word.
    public var via: String? = nil
    /// `check`: the folder whose files the secrets are compared with, as the tool named it.
    public var folder: String? = nil
    /// Kernel-derived verification: true only when the calling agent process is developer-signed and not an interpreter.
    public var isVerified: Bool = false
    /// Present when `kind == .domainRateLimit`: describes the suspended burst of domain lookups.
    public var rateLimit: AgentDomainRateLimitInfo? = nil
    /// True when multiple accounts matched a website domain lookup and the owner picks exactly one account.
    public var picksOneAccount: Bool = false
}

public enum AgentApprovalDecision: Equatable, Sendable {
    case deny
    /// The rows the owner left ticked, by index. Confirmed with Touch ID or the login password.
    case allow(Set<Int>)
    /// Allowed, and the same request needs no window for `length` (a standing permission; longer than the agent session
    /// is Premium). Confirmed the same.
    case allowLasting(Set<Int>, AgentGrantLength)
    /// The window went away without an answer: the broker withdrew it, or the vault locked.
    case dismissed
    /// Decide Later, in a save's window: the owner leaves it waiting in Preferences > Agents. Anywhere else, as `dismissed`.
    case later
}

/// Draws the approval window. The app's shows it over whatever is in front and asks for Touch ID on Allow.
@MainActor
public protocol AgentApprover: AnyObject {
    func present(_ prompt: AgentApprovalPrompt) async -> AgentApprovalDecision
    /// Closes the window for `id` (timed out, or the vault locked). `present` then returns `.dismissed`.
    func withdraw(_ id: UUID)
}

/// A request waiting for the owner to unlock, for the lock screen's line and the anchored review panel.
public struct AgentWaiting: Equatable, Sendable {
    public var agent: String
    public var count: Int
    public var deadline: Date?
    public var isVerified: Bool

    public init(agent: String, count: Int, deadline: Date? = nil, isVerified: Bool = false) {
        self.agent = agent
        self.count = count
        self.deadline = deadline
        self.isVerified = isVerified
    }

    /// "Claude Code is waiting for 2 secrets."
    public static func lockScreenLine(_ waiting: [AgentWaiting]) -> String? {
        guard let first = waiting.first else { return nil }
        let count = waiting.filter { $0.agent == first.agent }.reduce(0) { $0 + $1.count }
        let agents = Set(waiting.map(\.agent)).count
        let secrets = count == 1 ? "1 secret" : "\(count) secrets"
        if agents == 1 { return "\(first.agent) is waiting for \(secrets)." }
        let total = waiting.reduce(0) { $0 + $1.count }
        return "\(agents) agents are waiting for \(total == 1 ? "1 secret" : "\(total) secrets")."
    }
}

/// After 3 denials in 10 minutes, one agent session gets `too-many-requests` without a prompt for 10 minutes. The same
/// count is kept for the agent program across its sessions: a new session of a blocked program gets no window either.
/// A session is a process the agent can start again, and so is a path: the count is kept under what a new copy cannot
/// change. That is the signature of a program that has one of its own, and the name of a known agent that has none
/// or runs on an interpreter, wherever it runs from. Every other caller (no agent, a program that is not signed, an
/// interpreter running anything but a known agent's script) is counted as one program.
public struct DenialLimiter: Sendable {
    public static let denials = 3
    public static let window: TimeInterval = 600
    public static let block: TimeInterval = 600

    private var recent: [String: [Date]] = [:]
    private var blockedUntil: [String: Date] = [:]

    public init() {}

    public func isBlocked(_ session: String, now: Date) -> Bool {
        guard let until = blockedUntil[session] else { return false }
        return now < until
    }

    /// The key the agent program's denials are counted under. A session key starts with "agent:" or "session:".
    static func programKey(_ caller: AgentCaller) -> String {
        guard let agent = caller.agent, agent.holdsLongGrants else { return "program, not told apart" }
        if agent.isSigned, agent.interpreter == nil { return "program:\(agent.identity)" }
        return "program named:\(agent.name)"
    }

    /// No window for this caller: its session is blocked, or its agent program is.
    public func blocksPrompt(for caller: AgentCaller, now: Date) -> Bool {
        isBlocked(caller.sessionKey, now: now) || isBlocked(Self.programKey(caller), now: now)
    }

    /// A denial counts for the session and for the agent program.
    public mutating func recordDenial(by caller: AgentCaller, now: Date) {
        recordDenial(caller.sessionKey, now: now)
        recordDenial(Self.programKey(caller), now: now)
    }

    public mutating func recordDenial(_ session: String, now: Date) {
        // Forget sessions whose block ended and whose denials are old: session keys are unique per agent process.
        blockedUntil = blockedUntil.filter { now < $0.value }
        recent = recent.filter { $0.value.contains { now.timeIntervalSince($0) < Self.window } }
        var list = (recent[session] ?? []).filter { now.timeIntervalSince($0) < Self.window }
        list.append(now)
        if list.count >= Self.denials {
            blockedUntil[session] = now.addingTimeInterval(Self.block)
            list = []
        }
        recent[session] = list
    }
}

@MainActor
public final class VaultBroker {
    public let vault: AgentVault
    public let approver: AgentApprover
    public let grants: AgentGrantStore
    public let activity: AgentActivityLogging
    /// The browser side of `login`. Without it a login answers `usage`.
    public var logins: AgentBrowserLogins?
    public var wallets: WalletSigningBroker?
    var walletPrompts: Set<UUID> = []
    /// Reads a folder of dotenv files for `check`. Without it a check answers `usage`.
    public var folders: AgentFolderReader?
    /// Keeps `save` proposals and writes the ones the owner saves. Without it a save answers `usage`.
    public var saves: AgentSaveStore?
    /// Records a request nobody answered for the owner's other Macs (docs/WAITING_REQUESTS.md). Without it, or while
    /// this Mac's setting is off, such a request answers `timeout`.
    public var waitingRequests: WaitingRequests?
    /// This Mac, as a proposal records where it was made (`AgentMacIdentity`).
    public var mac: String = AgentMacIdentity.current
    /// Agent access is on (Preferences > Agents).
    public var isEnabled: () -> Bool
    /// Crypto payment requests from agents are allowed (Preferences > Agents > Crypto payments).
    public var isWalletPaymentsEnabled: () -> Bool = { true }
    /// The Mac keeps its one open database unlocked with nobody at it ("Keep unlocked while this Mac is awake" in force): a
    /// save with a value is kept waiting at once, with no window.
    public var isUnattended: () -> Bool = { false }
    public var clock: () -> Date = Date.init
    public var approvalSeconds: TimeInterval = AgentConstants.approvalSeconds
    /// Called when a request starts waiting for an unlock: the app shows its lock screen.
    public var onNeedsUnlock: (() -> Void)?
    /// The requests waiting for an unlock changed.
    public var onWaitingChanged: (([AgentWaiting]) -> Void)?

    public private(set) var waiting: [UUID: AgentWaiting] = [:] {
        didSet { onWaitingChanged?(Array(waiting.values)) }
    }

    var limiter = DenialLimiter()
    var domainLimiter = DomainRequestLimiter()
    /// Approved `passwordpie_save` commands whose output has not come yet.
    var saveTickets = SaveTickets()
    private var stateWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var busySessions: Set<String> = []
    private var sessionQueues: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Approval windows are open for at most this many requests at once, whatever their sessions: the rest wait their
    /// turn in the order they came.
    public static let maxWindows = 3
    private var windowTurns = 0
    private var windowQueue: [CheckedContinuation<Void, Never>] = []

    public init(vault: AgentVault, approver: AgentApprover, grants: AgentGrantStore, activity: AgentActivityLogging, isEnabled: @escaping () -> Bool) {
        self.vault = vault
        self.approver = approver
        self.grants = grants
        self.activity = activity
        self.isEnabled = isEnabled
    }

    /// Something agents depend on changed: requests waiting look again. `voidingApprovals` when a database left the set
    /// open to agents or another default database for agent saves was chosen: a lock to agents, as a lock is.
    public func vaultStateChanged(voidingApprovals: Bool = false) {
        // What was approved before a lock is not written into an item without the owner seeing it again.
        if voidingApprovals || vault.agentVaultLocked || !isEnabled() {
            saveTickets.voidAll()
            withdrawWalletPrompts()
        } else if !isWalletPaymentsEnabled() {
            withdrawWalletPrompts()
        } else {
            wallets?.revalidate()
        }
        let waiters = stateWaiters
        stateWaiters = [:]
        for waiter in waiters.values { waiter.resume() }
    }

    private func withdrawWalletPrompts() {
        for id in walletPrompts { wallets?.withdraw(id) }
        walletPrompts.removeAll()
    }

    public func handle(_ request: AgentRequest, from caller: AgentCaller) async -> AgentResponse {
        guard isEnabled() else {
            let answer = AgentResponse.error(.accessOff, id: request.id)
            if request.type == .walletRead || request.type == .walletSign {
                logWallet(request, caller: caller, answer: answer)
            }
            return answer
        }
        switch request.type {
        case .walletRead, .walletSign:
            return await wallet(request, caller: caller)
        case .hello:
            var answer = AgentResponse(type: "hello", id: request.id)
            answer.version = AgentConstants.protocolVersion
            answer.locked = vault.agentVaultLocked
            answer.access = true
            return answer
        case .status:
            var answer = AgentResponse(type: "status", id: request.id)
            answer.status = AgentStatusInfo(
                locked: vault.agentVaultLocked,
                access: true,
                agent: "\(caller.agentName) (\(caller.signatureText))",
                project: caller.project,
                grants: vault.agentVaultLocked ? [] : grants.grants(for: caller),
                proposals: vault.agentVaultLocked || saves == nil ? nil : proposalLines(for: caller),
                requests: vault.agentVaultLocked ? nil : waitingRequests?.lines(for: caller)
            )
            return answer
        case .list:
            return await list(request, caller: caller)
        case .use, .read:
            return await use(request, caller: caller)
        case .login:
            return await login(request, caller: caller)
        case .check:
            return await check(request, caller: caller)
        case .save:
            return await save(request, caller: caller)
        case .argument:
            return argument(request, caller: caller)
        case .domainRateLimit:
            return .error(.usage, id: request.id)
        }
    }

    // MARK: Domain lookup rate limiting

    /// Enforces the anti-probing sliding-window rate limit BEFORE checking whether any account exists for `domains`.
    /// When the limit is exceeded, suspends the request (serialized per agent program) and asks the owner whether
    /// to allow or deny. Returns nil when the request may proceed, or an error response when denied / blocked / timed out.
    func gateDomainLookup(domains: [String], request: AgentRequest, caller: AgentCaller) async -> AgentResponse? {
        let now = clock()
        let items = domains.map { "site:\($0)" }
        func rateLimitRefusal(now: Date) -> AgentResponse? {
            if limiter.blocksPrompt(for: caller, now: now) {
                log(request, caller: caller, outcome: .tooManyRequests, items: items, delivery: ["domain rate limit"])
                return .error(.tooManyRequests, id: request.id)
            }
            if domainLimiter.isDeniedCooldown(for: caller, now: now) {
                log(request, caller: caller, outcome: .tooManyRequests, items: items, delivery: ["domain rate limit"])
                var answer = AgentResponse.error(.tooManyRequests, id: request.id)
                answer.detail = "Website account requests from this agent are temporarily paused after a denial. Wait a minute before trying again."
                return answer
            }
            return nil
        }
        if let blocked = rateLimitRefusal(now: now) { return blocked }
        let recorded = domainLimiter.record(domains: domains, by: caller, now: now)
        guard recorded.trigger != nil else {
            return nil
        }
        // Serialize rate-limit prompts per agent program so concurrent sessions from the same agent cannot
        // open multiple simultaneous rate-limit prompts or race Allow against Deny.
        let gateKey = "domain-rate:\(DenialLimiter.programKey(caller))"
        await acquire(gateKey)
        defer { release(gateKey) }
        if Task.isCancelled {
            log(request, caller: caller, outcome: .timedOut, items: items, delivery: ["domain rate limit"])
            return .error(.timeout, id: request.id)
        }
        guard isEnabled() else {
            log(request, caller: caller, outcome: .accessOff, items: items, delivery: ["domain rate limit"])
            return .error(.accessOff, id: request.id)
        }
        if vault.agentVaultLocked {
            log(request, caller: caller, outcome: .locked, items: items, delivery: ["domain rate limit"])
            return .error(.locked, id: request.id)
        }
        let afterWaitNow = clock()
        if let blocked = rateLimitRefusal(now: afterWaitNow) { return blocked }
        guard let trigger = domainLimiter.checkAfterWait(
            domains: domains, recordedEpoch: recorded.epoch, for: caller, now: afterWaitNow
        ) else {
            return nil
        }
        let prompt = AgentApprovalPrompt(
            id: UUID(),
            kind: .domainRateLimit,
            raw: false,
            agent: caller.agentName,
            signature: caller.signatureText,
            agentPID: caller.agent?.pid,
            startedIn: Self.startedIn(caller),
            command: Self.commandText(request.argv),
            program: request.program,
            project: caller.project,
            reason: request.reason.flatMap { $0.isEmpty ? nil : $0 },
            rows: [],
            site: trigger.currentDomain,
            via: Self.viaText(request),
            isVerified: Self.isVerifiedCaller(caller),
            rateLimit: AgentDomainRateLimitInfo(
                requestCount: trigger.count,
                windowSeconds: trigger.windowSeconds,
                recentDomains: trigger.recentDomains,
                currentDomain: trigger.currentDomain,
                nextAllowance: DomainRequestLimiter.maxRequests
            )
        )
        let decision = await ask(prompt)
        switch decision {
        case .allow, .allowLasting:
            guard isEnabled() else {
                log(request, caller: caller, outcome: .accessOff, items: items, delivery: ["domain rate limit"])
                return .error(.accessOff, id: request.id)
            }
            domainLimiter.allowBurst(for: caller, now: clock())
            log(request, caller: caller, outcome: .allowedOnce, items: items, delivery: ["domain rate limit"])
            return nil
        case .deny:
            let denyNow = clock()
            limiter.recordDenial(by: caller, now: denyNow)
            domainLimiter.recordDenial(for: caller, now: denyNow)
            log(request, caller: caller, outcome: .denied, items: items, delivery: ["domain rate limit"])
            return .error(.denied, id: request.id)
        case .dismissed, .later:
            let code: AgentErrorCode = !isEnabled() ? .accessOff : (vault.agentVaultLocked ? .locked : .timeout)
            log(request, caller: caller, outcome: Self.outcome(code), items: items, delivery: ["domain rate limit"])
            return .error(code, id: request.id)
        }
    }

    // MARK: Argument watch

    /// A value a run handed out appeared on a command line under it. One activity line; nothing is answered or looked up,
    /// and the vault may be locked by now. The notice only adds a line, so a forged one can do no more than that.
    private func argument(_ request: AgentRequest, caller: AgentCaller) -> AgentResponse {
        let secrets = request.secrets ?? []
        guard !secrets.isEmpty, let program = request.program, !program.isEmpty else {
            log(request, caller: caller, outcome: .usage, items: [], delivery: [])
            return .error(.usage, id: request.id)
        }
        log(request, caller: caller, outcome: .argumentSeen, items: secrets.map(\.ref), delivery: secrets.map { secret in
            switch secret.delivery {
            case .env: return "env \(secret.name ?? "")"
            case .file: return "file \(secret.name ?? "")"
            case .stdin: return "stdin"
            case .shown: return "shown"
            case .fill: return "fill"
            case .compare: return "compare"
            case .save: return "save"
            }
        })
        return AgentResponse(type: request.type.rawValue, id: request.id)
    }

    // MARK: list

    private func list(_ request: AgentRequest, caller: AgentCaller) async -> AgentResponse {
        guard await waitForUnlock(request, caller: caller, count: 0) else {
            log(request, caller: caller, outcome: .locked, items: [], delivery: [])
            return .error(.locked, id: request.id)
        }
        let found = AgentResolver.search(request.query, in: vault.agentSharedItems())
        var answer = AgentResponse(type: "list", id: request.id)
        answer.items = found.map { $0.listed(covered: grants.covers($0, for: caller)) }
        log(request, caller: caller, outcome: .listed, items: found.map { AgentReference.path(folder: $0.folder, title: $0.title) }, delivery: [])
        return answer
    }

    // MARK: use and read

    private func use(_ request: AgentRequest, caller: AgentCaller) async -> AgentResponse {
        let asked = request.secrets ?? []
        var references: [AgentReference] = []
        for secret in asked {
            guard let reference = try? AgentReference(secret.ref) else {
                log(request, caller: caller, outcome: .usage, items: [secret.ref], delivery: [])
                return .error(.usage, id: request.id, ref: secret.ref)
            }
            references.append(reference)
        }
        guard !asked.isEmpty, request.type != .read || asked.count == 1,
              asked.allSatisfy({ [.env, .file, .stdin, .shown].contains($0.delivery) }) else {
            log(request, caller: caller, outcome: .usage, items: [], delivery: [])
            return .error(.usage, id: request.id)
        }
        let raw = request.isRaw
        if limiter.isBlocked(caller.sessionKey, now: clock()) {
            log(request, caller: caller, outcome: .tooManyRequests, items: asked.map(\.ref), delivery: [])
            return .error(.tooManyRequests, id: request.id)
        }
        let siteDomains = references.compactMap(\.siteDomain)
        if !siteDomains.isEmpty {
            // Syntactic check BEFORE touching the vault: a request using `pp://site/<domain>` may target only
            // one website domain and cannot mix other references, closing sentinel-ref and multi-account oracles.
            guard Set(siteDomains).count == 1, siteDomains.count == references.count else {
                log(request, caller: caller, outcome: .usage, items: asked.map(\.ref), delivery: [])
                var refusal = AgentResponse.error(.usage, id: request.id, ref: asked.first?.ref)
                refusal.detail = "Request one website domain at a time with pp://site/<domain> without mixing other references."
                return refusal
            }
            guard await waitForUnlock(request, caller: caller, count: asked.count) else {
                log(request, caller: caller, outcome: .locked, items: asked.map(\.ref), delivery: [])
                return .error(.locked, id: request.id)
            }
            if let blocked = await gateDomainLookup(domains: [siteDomains[0]], request: request, caller: caller) {
                return blocked
            }
        }
        let resolution: UseResolution
        switch await resolveWaiting(request, caller: caller, asked, references) {
        case .success(let found):
            resolution = found
        case .failure(let failure) where failure.code == .locked:
            log(request, caller: caller, outcome: .locked, items: asked.map(\.ref), delivery: [])
            return .error(.locked, id: request.id)
        case .failure(let failure):
            log(request, caller: caller, outcome: Self.outcome(failure.code), items: [failure.ref], delivery: [])
            var refusal = AgentResponse.error(failure.code, id: request.id, ref: failure.ref, refs: failure.refs)
            refusal.detail = failure.detail
            return refusal
        }
        if case .pickAccount(let domain, let candidates, let siteAsked) = resolution {
            return await usePickingSiteAccount(
                request, caller: caller, domain: domain, candidates: candidates, siteAsked: siteAsked, raw: raw
            )
        }
        guard case .resolved(let resolved) = resolution else { return .error(.usage, id: request.id) }
        let sharedIDs = Set(vault.agentSharedItems().map { "\($0.database)\u{0}\($0.id.uuidString)" })
        let hasUnlistedSiteItem = resolved.contains { secret in
            secret.viaSiteLookup && !sharedIDs.contains("\(secret.item.database)\u{0}\(secret.item.id.uuidString)")
        }
        // The answer must fit one frame, encoded as it would be sent with everything allowed. Said before anyone is asked,
        // not after the owner approved. The values stay in this process.
        if AgentCoding.encode(answer(request, resolved: resolved, selected: Set(resolved.indices), by: Self.longestBy)).count + 4 > BridgeFrame.maxLength {
            log(request, caller: caller, outcome: .usage, items: resolved.map(\.logLabel), delivery: [])
            var refusal = AgentResponse.error(.usage, id: request.id, ref: resolved.first?.ref)
            refusal.detail = "The values asked for are too large to hand over (an answer is at most 1 MiB)."
            return refusal
        }
        let query = AgentGrantQuery(
            caller: caller, kind: request.type, raw: raw, program: request.program, argv: request.argv ?? [], secrets: resolved, added: request.added
        )
        await expireWaitingRequests()
        if !raw, !hasUnlistedSiteItem, let grant = grants.grant(covering: query) {
            return deliver(request, caller: caller, resolved: resolved, selected: Set(resolved.indices), outcome: .allowedByGrant, grant: grant)
        }
        // A one-use approval given on another Mac, used up before the values leave.
        if !raw, !hasUnlistedSiteItem, let waitingRequests, case .bound(let binding) = query.programVerdict, let once = await waitingRequests.useOneUse(query, binding: binding) {
            return deliver(
                request, caller: caller, resolved: resolved, selected: Set(resolved.indices), outcome: .allowedByGrant,
                grant: "once, approved on \(once.answer?.macName ?? "another Mac")"
            )
        }

        // One prompt at a time per agent session, and a few at once in all; a request past that waits its turn.
        await acquire(caller.sessionKey)
        defer { release(caller.sessionKey) }
        // The tool hung up while this waited its turn: nobody would get the answer.
        if Task.isCancelled {
            log(request, caller: caller, outcome: .timedOut, items: resolved.map(\.logLabel), delivery: [])
            return .error(.timeout, id: request.id)
        }
        if limiter.blocksPrompt(for: caller, now: clock()) {
            log(request, caller: caller, outcome: .tooManyRequests, items: resolved.map(\.logLabel), delivery: [])
            return .error(.tooManyRequests, id: request.id)
        }
        if let code = unreachable(resolved) {
            log(request, caller: caller, outcome: Self.outcome(code), items: resolved.map(\.logLabel), delivery: [])
            return .error(code, id: request.id)
        }
        var prompt = makePrompt(request, caller: caller, resolved: resolved, raw: raw)
        if !raw, !hasUnlistedSiteItem {
            prompt.lasting = grants.lastingChoice(for: query)
            prompt.lastingScope = grants.lastingScope(for: query)
        }
        // What the command is bound to as the window opens: what a record for the owner's other Macs would carry.
        let shown: AgentProgramVerdict? = !raw && !hasUnlistedSiteItem && request.type == .use && waitingRequests != nil ? query.programVerdict : nil
        let (decision, nobodyAnswered) = await askTimed(prompt)
        // Unticking everything and allowing is a denial.
        let allowed: Set<Int>
        switch decision {
        case .allow(let selected), .allowLasting(let selected, _): allowed = selected
        case .deny, .dismissed, .later: allowed = []
        }
        if decision == .dismissed || decision == .later {
            // Withdrawn because a database it named closed (locked) or was switched off (not-available); else nobody answered.
            let code = unreachable(resolved) ?? (vault.agentVaultLocked ? .locked : .timeout)
            // The window was up its full 2 minutes: the request may be passed to the owner's other Macs.
            if code == .timeout, nobodyAnswered, decision == .dismissed, !hasUnlistedSiteItem {
                return await passToOtherMacs(request, caller: caller, query: query, resolved: resolved, prompt: prompt, shown: shown)
            }
            log(request, caller: caller, outcome: Self.outcome(code), items: resolved.map(\.logLabel), delivery: resolved.map(\.deliveryLabel))
            return .error(code, id: request.id)
        }
        if allowed.isEmpty {
            limiter.recordDenial(by: caller, now: clock())
            // Deny here also rejects the waiting record of the same request, as the owner's rejection.
            var rejected: String?
            if let waitingRequests, case .bound(let binding)? = shown {
                rejected = await waitingRequests.denied(subject: Self.ask(for: query, binding: binding, mac: waitingRequests.mac).subject)
            }
            log(request, caller: caller, outcome: .denied, items: resolved.map(\.logLabel), delivery: resolved.map(\.deliveryLabel), requestID: rejected)
            return .error(.denied, id: request.id)
        }
        let selected = allowed
        // What was approved must still be there, in a database open to agents and still valid, after the wait.
        let approved = resolved.indices.filter { selected.contains($0) }
        if let code = unreachable(approved.map { resolved[$0] }) {
            log(request, caller: caller, outcome: Self.outcome(code), items: resolved.map(\.logLabel), delivery: [])
            return .error(code, id: request.id)
        }
        if let gone = approved.first(where: { !stillAvailableAfterApproval(resolved[$0]) || secretBytes(for: resolved[$0]) == nil }) {
            log(request, caller: caller, outcome: .notAvailable, items: [resolved[gone].ref], delivery: [])
            return .error(.notAvailable, id: request.id, ref: resolved[gone].ref)
        }
        if AgentCoding.encode(answer(request, resolved: resolved, selected: selected, by: Self.longestBy)).count + 4 > BridgeFrame.maxLength {
            log(request, caller: caller, outcome: .usage, items: resolved.map(\.logLabel), delivery: [])
            return .error(.usage, id: request.id, ref: resolved.first?.ref)
        }
        // Re-check listed status right before persisting any standing permission (prevents TOCTOU if unshared during wait).
        let liveSharedKeys = Set(vault.agentSharedItems().map { "\($0.database)\u{0}\($0.id.uuidString)" })
        let allApprovedStillListed = approved.allSatisfy {
            let item = resolved[$0].item
            return liveSharedKeys.contains("\(item.database)\u{0}\(item.id.uuidString)")
        }
        // A raw approval or unlisted site item is never a standing permission's start.
        let started = (raw || hasUnlistedSiteItem || !allApprovedStillListed) ? nil : grants.approved(query, decision: decision)
        let outcome: AgentOutcome = raw ? .shown : (started == nil ? .allowedOnce : .allowedAndGranted)
        return deliver(request, caller: caller, resolved: resolved, selected: selected, outcome: outcome, grant: started, by: "once")
    }

    /// Handles `run` / `read` when a website domain (`pp://site/<domain>`) matches multiple accounts.
    /// Presents all matching accounts in the approval prompt so the owner picks one without leaking unlisted account info.
    private func usePickingSiteAccount(
        _ request: AgentRequest, caller: AgentCaller, domain: String, candidates: [AgentItem],
        siteAsked: [(secret: AgentSecretRequest, field: AgentField)], raw: Bool
    ) async -> AgentResponse {
        await acquire(caller.sessionKey)
        defer { release(caller.sessionKey) }
        if Task.isCancelled {
            log(request, caller: caller, outcome: .timedOut, items: siteAsked.map(\.secret.ref), delivery: [])
            return .error(.timeout, id: request.id)
        }
        if limiter.blocksPrompt(for: caller, now: clock()) {
            log(request, caller: caller, outcome: .tooManyRequests, items: siteAsked.map(\.secret.ref), delivery: [])
            return .error(.tooManyRequests, id: request.id)
        }
        var allResolved: [AgentResolvedSecret] = []
        var accountRanges: [Range<Int>] = []
        for candidate in candidates {
            let start = allResolved.count
            for entry in siteAsked {
                allResolved.append(AgentResolvedSecret(
                    item: candidate, field: entry.field, delivery: entry.secret.delivery,
                    name: entry.secret.name, ref: entry.secret.ref, viaSiteLookup: true, siteDomain: domain
                ))
            }
            accountRanges.append(start..<allResolved.count)
        }
        if let code = unreachable(allResolved) {
            log(request, caller: caller, outcome: Self.outcome(code), items: siteAsked.map(\.secret.ref), delivery: [])
            return .error(code, id: request.id)
        }
        var rows: [AgentApprovalRow] = []
        for secret in allResolved {
            let length = secretBytes(for: secret)?.count ?? 0
            rows.append(AgentApprovalRow(
                title: secret.item.title,
                folder: secret.item.folderText,
                field: secret.field.label,
                delivery: raw ? .shown : secret.delivery,
                name: secret.name,
                tooShortToMask: !raw && length < AgentConstants.minimumMaskedLength,
                username: vault.agentUsername(secret.item),
                item: secret.item.id
            ))
        }
        let prompt = AgentApprovalPrompt(
            id: UUID(),
            kind: request.type,
            raw: raw,
            agent: caller.agentName,
            signature: caller.signatureText,
            agentPID: caller.agent?.pid,
            startedIn: Self.startedIn(caller),
            command: Self.commandText(request.argv),
            program: request.program,
            project: caller.project,
            reason: request.reason.flatMap { $0.isEmpty ? nil : $0 },
            rows: naming(rows, allResolved.map(\.item.database)),
            site: domain,
            via: Self.viaText(request),
            isVerified: Self.isVerifiedCaller(caller),
            picksOneAccount: true
        )
        let decision = await ask(prompt)
        let selected: Set<Int>
        switch decision {
        case .allow(let picked), .allowLasting(let picked, _): selected = picked
        case .deny:
            limiter.recordDenial(by: caller, now: clock())
            log(request, caller: caller, outcome: .denied, items: siteAsked.map(\.secret.ref), delivery: [])
            return .error(.denied, id: request.id)
        case .dismissed, .later:
            let code = unreachable(allResolved) ?? (vault.agentVaultLocked ? .locked : .timeout)
            log(request, caller: caller, outcome: Self.outcome(code), items: siteAsked.map(\.secret.ref), delivery: [])
            return .error(code, id: request.id)
        }
        guard !selected.isEmpty else {
            limiter.recordDenial(by: caller, now: clock())
            log(request, caller: caller, outcome: .denied, items: siteAsked.map(\.secret.ref), delivery: [])
            return .error(.denied, id: request.id)
        }
        // Exactly one account's range must contain all selected rows.
        guard let matchingAccountIndex = accountRanges.firstIndex(where: { range in
            selected.allSatisfy { range.contains($0) }
        }) else {
            log(request, caller: caller, outcome: .usage, items: siteAsked.map(\.secret.ref), delivery: [])
            return .error(.usage, id: request.id)
        }
        let range = accountRanges[matchingAccountIndex]
        let chosenResolved = Array(allResolved[range])
        let localSelected = Set(selected.map { $0 - range.lowerBound })
        let approved = chosenResolved.indices.filter { localSelected.contains($0) }
        if let code = unreachable(approved.map { chosenResolved[$0] }) {
            log(request, caller: caller, outcome: Self.outcome(code), items: chosenResolved.map(\.logLabel), delivery: [])
            return .error(code, id: request.id)
        }
        if let gone = approved.first(where: { !stillAvailableAfterApproval(chosenResolved[$0]) || secretBytes(for: chosenResolved[$0]) == nil }) {
            log(request, caller: caller, outcome: .notAvailable, items: [chosenResolved[gone].ref], delivery: [])
            return .error(.notAvailable, id: request.id, ref: chosenResolved[gone].ref)
        }
        if AgentCoding.encode(answer(request, resolved: chosenResolved, selected: localSelected, by: Self.longestBy)).count + 4 > BridgeFrame.maxLength {
            log(request, caller: caller, outcome: .usage, items: chosenResolved.map(\.logLabel), delivery: [])
            return .error(.usage, id: request.id, ref: chosenResolved.first?.ref)
        }
        let outcome: AgentOutcome = raw ? .shown : .allowedOnce
        return deliver(request, caller: caller, resolved: chosenResolved, selected: localSelected, outcome: outcome, grant: nil, by: "once")
    }

    private enum UseResolution {
        case resolved([AgentResolvedSecret])
        case pickAccount(domain: String, candidates: [AgentItem], siteAsked: [(secret: AgentSecretRequest, field: AgentField)])
    }

    private struct Failure: Error {
        var code: AgentErrorCode
        var ref: String
        var refs: [String]?
        var detail: String?
        /// Not found among what is open: it may be in a database that is closed.
        var missing = false
    }

    private func resolve(_ asked: [AgentSecretRequest], _ references: [AgentReference]) -> Result<UseResolution, Failure> {
        if let domain = references.first?.siteDomain {
            var siteAsked: [(secret: AgentSecretRequest, field: AgentField)] = []
            for (secret, reference) in zip(asked, references) {
                guard case .site(_, let field) = reference.target else {
                    return .failure(Failure(code: .usage, ref: secret.ref))
                }
                guard field != .otp, !field.isWalletMaterial else {
                    return .failure(Failure(code: .notAvailable, ref: secret.ref))
                }
                siteAsked.append((secret: secret, field: field))
            }
            let allForSite = vault.agentItems(matchingSite: domain).filter { !$0.isWallet }
            var candidatePool: [AgentItem]? = nil
            for entry in siteAsked {
                let matchingField = allForSite.filter { $0.has(entry.field) }
                if matchingField.contains(where: { AgentResolver.isDuplicate($0, in: allForSite) }) {
                    return .failure(Failure(code: .duplicate, ref: entry.secret.ref))
                }
                if let existing = candidatePool {
                    let allowedKeys = Set(matchingField.map { "\($0.database)\u{0}\($0.id.uuidString)" })
                    candidatePool = existing.filter { allowedKeys.contains("\($0.database)\u{0}\($0.id.uuidString)") }
                } else {
                    candidatePool = matchingField
                }
            }
            let candidates = candidatePool ?? []
            guard !candidates.isEmpty else {
                // `missing: false`: domain lookup searches open agent-enabled databases only and returns
                // not-available immediately without waiting on closed secondary databases.
                return .failure(Failure(code: .notAvailable, ref: siteAsked[0].secret.ref, missing: false))
            }
            if candidates.count == 1 {
                let single = candidates[0]
                let resolved = siteAsked.map { entry in
                    AgentResolvedSecret(
                        item: single, field: entry.field, delivery: entry.secret.delivery,
                        name: entry.secret.name, ref: entry.secret.ref, viaSiteLookup: true, siteDomain: domain
                    )
                }
                return .success(.resolved(resolved))
            }
            return .success(.pickAccount(domain: domain, candidates: candidates, siteAsked: siteAsked))
        }

        let shared = vault.agentSharedItems()
        var resolved: [AgentResolvedSecret] = []
        var missing: Failure?
        for (secret, reference) in zip(asked, references) {
            switch AgentResolver.resolve(reference, in: shared) {
            case .found(let item, let field):
                // Two-step codes are not handed to agents in this version: as if the field did not exist.
                guard field != .otp else { return .failure(Failure(code: .notAvailable, ref: secret.ref)) }
                resolved.append(AgentResolvedSecret(item: item, field: field, delivery: secret.delivery, name: secret.name, ref: secret.ref))
            case .notAvailable:
                // The others are still looked at: an ambiguous or duplicate one answers at once, without a wait.
                if missing == nil { missing = Failure(code: .notAvailable, ref: secret.ref, missing: true) }
            case .ambiguous(let refs):
                return .failure(Failure(code: .ambiguous, ref: secret.ref, refs: refs))
            case .duplicate:
                return .failure(Failure(code: .duplicate, ref: secret.ref))
            }
        }
        if let missing { return .failure(missing) }
        return .success(.resolved(resolved))
    }

    /// Re-verifies after owner approval that a site-resolved item still matches its requested website domain.
    private func stillAvailableAfterApproval(_ secret: AgentResolvedSecret) -> Bool {
        guard secret.viaSiteLookup, let domain = secret.siteDomain else { return true }
        return vault.agentItems(matchingSite: domain).contains { $0.id == secret.item.id && $0.database == secret.item.database }
    }

    /// Resolves against what is open now. A reference not found waits while a database that may serve agents is closed,
    /// and is `locked` when the wait ends with one still closed (docs/ONE_COPY.md, "Waiting for an unlock"). Everything
    /// found never waits, whatever else is closed.
    private func resolveWaiting(
        _ request: AgentRequest, caller: AgentCaller, _ asked: [AgentSecretRequest], _ references: [AgentReference]
    ) async -> Result<UseResolution, Failure> {
        func missing(_ result: Result<UseResolution, Failure>) -> Bool {
            if case .failure(let failure) = result { return failure.missing }
            return false
        }
        var result = resolve(asked, references)
        guard missing(result) else { return result }
        await waitForDatabases(request, caller: caller, count: asked.count) { [unowned self] in missing(self.resolve(asked, references)) }
        result = resolve(asked, references)
        if case .failure(var failure) = result, failure.missing, closedMayServe {
            failure.code = .locked
            return .failure(failure)
        }
        return result
    }

    /// Reads the secret bytes for a resolved secret, using site-lookup access when it was resolved via `pp://site/`.
    private func secretBytes(for secret: AgentResolvedSecret) -> Data? {
        if secret.viaSiteLookup {
            return vault.agentSiteSecret(secret.item, field: secret.field)
        }
        return vault.agentSecret(secret.item, field: secret.field)
    }

    /// Something that may hold what was not found is closed: a hinted database, or PasswordPie itself with nothing open to
    /// agents.
    var closedMayServe: Bool { vault.agentLockedDatabases > 0 || vault.agentVaultLocked }

    /// Why `items` cannot be handed out now, or nil while each is in a database open to agents: `locked` when one's
    /// database closed, `not-available` when it is open with its switch off, `duplicate` when another holds it too.
    func unreachable(_ items: [AgentItem]) -> AgentErrorCode? {
        let open = Set(vault.agentOpenDatabases)
        let away = items.filter { !open.contains($0.database) }
        if away.contains(where: { !vault.agentDatabaseIsOpen($0.database) }) { return .locked }
        if !away.isEmpty { return .notAvailable }
        // A second database holding the same item may have joined while the owner was asked.
        let shared = vault.agentSharedItems()
        return items.contains(where: { AgentResolver.isDuplicate($0, in: shared) }) ? .duplicate : nil
    }

    /// Variant of `unreachable` that also checks duplicates among site-lookup matches.
    private func unreachable(_ secrets: [AgentResolvedSecret]) -> AgentErrorCode? {
        if let code = unreachable(secrets.map(\.item)) { return code }
        let siteDomains = Set(secrets.compactMap(\.siteDomain))
        for domain in siteDomains {
            let matches = vault.agentItems(matchingSite: domain)
            let forDomain = secrets.filter { $0.siteDomain == domain }
            if forDomain.contains(where: { AgentResolver.isDuplicate($0.item, in: matches) }) { return .duplicate }
        }
        return nil
    }

    /// The activity line's outcome for an answer that hands nothing out.
    static func outcome(_ code: AgentErrorCode) -> AgentOutcome {
        switch code {
        case .ambiguous: return .ambiguous
        case .duplicate: return .duplicate
        case .locked: return .locked
        case .timeout: return .timedOut
        default: return .notAvailable
        }
    }

    private func deliver(
        _ request: AgentRequest, caller: AgentCaller, resolved: [AgentResolvedSecret], selected: Set<Int>, outcome: AgentOutcome, grant: String?,
        by: String? = nil
    ) -> AgentResponse {
        let answer = answer(request, resolved: resolved, selected: selected, by: by ?? grant ?? "once")
        let given = resolved.enumerated().filter { selected.contains($0.offset) }.map(\.element)
        log(request, caller: caller, outcome: outcome, grant: grant, items: given.map(\.logLabel), delivery: given.map(\.deliveryLabel))
        return answer
    }

    private func answer(_ request: AgentRequest, resolved: [AgentResolvedSecret], selected: Set<Int>, by: String) -> AgentResponse {
        var answer = AgentResponse(type: request.type.rawValue, id: request.id)
        answer.secrets = resolved.enumerated().map { index, secret in
            let bytes = selected.contains(index) ? (secretBytes(for: secret) ?? Data()) : nil
            return AgentSecretValue(name: secret.name, ref: secret.ref, bytes: bytes)
        }
        answer.by = by
        return answer
    }

    private func makePrompt(_ request: AgentRequest, caller: AgentCaller, resolved: [AgentResolvedSecret], raw: Bool) -> AgentApprovalPrompt {
        let rows = resolved.map { secret in
            let length = secretBytes(for: secret)?.count ?? 0
            return AgentApprovalRow(
                title: secret.item.title,
                folder: secret.item.folderText,
                field: secret.field.label,
                delivery: raw ? .shown : secret.delivery,
                name: secret.name,
                tooShortToMask: !raw && length < AgentConstants.minimumMaskedLength,
                item: secret.item.id
            )
        }
        return AgentApprovalPrompt(
            id: UUID(),
            kind: request.type,
            raw: raw,
            agent: caller.agentName,
            signature: caller.signatureText,
            agentPID: caller.agent?.pid,
            startedIn: Self.startedIn(caller),
            command: Self.commandText(request.argv),
            program: request.program,
            project: caller.project,
            reason: request.reason.flatMap { $0.isEmpty ? nil : $0 },
            rows: naming(rows, resolved.map(\.item.database)),
            via: Self.viaText(request),
            isVerified: Self.isVerifiedCaller(caller)
        )
    }

    static func isVerifiedCaller(_ caller: AgentCaller) -> Bool {
        guard let agent = caller.agent else { return false }
        return agent.isSigned && agent.interpreter == nil
    }

    /// The terminal or app the agent runs in, when the chain shows one.
    static func startedIn(_ caller: AgentCaller) -> String? {
        let terminal = caller.chain.first { process in
            process.identifier.map(AgentHosts.terminals.contains) ?? false
        }
        return terminal.map { ($0.path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") }
    }

    /// Stands in for the answer's `by` when its size is checked: a standing permission's description is longer than
    /// "once".
    static let longestBy = String(repeating: "x", count: 64)
    /// "through MCP; the client says it is “claude-code 2.1”" for a request from the MCP server, else nil. The client's
    /// name is its own claim: quoted, cut to 60 characters, never put where the agent's name goes.
    public static func viaText(_ request: AgentRequest) -> String? {
        guard request.client == "mcp" else { return nil }
        // No control or format characters and no line breaks: nothing in the claim can draw a line of its own.
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        let said = (request.mcpClient ?? "").unicodeScalars.filter { !hidden.contains($0.properties.generalCategory) }
        let name = String(String.UnicodeScalarView(said)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return "through MCP" }
        return "through MCP; the client says it is “\(name.count > 60 ? String(name.prefix(59)) + "…" : name)”"
    }

    /// The command as typed, each argument that needs it in single quotes. Nil for a raw read.
    public static func commandText(_ argv: [String]?) -> String? {
        guard let argv, !argv.isEmpty else { return nil }
        return argv.map { argument in
            let plain = !argument.isEmpty && argument.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || "-_./=:@%+,".unicodeScalars.contains($0)
            }
            return plain ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    /// The approval window's answer, or `.dismissed` when nobody answered in time.
    func ask(_ prompt: AgentApprovalPrompt) async -> AgentApprovalDecision {
        await askTimed(prompt).decision
    }

    /// The approval window's answer, and whether it is `.dismissed` because the window was up its full time with nobody
    /// answering: not because the tool hung up, nor because the window was withdrawn (a lock, agent access turned off).
    func askTimed(_ prompt: AgentApprovalPrompt) async -> (decision: AgentApprovalDecision, nobodyAnswered: Bool) {
        let answered = await firstOf(seconds: approvalSeconds) { [approver] in await approver.present(prompt) }
        guard let answered else {
            let hungUp = Task.isCancelled
            approver.withdraw(prompt.id)
            return (.dismissed, !hungUp)
        }
        return (answered, false)
    }

    // MARK: Waiting

    /// True once a database is open to agents, at once when one is. For what answers from whatever is open (`list`,
    /// `check`, `login --url`): it waits only while nothing is open to agents and a hinted database is closed.
    func waitForUnlock(_ request: AgentRequest, caller: AgentCaller, count: Int) async -> Bool {
        await waitForDatabases(request, caller: caller, count: count) { [unowned self] in self.vault.agentVaultLocked }
    }

    /// Waits up to `--wait` while `pending` holds and a database that may serve agents is closed, looking again at each
    /// change; true once `pending` no longer holds. With nothing hinted it does not wait and asks for no unlock, so no
    /// agent can raise the lock screen on a Mac where no database is known to serve agents. While waiting, the lock screen
    /// (or Preferences > Agents) says who waits for how many.
    @discardableResult
    func waitForDatabases(
        _ request: AgentRequest, caller: AgentCaller, count: Int, while pending: @escaping @MainActor () -> Bool
    ) async -> Bool {
        guard pending() else { return true }
        guard vault.agentLockedDatabases > 0 else { return false }
        let seconds = Double(min(max(request.wait ?? AgentConstants.defaultWaitSeconds, 0), AgentConstants.maxWaitSeconds))
        let deadline = clock().addingTimeInterval(seconds)
        let token = UUID()
        waiting[token] = AgentWaiting(
            agent: caller.agentName,
            count: max(count, 1),
            deadline: deadline,
            isVerified: Self.isVerifiedCaller(caller)
        )
        defer { waiting[token] = nil }
        onNeedsUnlock?()
        while pending() {
            if Task.isCancelled || vault.agentLockedDatabases == 0 { return false }
            let remaining = deadline.timeIntervalSince(clock())
            guard remaining > 0 else { return false }
            let key = UUID()
            _ = await firstOf(seconds: remaining) { [weak self] in
                await withCheckedContinuation { continuation in
                    // Changed between the loop's check and this task starting: no change would wake it.
                    guard let self, pending(), self.vault.agentLockedDatabases > 0 else { return continuation.resume() }
                    self.stateWaiters[key] = continuation
                }
            }
            if let left = stateWaiters.removeValue(forKey: key) { left.resume() }
        }
        return true
    }

    /// The session's turn to ask, then one of the `maxWindows` turns there are in all. Held until `release`, so a
    /// session waiting for a window keeps its own later requests behind it.
    func acquire(_ session: String) async {
        if busySessions.contains(session) {
            await withCheckedContinuation { continuation in
                sessionQueues[session, default: []].append(continuation)
            }
        } else {
            busySessions.insert(session)
        }
        guard windowTurns >= Self.maxWindows else {
            windowTurns += 1
            return
        }
        // The turn is handed over by `release`, which leaves the count as it is.
        await withCheckedContinuation { windowQueue.append($0) }
    }

    func release(_ session: String) {
        if windowQueue.isEmpty {
            windowTurns -= 1
        } else {
            windowQueue.removeFirst().resume()
        }
        if var queue = sessionQueues[session], !queue.isEmpty {
            let next = queue.removeFirst()
            sessionQueues[session] = queue.isEmpty ? nil : queue
            next.resume()
        } else {
            busySessions.remove(session)
        }
    }

    /// `work`'s result, or nil when `seconds` pass first or the calling task is cancelled (the tool hung up). `work` keeps
    /// running; its result is then dropped.
    func firstOf<T: Sendable>(seconds: TimeInterval, _ work: @escaping @MainActor () async -> T) async -> T? {
        let box = FirstResult<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
                box.continuation = continuation
                if Task.isCancelled {
                    box.finish(nil)
                    return
                }
                Task { @MainActor in box.finish(await work()) }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
                    box.finish(nil)
                }
            }
        } onCancel: {
            Task { @MainActor in box.finish(nil) }
        }
    }

    func log(
        _ request: AgentRequest, caller: AgentCaller, outcome: AgentOutcome, grant: String? = nil, silent: Bool = false, items: [String],
        delivery: [String], requestID: String? = nil
    ) {
        let kind: String
        switch request.type {
        case .use, .argument: kind = "run"
        case .read: kind = "read"
        case .check: kind = "check"
        default: kind = request.type.rawValue
        }
        activity.append(AgentActivityRecord(
            time: clock(),
            kind: kind,
            outcome: outcome,
            grant: grant,
            caller: caller,
            // The argument watch names the program the value was seen in, never that program's command line.
            // A check runs no command: the line names the folder it compared.
            command: request.type == .argument ? request.program : request.type == .check ? request.folder : Self.commandText(request.argv),
            items: items,
            delivery: delivery,
            reason: request.reason,
            via: request.client == "mcp" ? "MCP" : nil,
            silent: silent ? true : nil,
            request: requestID
        ))
    }
}

@MainActor
private final class FirstResult<T> {
    var continuation: CheckedContinuation<T?, Never>?

    func finish(_ value: T?) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: value)
    }
}
