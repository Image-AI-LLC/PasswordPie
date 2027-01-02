import Foundation
import XCTest
@testable import PasswordPieAgent

@MainActor
final class DomainLookupTests: XCTestCase {
    private final class SiteLoginStub: AgentBrowserLogins {
        var websites: [UUID: [String]] = [:]
        var usernames: [UUID: String] = [:]
        var target: AgentLoginTarget? = AgentLoginTarget(
            browser: .chrome, profile: "Default", link: 1, page: .url("https://github.com/login")
        )
        var filled: [AgentLoginPlan] = []

        func loginTarget(_ browser: AgentBrowserName?) async -> AgentLoginTarget? { target }

        func loginOverview(_ item: AgentItem) -> AgentLoginOverview? {
            AgentLoginOverview(title: item.title, username: usernames[item.id] ?? "alice", websites: websites[item.id] ?? [])
        }

        func loginWebsite(of item: AgentItem, for page: String?) -> String? {
            let list = websites[item.id] ?? []
            guard let page else { return list.first }
            guard let wanted = loginSite(page) else { return nil }
            return list.first { loginSite($0) == wanted }
        }

        func loginSite(_ address: String) -> String? {
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            let full = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
            return URL(string: full)?.host?.lowercased()
        }

        func loginAllows(website: String, on page: String) -> Bool {
            loginSite(website) == loginSite(page)
        }

        func loginCodePlan(_ item: AgentItem) -> AgentLoginCodePlan { .none }

        func login(_ plan: AgentLoginPlan) async -> AgentLoginEnd {
            filled.append(plan)
            return .finished(.filled, code: nil, detail: nil)
        }
    }

    private func makeBroker(
        vault: FakeVault,
        approver: FakeApprover,
        grants: AgentGrantStore? = nil,
        now: @escaping () -> Date = Date.init
    ) -> VaultBroker {
        let broker = VaultBroker(vault: vault, approver: approver, grants: grants ?? NoAgentGrants(), activity: MemoryActivity()) { true }
        broker.clock = now
        return broker
    }

    private func readRequest(_ ref: String, id: Int = 1) -> AgentRequest {
        var req = AgentRequest(type: .read, id: id)
        req.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .shown)]
        return req
    }

    private func runRequest(_ refs: [(String, String)], id: Int = 1) -> AgentRequest {
        var req = AgentRequest(type: .use, id: id)
        req.secrets = refs.map { AgentSecretRequest(name: $0.0, ref: $0.1, delivery: .env) }
        req.program = "/usr/bin/env"
        req.argv = ["env"]
        return req
    }

    func testSiteReferenceParsingAndNormalization() throws {
        XCTAssertEqual(try AgentReference("pp://site/github.com").target, .site("github.com", .password))
        XCTAssertEqual(try AgentReference("pp://site/GitHub.COM/username").target, .site("github.com", .username))
        XCTAssertEqual(try AgentReference("pp://site/localhost:3000/API%20Key").target, .site("localhost:3000", .custom("API Key")))
        XCTAssertEqual(try AgentReference("pp://site/example.com/attachment/cert.pem").target, .site("example.com", .attachment("cert.pem")))
        XCTAssertEqual(AgentReference.site("github.com", field: .username), "pp://site/github.com/username")
        // Non-domain folder named "site" still parses as ordinary path reference.
        if case .path = try AgentReference("pp://site/MyToken").target {
            // expected
        } else {
            XCTFail("Expected non-domain title under folder 'site' to parse as .path")
        }
    }

    func testUnlistedAccountIsHiddenFromListButAccessibleByDomainWithApproval() async {
        let vault = FakeVault()
        vault.add("Listed Token", folder: ["Agents"], password: "listed-secret", shared: true)
        vault.add("GitHub Personal", folder: ["Personal"], password: "unlisted-gh-password", username: "alice@example.com", sites: ["github.com"], shared: false)
        let approver = FakeApprover()
        let grants = GrantEverything()
        let broker = makeBroker(vault: vault, approver: approver, grants: grants)
        let caller = Callers.make()

        // 1. list ONLY returns explicitly visible items.
        let listed = await broker.handle(AgentRequest(type: .list, id: 1), from: caller)
        XCTAssertEqual(listed.items?.map(\.title), ["Listed Token"])

        // 2. Direct path reference to unlisted item still returns not-available.
        let byPath = await broker.handle(readRequest("pp://Personal/GitHub Personal", id: 2), from: caller)
        XCTAssertEqual(byPath.errorCode, .notAvailable)
        XCTAssertTrue(approver.prompts.isEmpty)

        // 3. Unknown domain returns not-available immediately without prompting.
        let missing = await broker.handle(readRequest("pp://site/no-such-site.example", id: 3), from: caller)
        XCTAssertEqual(missing.errorCode, .notAvailable)
        XCTAssertTrue(approver.prompts.isEmpty)
        XCTAssertTrue(AgentRefusal.line(.notAvailable, ref: missing.ref).contains("No account matching no-such-site.example"))

        // 4. Matching unlisted domain prompts owner (never bypassed by standing grants) and delivers on Allow.
        approver.script = [.allow([0, 1])]
        let run = await broker.handle(runRequest([("GH_USER", "pp://site/github.com/username"), ("GH_PASS", "pp://site/github.com/password")], id: 4), from: caller)
        XCTAssertNil(run.errorCode)
        XCTAssertEqual(run.secrets?.map(\.value), ["alice@example.com", "unlisted-gh-password"])
        XCTAssertEqual(grants.asked, 0, "unlisted domain-matched item must never auto-approve via standing permission")
        XCTAssertEqual(approver.prompts.count, 1)
        XCTAssertEqual(approver.prompts[0].lasting, .notOffered)
    }

    func testMultiAccountDomainLookupPromptsOwnerToPickWithoutLeakingUnlistedInfo() async {
        let vault = FakeVault()
        vault.add("GitHub Personal", folder: ["Personal"], password: "pw-personal", username: "alice-personal", sites: ["github.com"], shared: false)
        vault.add("GitHub Work", folder: ["Work"], password: "pw-work", username: "alice-work", sites: ["github.com"], shared: false)
        let approver = FakeApprover()
        let broker = makeBroker(vault: vault, approver: approver)
        let caller = Callers.make()

        // Deny path: must NOT return .ambiguous or leak unlisted account titles/UUIDs.
        approver.script = [.deny]
        let denied = await broker.handle(readRequest("pp://site/github.com/password", id: 1), from: caller)
        XCTAssertEqual(denied.errorCode, .denied)
        XCTAssertNil(denied.refs)
        XCTAssertEqual(approver.prompts.count, 1)
        XCTAssertTrue(approver.prompts[0].picksOneAccount)
        XCTAssertEqual(approver.prompts[0].rows.map(\.username), ["alice-personal", "alice-work"])

        // Allow path: owner picks the 2nd account (rows 2 and 3 for username + password of GitHub Work).
        approver.script = [.allow([2, 3])]
        let allowed = await broker.handle(
            runRequest([("U", "pp://site/github.com/username"), ("P", "pp://site/github.com/password")], id: 2),
            from: caller
        )
        XCTAssertNil(allowed.errorCode)
        XCTAssertEqual(allowed.secrets?.map(\.value), ["alice-work", "pw-work"])
    }

    func testUnlistedLoginByURLAndSiteReference() async {
        let vault = FakeVault()
        let gh = vault.add("GitHub", folder: ["Personal"], password: "pw-gh", username: "alice", sites: ["github.com"], shared: false)
        let approver = FakeApprover()
        let grants = GrantEverything()
        let logins = SiteLoginStub()
        logins.websites[gh.id] = ["https://github.com/login"]
        logins.usernames[gh.id] = "alice"
        let broker = makeBroker(vault: vault, approver: approver, grants: grants)
        broker.logins = logins
        let caller = Callers.make()

        // Missing site (with browser tab actually on that site) returns not-available directly without prompting.
        logins.target?.page = .url("https://unknown.example/login")
        var missingReq = AgentRequest(type: .login, id: 1)
        missingReq.url = "https://unknown.example/login"
        let missing = await broker.handle(missingReq, from: caller)
        XCTAssertEqual(missing.errorCode, .notAvailable)
        XCTAssertTrue(approver.prompts.isEmpty)

        // Anti-oracle: when front tab is on another site, existing unlisted account and missing site return identical noMatchingTab.
        logins.target?.page = .url("https://unrelated.example/")
        var probeExisting = AgentRequest(type: .login, id: 11)
        probeExisting.url = "https://github.com/login"
        var probeMissing = AgentRequest(type: .login, id: 12)
        probeMissing.url = "https://nope.example/login"
        let existingResp = await broker.handle(probeExisting, from: caller)
        let missingResp = await broker.handle(probeMissing, from: caller)
        XCTAssertEqual(existingResp.login?.outcome, .noMatchingTab)
        XCTAssertEqual(missingResp.login?.outcome, .noMatchingTab)
        XCTAssertEqual(existingResp.login?.detail, missingResp.login?.detail)
        XCTAssertTrue(approver.prompts.isEmpty)

        // Matching unlisted account via --url (with front tab on github.com) prompts owner (no standing grant) and fills on Allow.
        logins.target?.page = .url("https://github.com/login")
        approver.script = [.allow([0])]
        var urlReq = AgentRequest(type: .login, id: 2)
        urlReq.url = "https://github.com/login"
        let filled = await broker.handle(urlReq, from: caller)
        XCTAssertEqual(filled.login?.outcome, .filled)
        XCTAssertEqual(grants.asked, 0)
        XCTAssertEqual(approver.prompts.count, 1)
        XCTAssertEqual(approver.prompts[0].lasting, .notOffered)

        // Matching unlisted account via pp://site/github.com also works.
        approver.script = [.allow([0])]
        var siteReq = AgentRequest(type: .login, id: 3)
        siteReq.secrets = [AgentSecretRequest(name: nil, ref: "pp://site/github.com", delivery: .fill)]
        let filledBySite = await broker.handle(siteReq, from: caller)
        XCTAssertEqual(filledBySite.login?.outcome, .filled)
        XCTAssertEqual(logins.filled.count, 2)
    }

    func testDomainRateLimitSuspendsOnSixthRequestAllowsBurstAndBlocksOnDeny() async {
        let vault = FakeVault()
        vault.add("Stripe", folder: ["Personal"], password: "pw-stripe", sites: ["stripe.com"], shared: false)
        let approver = FakeApprover()
        var now = Date(timeIntervalSince1970: 1_000_000)
        let broker = makeBroker(vault: vault, approver: approver, now: { now })
        let caller = Callers.make(session: "agent:100:1", agent: "claude")

        // First 5 domain lookups within 60s (all misses) return not-available without prompting.
        for i in 1...5 {
            let res = await broker.handle(readRequest("pp://site/probe\(i).example", id: i), from: caller)
            XCTAssertEqual(res.errorCode, .notAvailable)
        }
        XCTAssertTrue(approver.prompts.isEmpty)

        // 6th request within 60s MUST suspend and prompt the owner BEFORE checking the vault.
        let sixthTask = Task { await broker.handle(readRequest("pp://site/stripe.com/password", id: 6), from: caller) }
        for _ in 0..<50 where approver.prompts.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(approver.prompts.count, 1)
        let ratePrompt = approver.prompts[0]
        XCTAssertEqual(ratePrompt.kind, .domainRateLimit)
        XCTAssertEqual(ratePrompt.agent, "Claude Code")
        XCTAssertEqual(ratePrompt.rateLimit?.requestCount, 6)
        XCTAssertEqual(ratePrompt.rateLimit?.windowSeconds, 60)
        XCTAssertEqual(ratePrompt.rateLimit?.currentDomain, "stripe.com")
        XCTAssertEqual(ratePrompt.rateLimit?.recentDomains.count, 6)

        // Owner allows the rate-limit prompt -> suspended request resumes and then prompts for Stripe credential.
        approver.script = [.allow([0])]
        approver.answer(.allow([]))
        let sixth = await sixthTask.value
        XCTAssertNil(sixth.errorCode)
        XCTAssertEqual(sixth.secrets?.first?.value, "pw-stripe")
        XCTAssertEqual(approver.prompts.count, 2)
        XCTAssertEqual(approver.prompts[1].kind, .read)

        // Fresh 5-request burst allowance is granted after Allow; 6th request even from a NEW session key of the
        // SAME agent program triggers rate limiting again.
        let sameProgramNewSession = Callers.make(session: "agent:9999:2", agent: "claude")
        for i in 1...5 {
            let res = await broker.handle(readRequest("pp://site/second\(i).example", id: 10 + i), from: sameProgramNewSession)
            XCTAssertEqual(res.errorCode, .notAvailable)
        }
        // 6th request denied by owner -> returns .denied without checking vault, and activates deny cooldown.
        approver.script = [.deny]
        let deniedSixth = await broker.handle(readRequest("pp://site/stripe.com/password", id: 20), from: sameProgramNewSession)
        XCTAssertEqual(deniedSixth.errorCode, .denied)
        XCTAssertEqual(approver.prompts.count, 3)
        XCTAssertEqual(approver.prompts[2].kind, .domainRateLimit)

        // Immediate follow-up during deny cooldown returns too-many-requests with no additional popup.
        let blocked = await broker.handle(readRequest("pp://site/stripe.com/password", id: 21), from: sameProgramNewSession)
        XCTAssertEqual(blocked.errorCode, .tooManyRequests)
        XCTAssertEqual(approver.prompts.count, 3)

        // Advancing clock past window + cooldown clears the block.
        now = now.addingTimeInterval(65)
        let afterWindow = await broker.handle(readRequest("pp://site/other.example", id: 22), from: sameProgramNewSession)
        XCTAssertEqual(afterWindow.errorCode, .notAvailable)
    }

    func testRunWithMultipleFieldsOnSameDomainCountsAsOneDomainLookup() async {
        let vault = FakeVault()
        let approver = FakeApprover()
        let broker = makeBroker(vault: vault, approver: approver)
        let caller = Callers.make()

        // 5 run requests each asking for username + password of 1 domain = 5 total domain lookups (no rate-limit prompt).
        for i in 1...5 {
            let res = await broker.handle(
                runRequest([("U", "pp://site/app\(i).example/username"), ("P", "pp://site/app\(i).example/password")], id: i),
                from: caller
            )
            XCTAssertEqual(res.errorCode, .notAvailable)
        }
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    func testParallelDomainProbeStormSuspendsAndOneDenyBlocksRemainingBurst() async {
        let vault = FakeVault()
        let approver = FakeApprover()
        let broker = makeBroker(vault: vault, approver: approver)
        let caller = Callers.make()

        for i in 1...5 {
            _ = await broker.handle(readRequest("pp://site/warm\(i).example", id: i), from: caller)
        }

        // Launch 3 concurrent probes past the limit: only 1 rate-limit prompt should appear.
        let t1 = Task { await broker.handle(readRequest("pp://site/storm1.example", id: 10), from: caller) }
        let t2 = Task { await broker.handle(readRequest("pp://site/storm2.example", id: 11), from: caller) }
        let t3 = Task { await broker.handle(readRequest("pp://site/storm3.example", id: 12), from: caller) }

        for _ in 0..<50 where approver.prompts.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(approver.prompts.count, 1)
        XCTAssertEqual(approver.prompts[0].kind, .domainRateLimit)

        approver.answer(.deny)
        let results = await [t1.value, t2.value, t3.value]
        XCTAssertEqual(approver.prompts.count, 1, "one Deny must suppress redundant popups for the rest of the burst")
        XCTAssertEqual(results.filter { $0.errorCode == .denied }.count, 1)
        XCTAssertEqual(results.filter { $0.errorCode == .tooManyRequests }.count, 2)
        XCTAssertTrue(results.contains { $0.detail?.contains("Wait a minute") == true })
    }

    func testParallelBurstAfterSingleAllowStillCountsAllWakingRequests() async {
        let vault = FakeVault()
        let approver = FakeApprover()
        let broker = makeBroker(vault: vault, approver: approver)
        let caller = Callers.make(session: "agent:500:1", agent: "claude")

        // Warm up 5 requests.
        for i in 1...5 {
            _ = await broker.handle(readRequest("pp://site/warm\(i).example", id: i), from: caller)
        }

        // Launch 8 concurrent requests (#6..#13): 1 Allow on #6 grants 5 fresh lookups (#7..#11),
        // so #12 MUST trigger a SECOND rate-limit prompt (cannot bypass uncounted).
        let tasks = (6...13).map { i in
            Task { await broker.handle(readRequest("pp://site/burst\(i).example", id: i), from: caller) }
        }
        for _ in 0..<50 where approver.prompts.count < 1 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(approver.prompts.count, 1)
        approver.answer(.allow([]))

        // Wait for the second rate-limit prompt triggered by the 6th waking request in the fresh window.
        for _ in 0..<100 where approver.prompts.count < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(approver.prompts.count, 2, "waking concurrent requests must be counted against the fresh 5-request burst")
        XCTAssertEqual(approver.prompts[1].kind, .domainRateLimit)
        approver.answer(.deny)

        var results: [AgentResponse] = []
        for task in tasks { results.append(await task.value) }
        XCTAssertEqual(results.filter { $0.errorCode == .notAvailable }.count, 6, "#6 plus 5 fresh lookups (#7..#11)")
        XCTAssertEqual(results.filter { $0.errorCode == .denied }.count, 1, "#12 denied at second prompt")
        XCTAssertEqual(results.filter { $0.errorCode == .tooManyRequests }.count, 1, "#13 blocked by deny cooldown")
    }

    func testSyntacticSiteRefRulesPreventOraclesAndEmptyIntersectionDoesNotReset() async {
        let vault = FakeVault()
        vault.add("Listed", folder: ["Agents"], password: "pw", shared: true)
        vault.add("GH1", folder: ["Work"], password: "p1", sites: ["github.com"], fields: ["F1": "v1"], shared: false)
        vault.add("GH2", folder: ["Work"], password: "p2", sites: ["github.com"], fields: ["F1": "v1"], shared: false)
        vault.add("GH3", folder: ["Work"], password: "p3", sites: ["github.com"], fields: ["F2": "v2"], shared: false)
        vault.add("GH4", folder: ["Work"], password: "p4", sites: ["github.com"], fields: ["F2": "v2"], shared: false)
        let approver = FakeApprover()
        let broker = makeBroker(vault: vault, approver: approver)
        let caller = Callers.make()

        // Mixing pp://site/ with non-site sentinel or multiple domains is rejected syntactically (.usage) BEFORE vault lookup.
        let mixed = await broker.handle(
            runRequest([("A", "pp://site/github.com"), ("B", "pp://__nope__/__sentinel__")], id: 1),
            from: caller
        )
        XCTAssertEqual(mixed.errorCode, .usage)
        let multiDomain = await broker.handle(
            runRequest([("A", "pp://site/github.com"), ("B", "pp://site/stripe.com")], id: 2),
            from: caller
        )
        XCTAssertEqual(multiDomain.errorCode, .usage)
        XCTAssertTrue(approver.prompts.isEmpty)

        // Empty field intersection across multiple accounts must NOT reset on a subsequent `password` ref.
        let emptyIntersection = await broker.handle(
            runRequest([
                ("A", "pp://site/github.com/F1"),
                ("B", "pp://site/github.com/F2"),
                ("C", "pp://site/github.com/password")
            ], id: 3),
            from: caller
        )
        XCTAssertEqual(emptyIntersection.errorCode, .notAvailable)
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    func testCrossSessionBurstSerializesPerProgramAndURLChangeDuringPromptRefuses() async {
        let vault = FakeVault()
        let gh = vault.add("GitHub", folder: ["Personal"], password: "pw-gh", sites: ["github.com"], shared: false)
        let approver = FakeApprover()
        let broker = makeBroker(vault: vault, approver: approver)

        // URL changed away from github.com while approval prompt is open -> refused with .notAvailable after Allow.
        approver.onPresent = { _ in vault.sites[gh.id] = ["gitlab.com"] }
        approver.script = [.allow([0])]
        let changed = await broker.handle(readRequest("pp://site/github.com/password", id: 1), from: Callers.make(session: "agent:700:1", agent: "claude"))
        XCTAssertEqual(changed.errorCode, .notAvailable)
        approver.onPresent = nil

        // Warm 4 more requests (total 5 across claude program) then fire 2 concurrent requests from DIFFERENT sessions.
        for i in 2...5 {
            _ = await broker.handle(readRequest("pp://site/p\(i).example", id: i), from: Callers.make(session: "agent:70\(i):1", agent: "claude"))
        }
        let s1 = Task { await broker.handle(readRequest("pp://site/cross1.example", id: 10), from: Callers.make(session: "agent:801:1", agent: "claude")) }
        let s2 = Task { await broker.handle(readRequest("pp://site/cross2.example", id: 11), from: Callers.make(session: "agent:802:1", agent: "claude")) }
        for _ in 0..<50 where approver.prompts.count < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        // Only 1 rate-limit prompt should be open (total prompts == 2: the earlier read prompt + 1 rate-limit prompt).
        XCTAssertEqual(approver.showing, 1)
        approver.answer(.deny)
        let r1 = await s1.value
        let r2 = await s2.value
        XCTAssertEqual([r1.errorCode, r2.errorCode].compactMap { $0 }.sorted { $0.rawValue < $1.rawValue }, [.denied, .tooManyRequests])
    }

    func testClosedSecondaryDatabaseDoesNotBlockOrReturnLockedOnSiteMiss() async {
        let vault = FakeVault()
        // One open database with no match for nope.example, plus a closed secondary database (hinted = 1).
        vault.add("Unrelated", folder: ["Personal"], password: "pw", sites: ["other.example"], shared: false)
        vault.hinted = 1
        let approver = FakeApprover()
        let broker = makeBroker(vault: vault, approver: approver)

        let res = await broker.handle(readRequest("pp://site/nope.example/password", id: 1), from: Callers.make())
        XCTAssertEqual(res.errorCode, .notAvailable)
        XCTAssertTrue(approver.prompts.isEmpty)
    }
}
