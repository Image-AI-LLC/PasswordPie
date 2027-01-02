import Foundation

// `login`: fill an item's sign-in form in the owner's browser. The broker resolves the item among shared ones, binds the fill
// to one of the item's websites, refuses before anyone is asked when the site or the tab in front does not match, asks the
// owner (Allow Once, Touch ID), then hands the fill to the browser side and waits for how it went. The answer is the
// outcome and the item's overview; no value ever goes back. See docs/AGENTS.md, "Website login".

extension VaultBroker {
    func login(_ request: AgentRequest, caller: AgentCaller) async -> AgentResponse {
        let asked = request.secrets ?? []
        // A page's address goes into Activity only as its origin: a query string can hold a token or a reset code.
        let typed = asked.first?.ref ?? request.url.map(Self.loggedAddress) ?? ""
        func usage(_ detail: String) -> AgentResponse {
            log(request, caller: caller, outcome: .usage, items: typed.isEmpty ? [] : [typed], delivery: [])
            var refusal = AgentResponse.error(.usage, id: request.id, ref: asked.first?.ref)
            refusal.detail = detail
            return refusal
        }
        func refuse(_ code: AgentErrorCode, outcome: AgentOutcome, items: [String], refs: [String]? = nil) -> AgentResponse {
            log(request, caller: caller, outcome: outcome, items: items, delivery: [])
            return .error(code, id: request.id, ref: code == .notAvailable && asked.isEmpty ? request.url : asked.first?.ref, refs: refs)
        }

        guard let logins else { return usage("This copy of PasswordPie cannot fill a browser.") }
        guard asked.count <= 1, asked.allSatisfy({ $0.delivery == .fill }) else { return usage("login takes one item.") }
        var reference: AgentReference?
        if let ref = asked.first?.ref {
            guard let parsed = try? AgentReference(ref) else { return usage("\(ref) is not a reference (pp://folder/item).") }
            reference = parsed
        }
        let url = request.url.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        guard reference != nil || url != nil else { return usage("login needs an item reference, or --url to be offered the items for a site.") }
        if let url, logins.loginSite(url) == nil { return usage("\(url) is not a web address.") }
        var browser: AgentBrowserName?
        if let name = request.browser {
            guard let named = AgentBrowserName(rawValue: name) else { return usage("--browser takes chrome or safari.") }
            browser = named
        }
        if limiter.isBlocked(caller.sessionKey, now: clock()) { return refuse(.tooManyRequests, outcome: .tooManyRequests, items: [typed]) }

        // Where it would go. Nothing is asked when no extension can fill there, or when the site or the tab in front is
        // already known not to match. Such an answer carries no overview (the username and websites come only with an
        // approval) and never names the site of the owner's tab: without a prompt it must not become a way to watch
        // what the owner browses. `site` is only ever the one the agent itself asked for.
        func early(_ outcome: AgentLoginOutcome, site: String?, browser: String?, items: [String], detail: String? = nil) -> AgentResponse {
            log(request, caller: caller, outcome: outcome.activityOutcome, items: items, delivery: [])
            return loginAnswer(request, AgentLoginAnswer(
                outcome: outcome,
                item: nil,
                site: site,
                browser: browser,
                code: nil,
                detail: detail
            ))
        }
        let pageNotAWebsite = "The tab in front is not a website."
        let pageElsewhere = "The tab in front is on another site."

        // Which items: the one explicitly named, or every item matching the website domain across open agent-enabled
        // databases (even if not listed by `list`). Website domain lookups are rate-limited AND checked against the
        // front browser tab BEFORE querying the vault, preventing zero-prompt existence probing.
        var candidates: [AgentItem]
        var siteLookupDomain: String?
        var effectiveURL = url
        var resolvedTarget: AgentLoginTarget?

        let isDomainLookup: Bool
        if let reference, case .site(let domain, let field) = reference.target {
            guard field == .password else {
                return usage("login takes an item or website domain, not one of its fields: pp://site/\(domain).")
            }
            guard logins.loginSite(effectiveURL ?? domain) != nil else {
                return usage("\(domain) is not a web address.")
            }
            if let existingURL = effectiveURL, logins.loginSite(existingURL) != logins.loginSite(domain) {
                return usage("--url \(existingURL) does not match site \(domain).")
            }
            effectiveURL = effectiveURL ?? "https://\(domain)"
            isDomainLookup = true
        } else {
            isDomainLookup = (reference == nil)
        }

        if isDomainLookup {
            guard await waitForUnlock(request, caller: caller, count: 1) else {
                return refuse(.locked, outcome: .locked, items: [typed])
            }
            let lookupSite = effectiveURL.flatMap(logins.loginSite) ?? ""
            if !lookupSite.isEmpty, let blocked = await gateDomainLookup(domains: [lookupSite], request: request, caller: caller) {
                return blocked
            }
            // Check extension & front tab BEFORE querying the vault so missing-extension / wrong-tab never becomes
            // an existence oracle for unlisted website accounts.
            guard let target = await logins.loginTarget(browser) else {
                return early(.noMatchingTab, site: effectiveURL.flatMap(logins.loginSite), browser: browser?.displayName,
                             items: [typed], detail: AgentLoginAnswer.noExtension(in: browser?.displayName))
            }
            if let effectiveURL {
                switch target.page {
                case .unknown:
                    break
                case .notAWebsite:
                    return early(.noMatchingTab, site: logins.loginSite(effectiveURL), browser: target.browser.displayName,
                                 items: [typed], detail: pageNotAWebsite)
                case .url(let page):
                    // Compare registrable site key (not scheme) before querying the vault so an http:// item can still
                    // match an http:// tab when the agent passed https://; per-item scheme rules run right below.
                    if logins.loginSite(page) != lookupSite {
                        return early(.noMatchingTab, site: logins.loginSite(effectiveURL), browser: target.browser.displayName,
                                     items: [typed], detail: pageElsewhere)
                    }
                }
            }
            resolvedTarget = target
            siteLookupDomain = lookupSite
            let pool = loginSitePool(for: lookupSite)
            candidates = pool.filter { !$0.isWallet && logins.loginWebsite(of: $0, for: effectiveURL) != nil }
            guard !candidates.isEmpty else { return refuse(.notAvailable, outcome: .notAvailable, items: [typed]) }
            // One of them is an item two databases hold: which copy would be filled is unclear.
            if candidates.contains(where: { AgentResolver.isDuplicate($0, in: pool) }) {
                return refuse(.duplicate, outcome: .duplicate, items: [typed])
            }
        } else if let reference {
            func missing() -> Bool { AgentResolver.resolve(reference, in: vault.agentSharedItems()) == .notAvailable }
            if missing() { await waitForDatabases(request, caller: caller, count: 1) { missing() } }
            switch AgentResolver.resolve(reference, in: vault.agentSharedItems()) {
            case .found(let item, .password):
                candidates = [item]
            case .found:
                return usage("login takes an item, not one of its fields: pp://folder/item.")
            case .notAvailable:
                if closedMayServe { return refuse(.locked, outcome: .locked, items: [typed]) }
                return refuse(.notAvailable, outcome: .notAvailable, items: [typed])
            case .ambiguous(let refs):
                return refuse(.ambiguous, outcome: .ambiguous, items: [typed], refs: refs)
            case .duplicate:
                return refuse(.duplicate, outcome: .duplicate, items: [typed])
            }
        } else {
            return usage("login needs an item reference, or --url to be offered the items for a site.")
        }
        let sharedKeys = Set(vault.agentSharedItems().map { "\($0.database)\u{0}\($0.id.uuidString)" })
        let allCandidatesListed = candidates.allSatisfy { sharedKeys.contains("\($0.database)\u{0}\($0.id.uuidString)") }
        let labels = candidates.map { Self.loginLabel($0) }

        // A site the item does not list needs no browser to refuse, so no extension is poked for it.
        if let effectiveURL, candidates.contains(where: { logins.loginWebsite(of: $0, for: effectiveURL) == nil }) {
            return early(.siteMismatch, site: logins.loginSite(effectiveURL), browser: browser?.displayName, items: labels)
        }
        let target: AgentLoginTarget
        if let resolvedTarget {
            target = resolvedTarget
        } else if let fetched = await logins.loginTarget(browser) {
            target = fetched
        } else {
            return early(.noMatchingTab, site: effectiveURL.flatMap(logins.loginSite), browser: browser?.displayName,
                         items: labels, detail: AgentLoginAnswer.noExtension(in: browser?.displayName))
        }
        if let code = unreachableLogin(candidates, siteDomain: siteLookupDomain) { return refuse(code, outcome: Self.outcome(code), items: labels) }
        var websites: [String] = []
        if let effectiveURL {
            for candidate in candidates {
                guard let website = logins.loginWebsite(of: candidate, for: effectiveURL) else {
                    return early(.siteMismatch, site: logins.loginSite(effectiveURL), browser: target.browser.displayName, items: labels)
                }
                websites.append(website)
            }
            switch target.page {
            case .unknown:
                break
            case .notAWebsite:
                return early(.noMatchingTab, site: logins.loginSite(effectiveURL), browser: target.browser.displayName, items: labels, detail: pageNotAWebsite)
            case .url(let page):
                if !websites.contains(where: { logins.loginAllows(website: $0, on: page) }) {
                    return early(.noMatchingTab, site: logins.loginSite(effectiveURL), browser: target.browser.displayName, items: labels, detail: pageElsewhere)
                }
            }
        } else {
            let item = candidates[0]
            switch target.page {
            case .unknown:
                guard let website = logins.loginWebsite(of: item, for: nil) else {
                    return early(.siteMismatch, site: nil, browser: target.browser.displayName, items: labels, detail: "The item lists no website.")
                }
                websites = [website]
            case .notAWebsite:
                return early(.noMatchingTab, site: nil, browser: target.browser.displayName, items: labels, detail: pageNotAWebsite)
            case .url(let page):
                guard let website = logins.loginWebsite(of: item, for: page) else {
                    return early(.siteMismatch, site: nil, browser: target.browser.displayName, items: labels, detail: pageElsewhere)
                }
                websites = [website]
            }
        }
        let site = logins.loginSite(websites[0]) ?? websites[0]
        let codes = candidates.map { logins.loginCodePlan($0) }

        let delivery = ["fill \(target.browser.displayName) \(site)"]
        // What a standing permission is matched against: the items, the site and the agent (not the project or a program:
        // a login runs no command). Raw never applies.
        var query = AgentGrantQuery(
            caller: caller, kind: .login, raw: false, program: nil, argv: [],
            secrets: candidates.map { AgentResolvedSecret(item: $0, field: .password, delivery: .fill, name: nil, ref: typed) }
        )
        query.site = site
        query.submit = request.submit == true

        /// What a fill came to: the agent's answer, or, for one under a standing permission, the owner must be asked.
        enum Filled {
            case answered(AgentResponse)
            case askOwner(AgentLoginRecheck)
        }

        /// Fills `candidates[index]`, after the owner allowed it (`record` makes the lasting choice, if one was made) or
        /// under a standing permission (`grant`).
        func fill(_ index: Int, grant: String? = nil, record: () -> String? = { nil }) async -> Filled {
            let item = candidates[index]
            if let code = unreachableLogin([item], siteDomain: siteLookupDomain) { return .answered(refuse(code, outcome: Self.outcome(code), items: [labels[index]])) }
            // Still available (visible or matching the site in an open agent-enabled database), and still listing that website, after the wait.
            let livePool = siteLookupDomain.map(loginSitePool(for:)) ?? vault.agentSharedItems()
            guard livePool.contains(where: { $0.id == item.id && $0.database == item.database }), logins.loginWebsite(of: item, for: websites[index]) != nil else {
                return .answered(refuse(.notAvailable, outcome: .notAvailable, items: [labels[index]]))
            }
            // Agent access turned off while the window was up: nothing is filled.
            guard isEnabled() else { return .answered(refuse(.accessOff, outcome: .accessOff, items: [labels[index]])) }
            let started = grant == nil ? record() : nil
            let plan = AgentLoginPlan(
                item: item, website: websites[index], target: target, submit: request.submit == true, code: codes[index], standing: grant != nil
            )
            let end = await logins.login(plan)
            // Withdrawn because access was turned off before any tab took it. A fill a tab took keeps its outcome.
            if case .finished(.timedOut, _, _) = end, !isEnabled() {
                return .answered(refuse(.accessOff, outcome: .accessOff, items: [labels[index]]))
            }
            switch end {
            case .locked:
                return .answered(refuse(.locked, outcome: .locked, items: [labels[index]]))
            case .needsOwner(let recheck):
                // Only a standing fill is checked; one the owner allowed that comes back so filled nothing.
                guard grant != nil else {
                    log(request, caller: caller, outcome: AgentLoginOutcome.noFields.activityOutcome, items: [labels[index]], delivery: delivery)
                    return .answered(loginAnswer(request, AgentLoginAnswer(
                        outcome: .noFields, item: logins.loginOverview(item), site: site, browser: target.browser.displayName, code: nil
                    )))
                }
                return .askOwner(recheck)
            case .finished(let outcome, let code, let detail):
                log(request, caller: caller, outcome: outcome.activityOutcome, grant: grant ?? started, silent: grant != nil, items: [labels[index]], delivery: delivery)
                var answer = loginAnswer(request, AgentLoginAnswer(
                    outcome: outcome,
                    item: logins.loginOverview(item),
                    site: site,
                    browser: target.browser.displayName,
                    code: code,
                    detail: detail
                ))
                answer.by = grant ?? "once"
                return .answered(answer)
            }
        }

        // A standing permission for this item, site and agent: no window. Only for one listed item; an unlisted
        // domain-matched item or a choice among several always asks the owner.
        var recheck: AgentLoginRecheck?
        if candidates.count == 1, allCandidatesListed, let grant = grants.grant(covering: query) {
            if limiter.isBlocked(caller.sessionKey, now: clock()) { return refuse(.tooManyRequests, outcome: .tooManyRequests, items: labels) }
            switch await fill(0, grant: grant) {
            case .answered(let answer): return answer
            case .askOwner(let why): recheck = why
            }
        }

        // One prompt at a time per agent session; a second request waits behind it.
        await acquire(caller.sessionKey)
        defer { release(caller.sessionKey) }
        if Task.isCancelled { return refuse(.timeout, outcome: .timedOut, items: labels) }
        if limiter.blocksPrompt(for: caller, now: clock()) { return refuse(.tooManyRequests, outcome: .tooManyRequests, items: labels) }
        if let code = unreachableLogin(candidates, siteDomain: siteLookupDomain) { return refuse(code, outcome: Self.outcome(code), items: labels) }
        let rows = candidates.indices.map { index in
            AgentApprovalRow(
                title: candidates[index].title,
                folder: candidates[index].folderText,
                field: "username and password",
                delivery: .fill,
                name: nil,
                tooShortToMask: false,
                username: logins.loginOverview(candidates[index])?.username,
                note: Self.codeNote(codes[index])
            )
        }
        var prompt = AgentApprovalPrompt(
            id: UUID(),
            kind: .login,
            raw: false,
            agent: caller.agentName,
            signature: caller.signatureText,
            agentPID: caller.agent?.pid,
            startedIn: Self.startedIn(caller),
            command: nil,
            program: nil,
            project: caller.project,
            reason: request.reason.flatMap { $0.isEmpty ? nil : $0 },
            rows: naming(rows, candidates.map(\.database)),
            site: site,
            browser: target.text,
            submit: request.submit == true,
            via: Self.viaText(request),
            isVerified: Self.isVerifiedCaller(caller)
        )
        if let recheck {
            // No lasting choice: a standing permission already covers this, and could never cover a page like this one.
            prompt.page = recheck.path
            prompt.pageNote = recheck.reason.note
        } else if allCandidatesListed {
            prompt.lasting = grants.lastingChoice(for: query)
        }
        let decision = await ask(prompt)
        let chosen: Int
        switch decision {
        case .allow(let selected) where selected.count == 1 && candidates.indices.contains(selected.first ?? -1),
             .allowLasting(let selected, _) where selected.count == 1 && candidates.indices.contains(selected.first ?? -1):
            chosen = selected.first ?? 0
        case .allow, .allowLasting, .deny:
            limiter.recordDenial(by: caller, now: clock())
            log(request, caller: caller, outcome: .denied, items: labels, delivery: delivery)
            return .error(.denied, id: request.id)
        case .dismissed, .later:
            let code = unreachableLogin(candidates, siteDomain: siteLookupDomain) ?? (vault.agentVaultLocked ? .locked : .timeout)
            log(request, caller: caller, outcome: Self.outcome(code), items: labels, delivery: delivery)
            var answer = AgentResponse.error(code, id: request.id)
            if code == .timeout { answer.detail = notPassedNote }
            return answer
        }
        // A lasting choice is recorded only if the chosen item is STILL listed right now (prevents TOCTOU if
        // visibility was turned off while the approval prompt was open), and never from a window that offered none.
        let filled = await fill(chosen) {
            guard recheck == nil, allCandidatesListed else { return nil }
            let chosenItem = candidates[chosen]
            let stillListed = self.vault.agentSharedItems().contains { $0.id == chosenItem.id && $0.database == chosenItem.database }
            guard stillListed else { return nil }
            return self.grants.approved(query, decision: decision)
        }
        switch filled {
        case .answered(let answer): return answer
        case .askOwner: return refuse(.timeout, outcome: .timedOut, items: labels)  // not reached: only a standing fill asks
        }
    }

    private func loginSitePool(for site: String) -> [AgentItem] {
        var pool = vault.agentItems(matchingSite: site)
        var seen = Set(pool.map { "\($0.database)\u{0}\($0.id.uuidString)" })
        for item in vault.agentSharedItems() where !item.isWallet {
            let key = "\(item.database)\u{0}\(item.id.uuidString)"
            if seen.insert(key).inserted { pool.append(item) }
        }
        return pool
    }

    private func unreachableLogin(_ items: [AgentItem], siteDomain: String?) -> AgentErrorCode? {
        if let code = unreachable(items) { return code }
        guard let siteDomain else { return nil }
        let pool = loginSitePool(for: siteDomain)
        return items.contains(where: { AgentResolver.isDuplicate($0, in: pool) }) ? .duplicate : nil
    }

    private func loginAnswer(_ request: AgentRequest, _ login: AgentLoginAnswer) -> AgentResponse {
        var answer = AgentResponse(type: AgentRequestKind.login.rawValue, id: request.id)
        answer.login = login
        return answer
    }

    /// `https://example.com:8443/` for any address with a scheme and a host: never its path, query or fragment.
    /// A bare host ("github.com/login") gets https, as the site rules read it; scheme and host are lowercased, a default
    /// port dropped, an IPv6 host bracketed.
    static func loggedAddress(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              !host.isEmpty else { return "a web address" }
        let defaultPort = scheme == "https" ? 443 : scheme == "http" ? 80 : nil
        let port = url.port.flatMap { $0 == defaultPort ? nil : $0 }
        let shownHost = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(shownHost)" + (port.map { ":\($0)" } ?? "") + "/"
    }

    /// For the activity log: "Web/GitHub › login".
    static func loginLabel(_ item: AgentItem) -> String {
        (item.folder.isEmpty ? item.title : item.folderText + "/" + item.title) + " › login"
    }

    /// The prompt's line about the two-step code, when the item has one.
    static func codeNote(_ plan: AgentLoginCodePlan) -> String? {
        switch plan {
        case .none: return nil
        case .fill: return "The two-step code is filled too, when the site asks for it."
        case .needsPremium: return "Two-step code not filled: needs PasswordPie Premium."
        }
    }
}
