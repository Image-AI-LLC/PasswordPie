import Foundation
import XCTest
@testable import PasswordPieAgent

/// `save` through the broker with a scripted vault, window and store (docs/AGENTS.md, "Saving a secret"). Every value an
/// agent hands over here starts with "PLANTED-", so a test can look for one where it must not be.
@MainActor
final class SaveTests: XCTestCase {
    private var vault: FakeVault!
    private var approver: FakeApprover!
    private var activity: MemoryActivity!
    private var saves: FakeSaves!
    private let value = "PLANTED-sk_live_7f3a91"
    private var stripe: AgentItem!

    override func setUp() async throws {
        vault = FakeVault()
        approver = FakeApprover()
        activity = MemoryActivity()
        saves = FakeSaves(vault: vault)
        stripe = vault.add("Stripe", password: "", fields: ["API key": "PLANTED-old-key"])
        vault.add("Hidden", password: "PLANTED-hidden", shared: false)
    }

    private func broker(grants: AgentGrantStore? = nil) -> VaultBroker {
        let broker = VaultBroker(vault: vault, approver: approver, grants: grants ?? NoAgentGrants(), activity: activity) { true }
        broker.saves = saves
        broker.mac = "this-mac"
        return broker
    }

    private func answerWith(_ decision: AgentApprovalDecision) {
        approver.onPresent = { [unowned self] _ in
            DispatchQueue.main.async { self.approver.answer(decision) }
        }
    }

    /// Everything the agent, the owner's window and Activity were given, as text.
    private func everything(_ answers: [AgentResponse]) -> String {
        let answerText = answers.map { String(decoding: AgentCoding.encode($0), as: UTF8.self) }.joined()
        let promptText = approver.prompts.map { String(describing: $0) }.joined()
        let encoder = JSONEncoder()
        let logText = activity.records.map { String(decoding: (try? encoder.encode($0)) ?? Data(), as: UTF8.self) }.joined()
        return answerText + promptText + logText
    }

    // MARK: A new item, a change

    func testANewItemIsProposedShownWithoutItsValueAndSavedOnSave() async throws {
        answerWith(.allow([0]))
        let answer = await broker().handle(.save("pp://Agents/Cloudflare/API token", value: value, reason: "Deploy token"), from: Callers.make())
        XCTAssertNil(answer.errorCode, answer.detail ?? "")
        XCTAssertEqual(answer.save?.outcome, .saved)
        XCTAssertEqual(answer.save?.change, .newItem)
        let prompt = try XCTUnwrap(approver.prompts.first)
        XCTAssertEqual(prompt.kind, .save)
        XCTAssertEqual(prompt.rows.map(\.title), ["Cloudflare"])
        XCTAssertEqual(prompt.rows.map(\.folder), ["Agents"])
        XCTAssertEqual(prompt.rows.map(\.field), ["field API token"])
        XCTAssertEqual(prompt.rows.map(\.note), ["a new item"])
        XCTAssertEqual(prompt.reason, "Deploy token")
        let made = try XCTUnwrap(vault.agentSharedItems().first { $0.title == "Cloudflare" })
        XCTAssertEqual(vault.values[made.id]?[.custom("API token")], Data(value.utf8), "saved into the item")
        XCTAssertEqual(answer.save?.ref, AgentReference.id(made.id, field: .custom("API token")))
        XCTAssertEqual(saves.kept.map(\.state), [.saved])
        XCTAssertNil(saves.kept[0].value, "a saved proposal keeps no value")
        XCTAssertEqual(saves.kept[0].savedInWindow, true)
        XCTAssertEqual(saves.writes, ["saveNow"], "the item and the record in one write, and nothing before it")
        XCTAssertEqual(activity.records.map(\.outcome), [.saved])
        XCTAssertEqual(activity.records.first?.kind, "save")
        XCTAssertEqual(activity.records.first?.items, ["Agents/Cloudflare › field API token"])
        XCTAssertEqual(activity.records.first?.delivery, ["save: new item"])
        XCTAssertFalse(everything([answer]).contains("PLANTED-sk"), "no value in the answer, the window or Activity")
    }

    func testAChangeToASharedItemSaysSoAndNamesTheItem() async throws {
        answerWith(.allow([0]))
        let answer = await broker().handle(.save("pp://Agents/Stripe/API key", value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.change, .changed)
        XCTAssertEqual(approver.prompts.first?.rows.first?.note, "changes it: the value it has now goes into the item's history")
        XCTAssertEqual(approver.prompts.first?.rows.first?.item, stripe.id)
        XCTAssertEqual(saves.kept.first?.item, stripe.id)
        XCTAssertEqual(vault.values[stripe.id]?[.custom("API key")], Data(value.utf8))
        XCTAssertFalse(everything([answer]).contains("PLANTED"), "neither the new value nor the old one")
    }

    /// The agent hears the same whether the value it hands over is the one the item holds or another: a save is not a way
    /// to test a guess.
    func testTheAnswerDoesNotDependOnWhatTheItemHolds() async throws {
        answerWith(.allow([0]))
        let same = await broker().handle(.save("pp://Agents/Stripe/API key", value: "PLANTED-old-key"), from: Callers.make())
        let other = await broker().handle(.save("pp://Agents/Stripe/API key", value: "PLANTED-guess"), from: Callers.make(session: "agent:101:1"))
        XCTAssertEqual(same.save?.outcome, other.save?.outcome)
        XCTAssertEqual(same.save?.change, other.save?.change)
        XCTAssertEqual(same.save?.ref, other.save?.ref)
        XCTAssertEqual(approver.prompts.count, 2, "the same value is asked about too")
    }

    // MARK: Asking, every time

    func testNoStandingPermissionCoversASave() async throws {
        let grants = GrantEverything()
        answerWith(.allow([0]))
        _ = await broker(grants: grants).handle(.save("pp://Agents/Stripe/API key", value: value), from: Callers.make())
        XCTAssertEqual(approver.prompts.count, 1, "the window opens with a grant that would cover anything")
        XCTAssertEqual(grants.asked, 0, "no grant is consulted")
        XCTAssertEqual(approver.prompts.first?.lasting, .notOffered, "and the window offers none")
    }

    func testDecideLaterLeavesItPendingAndUnreadable() async throws {
        answerWith(.later)
        let broker = broker()
        let answer = await broker.handle(.save("pp://Agents/Cloudflare token", value: value), from: Callers.make())
        XCTAssertNil(answer.errorCode)
        XCTAssertEqual(answer.save?.outcome, .pending)
        let id = try XCTUnwrap(answer.save?.proposal)
        XCTAssertEqual(saves.kept.map(\.id), [id])
        XCTAssertEqual(saves.kept.first?.state, .pending)
        XCTAssertNil(saves.kept.first?.savedInWindow)
        XCTAssertEqual(saves.writes, ["propose"])
        XCTAssertEqual(activity.records.map(\.outcome), [.waiting])
        // Not an item until it is saved: the agent cannot use it.
        answerWith(.allow([0]))
        let used = await broker.handle(.use([AgentSecretRequest(name: "T", ref: "pp://Agents/Cloudflare token", delivery: .env)]), from: Callers.make())
        XCTAssertEqual(used.errorCode, .notAvailable)
        let read = await broker.handle(.read("pp://Agents/Cloudflare token"), from: Callers.make())
        XCTAssertEqual(read.errorCode, .notAvailable)
        XCTAssertFalse(everything([answer, used, read]).contains("PLANTED-sk"))
    }

    func testAPendingChangeLeavesTheOldValueInUse() async throws {
        answerWith(.later)
        let broker = broker()
        _ = await broker.handle(.save("pp://Agents/Stripe/API key", value: value), from: Callers.make())
        answerWith(.allow([0]))
        let used = await broker.handle(.use([AgentSecretRequest(name: "K", ref: "pp://Agents/Stripe/API key", delivery: .env)]), from: Callers.make())
        XCTAssertEqual(used.secrets?.first?.value, "PLANTED-old-key")
    }

    // MARK: Nothing is kept before the owner answers

    func testNothingIsStoredWhileTheWindowIsOpen() async throws {
        var storedWhenShown: [String]?
        approver.onPresent = { [unowned self] _ in
            storedWhenShown = saves.writes + saves.kept.map(\.id)
            DispatchQueue.main.async { self.approver.answer(.later) }
        }
        let answer = await broker().handle(.save("pp://Agents/A", value: value), from: Callers.make())
        XCTAssertEqual(storedWhenShown, [], "nothing written before the owner answered")
        XCTAssertEqual(answer.save?.outcome, .pending)
    }

    func testRejectingStoresNothingAndCountsTowardTheRateLimit() async throws {
        answerWith(.deny)
        let broker = broker()
        let first = await broker.handle(.save("pp://Agents/A", value: value), from: Callers.make())
        XCTAssertEqual(first.errorCode, .denied)
        XCTAssertTrue(saves.kept.isEmpty, "a rejected save leaves no record")
        XCTAssertEqual(saves.writes, [])
        XCTAssertEqual(activity.records.last?.outcome, .rejected)
        _ = await broker.handle(.save("pp://Agents/B", value: value), from: Callers.make())
        _ = await broker.handle(.save("pp://Agents/C", value: value), from: Callers.make())
        let blocked = await broker.handle(.save("pp://Agents/D", value: value), from: Callers.make())
        XCTAssertEqual(blocked.errorCode, .tooManyRequests)
        XCTAssertEqual(approver.prompts.count, 3)
        XCTAssertNil(vault.agentSharedItems().first { $0.title == "A" }, "nothing was saved")
        XCTAssertTrue(saves.kept.isEmpty)
    }

    /// The window's two minutes pass with the tool still connected and the database open: the save waits in the list.
    func testAWindowNobodyAnswersKeepsItWaiting() async throws {
        let broker = broker()
        broker.approvalSeconds = 0.1
        let answer = await broker.handle(.save("pp://Agents/Unanswered", value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending)
        XCTAssertEqual(saves.kept.map(\.state), [.pending])
        XCTAssertEqual(approver.withdrawn.count, 1, "the window was taken away")
        XCTAssertEqual(activity.records.map(\.outcome), [.waiting])
    }

    func testAToolThatHangsUpWithTheWindowOpenLeavesNothing() async throws {
        let broker = broker()
        let task = Task { @MainActor in await broker.handle(.save("pp://Agents/Gone", value: self.value), from: Callers.make()) }
        approver.onPresent = { _ in task.cancel() }
        let answer = await task.value
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertEqual(saves.writes, [])
        XCTAssertEqual(activity.records.map(\.outcome), [.timedOut])
        XCTAssertEqual(approver.prompts.count, 1)
    }

    func testAToolThatHangsUpWhileWaitingForAnUnlockLeavesNothing() async throws {
        vault.locked = true
        let broker = broker()
        let task = Task { @MainActor in await broker.handle(.save("pp://Agents/Gone", value: self.value, wait: 30), from: Callers.make()) }
        let waiting = await eventually { !broker.waiting.isEmpty }
        XCTAssertTrue(waiting)
        task.cancel()
        let answer = await task.value
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertTrue(approver.prompts.isEmpty)
        XCTAssertEqual(activity.records.map(\.outcome), [.timedOut])
    }

    func testAToolThatHangsUpWhileWaitingItsTurnLeavesNothing() async throws {
        let broker = broker()
        let first = Task { @MainActor in await broker.handle(.save("pp://Agents/First", value: self.value), from: Callers.make()) }
        let shown = await eventually { self.approver.showing == 1 }
        XCTAssertTrue(shown)
        let second = Task { @MainActor in await broker.handle(.save("pp://Agents/Second", value: self.value), from: Callers.make()) }
        for _ in 0..<20 { await Task.yield() }
        second.cancel()
        approver.answer(.later)
        let firstAnswer = await first.value
        let secondAnswer = await second.value
        XCTAssertEqual(firstAnswer.save?.outcome, .pending)
        XCTAssertEqual(secondAnswer.errorCode, .timeout)
        XCTAssertEqual(saves.kept.map(\.title), ["First"], "only the one the owner answered")
        XCTAssertEqual(approver.prompts.count, 1)
    }

    func testTheDatabaseLockingWithTheWindowOpenLeavesNothing() async throws {
        approver.onPresent = { [unowned self] _ in
            vault.locked = true
            DispatchQueue.main.async { self.approver.answer(.dismissed) }
        }
        let answer = await broker().handle(.save("pp://Agents/A", value: value), from: Callers.make())
        XCTAssertEqual(answer.errorCode, .locked)
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertEqual(activity.records.map(\.outcome), [.locked])
    }

    func testOnAnUnattendedMacASaveWaitsAtOnceWithNoWindow() async throws {
        let broker = broker()
        broker.isUnattended = { true }
        let answer = await broker.handle(.save("pp://Agents/Night", value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending)
        XCTAssertTrue(approver.prompts.isEmpty)
        XCTAssertEqual(saves.kept.map(\.state), [.pending])
        XCTAssertEqual(activity.records.map(\.outcome), [.waiting])
        XCTAssertFalse(everything([answer]).contains("PLANTED-sk"))
    }

    func testLockedWaitsThenAnswersLockedAndKeepsNothing() async throws {
        vault.locked = true
        let answer = await broker().handle(.save("pp://Agents/A", value: value, wait: 0), from: Callers.make())
        XCTAssertEqual(answer.errorCode, .locked)
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    func testDecideLaterThatCannotBeWrittenSaysNothingWasSaved() async throws {
        saves.failWrites = true
        answerWith(.later)
        let answer = await broker().handle(.save("pp://Agents/A", value: value), from: Callers.make())
        XCTAssertEqual(answer.errorCode, .appUnavailable)
        XCTAssertEqual(answer.detail, "PasswordPie could not write the agents database, so nothing was saved.")
    }

    /// Saved in the window, but the item went away meanwhile: it waits in the list instead, where the owner sees why.
    func testASaveInTheWindowThatCannotBeWrittenWaitsInstead() async throws {
        saves.failSaveNow = true
        answerWith(.allow([0]))
        let answer = await broker().handle(.save("pp://Agents/Stripe/API key", value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending)
        XCTAssertEqual(saves.writes, ["saveNow", "propose"])
        XCTAssertEqual(saves.kept.map(\.state), [.pending])
        XCTAssertEqual(activity.records.map(\.outcome), [.waiting])
        XCTAssertEqual(vault.values[stripe.id]?[.custom("API key")], Data("PLANTED-old-key".utf8))
    }

    // MARK: Limits

    func testAtMostTwentyWait() async throws {
        answerWith(.later)
        let broker = broker()
        for index in 0..<AgentProposals.maxPending {
            let answer = await broker.handle(.save("pp://Agents/K\(index)", value: value), from: Callers.make(session: "agent:\(index):1", agent: "agent\(index)"))
            XCTAssertEqual(answer.save?.outcome, .pending)
        }
        let over = await broker.handle(.save("pp://Agents/Over", value: value), from: Callers.make())
        XCTAssertEqual(over.errorCode, .tooManyRequests)
        XCTAssertEqual(approver.prompts.count, AgentProposals.maxPending, "refused before any window")
        XCTAssertEqual(over.detail, "20 saves already wait for the owner and this one was not kept. Tell the owner to save or reject them in PasswordPie > Preferences > Agents, then save again.")
        let sentence = AgentRefusal.line(.tooManyRequests, detail: over.detail)
        XCTAssertTrue(sentence.contains("Preferences > Agents"), sentence)
        XCTAssertFalse(sentence.contains("denied"), sentence)
        XCTAssertTrue(AgentRefusal.line(.tooManyRequests).contains("denied"), "the denial limit keeps its words")
    }

    func testFiveWaitPerAgentAndTheSixthIsRefusedBeforeAnyWindow() async throws {
        answerWith(.later)
        let broker = broker()
        for index in 0..<AgentProposals.maxPendingPerAgent {
            let answer = await broker.handle(.save("pp://Agents/K\(index)", value: value), from: Callers.make(session: "agent:\(index):1"))
            XCTAssertEqual(answer.save?.outcome, .pending)
        }
        // Another session of the same agent program counts with it.
        let over = await broker.handle(.save("pp://Agents/Over", value: value), from: Callers.make(session: "agent:99:1"))
        XCTAssertEqual(over.errorCode, .tooManyRequests)
        XCTAssertEqual(over.detail, "5 saves from this agent already wait for the owner and this one was not kept. Tell the owner to save or reject them in PasswordPie > Preferences > Agents, then save again.")
        XCTAssertEqual(approver.prompts.count, AgentProposals.maxPendingPerAgent, "refused before any window")
        XCTAssertEqual(activity.records.last?.outcome, .tooManyRequests)
        let other = await broker.handle(.save("pp://Agents/Theirs", value: value), from: Callers.make(session: "agent:300:1", agent: "codex"))
        XCTAssertEqual(other.save?.outcome, .pending, "another agent still gets through")
        // While five of this agent wait, no window opens, whatever the owner would answer.
        answerWith(.allow([0]))
        let saved = await broker.handle(.save("pp://Agents/Now", value: value), from: Callers.make(session: "agent:98:1"))
        XCTAssertEqual(saved.errorCode, .tooManyRequests, "the window does not open while five wait")
    }

    func testFiveKeptInAnHourThenRefusedUntilTheHourHasPassed() async throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        saves.clock = { now }
        let broker = broker()
        broker.clock = { now }
        // Saved in their windows: they never waited, and do not count.
        answerWith(.allow([0]))
        for index in 0..<AgentProposals.maxKeptPerHour {
            let answer = await broker.handle(.save("pp://Agents/S\(index)", value: value), from: Callers.make())
            XCTAssertEqual(answer.save?.outcome, .saved)
        }
        answerWith(.later)
        for index in 0..<AgentProposals.maxKeptPerHour {
            let answer = await broker.handle(.save("pp://Agents/L\(index)", value: value), from: Callers.make())
            XCTAssertEqual(answer.save?.outcome, .pending, "saved in the window does not count")
            now += 60
        }
        for proposal in saves.kept where proposal.state == .pending { _ = await broker.rejectProposal(proposal.id) }
        XCTAssertEqual(saves.kept.filter { $0.state == .pending }.count, 0)
        let prompts = approver.prompts.count
        let tooFast = await broker.handle(.save("pp://Agents/Over", value: value), from: Callers.make())
        XCTAssertEqual(tooFast.errorCode, .tooManyRequests)
        XCTAssertEqual(tooFast.detail, "5 saves from this agent were kept waiting in the last hour and this one was not kept. Try again later.")
        XCTAssertEqual(approver.prompts.count, prompts, "refused before any window")
        let other = await broker.handle(.save("pp://Agents/Theirs", value: value), from: Callers.make(session: "agent:300:1", agent: "codex"))
        XCTAssertEqual(other.save?.outcome, .pending, "another agent still gets through")
        now += AgentProposals.rateWindow
        let later = await broker.handle(.save("pp://Agents/NextHour", value: value), from: Callers.make())
        XCTAssertEqual(later.save?.outcome, .pending, "an hour after the first, one more")
    }

    func testTheLimitsInOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func proposal(_ id: String, agent: String, state: AgentProposal.State = .pending, minutesAgo: Double = 1, inWindow: Bool? = nil) -> AgentProposal {
            var made = AgentProposal(
                id: id, created: now.addingTimeInterval(-minutesAgo * 60), mac: "m", agent: agent, agentName: agent, signature: "s", project: "/p",
                reason: nil, via: nil, item: nil, folder: ["Agents"], title: id, field: .password, change: .newItem, value: Data("PLANTED-x".utf8)
            )
            made.savedInWindow = inWindow
            return state == .pending ? made : made.answered(state, at: now)
        }
        XCTAssertNil(AgentProposals([]).refusal(keepingFor: "a", now: now))
        let fourWaiting = (0..<4).map { proposal("w\($0)", agent: "a") }
        XCTAssertNil(AgentProposals(fourWaiting).refusal(keepingFor: "a", now: now))
        XCTAssertEqual(AgentProposals(fourWaiting + [proposal("w4", agent: "a")]).refusal(keepingFor: "a", now: now), .agentFull)
        XCTAssertNil(AgentProposals(fourWaiting + [proposal("w4", agent: "a")]).refusal(keepingFor: "b", now: now), "another agent")
        // Answered since, they still count for the hour; saved in a window, or older than an hour, they do not.
        let answered = (0..<5).map { proposal("r\($0)", agent: "a", state: .rejected) }
        XCTAssertEqual(AgentProposals(answered).refusal(keepingFor: "a", now: now), .tooFast)
        let inWindow = (0..<5).map { proposal("s\($0)", agent: "a", state: .saved, inWindow: true) }
        XCTAssertNil(AgentProposals(inWindow).refusal(keepingFor: "a", now: now))
        let old = (0..<5).map { proposal("o\($0)", agent: "a", state: .rejected, minutesAgo: 61) }
        XCTAssertNil(AgentProposals(old).refusal(keepingFor: "a", now: now))
        let twenty = (0..<20).map { proposal("t\($0)", agent: "x\($0)", minutesAgo: 120) }
        XCTAssertEqual(AgentProposals(twenty).refusal(keepingFor: "a", now: now), .full)
        // The agent hears about its own limit first.
        XCTAssertEqual(AgentProposals(twenty + fourWaiting + [proposal("w4", agent: "a")]).refusal(keepingFor: "a", now: now), .agentFull)
        XCTAssertEqual(AgentProposals(twenty + answered).refusal(keepingFor: "a", now: now), .tooFast)
        // An approved command's output: kept whatever the limits say, not counted for the hour, counted as waiting.
        var output = proposal("c0", agent: "a")
        output.approvedCommand = true
        XCTAssertNil(AgentProposals(twenty + fourWaiting + [proposal("w4", agent: "a")] + answered).refusal(keeping: output, now: now))
        XCTAssertEqual(AgentProposals(twenty + answered).refusal(keeping: proposal("n0", agent: "a"), now: now), .tooFast)
        let outputs = (0..<5).map { index -> AgentProposal in
            var made = proposal("c\(index)", agent: "a")
            made.approvedCommand = true
            return made
        }
        XCTAssertEqual(AgentProposals(outputs).refusal(keepingFor: "a", now: now), .agentFull, "they wait")
        XCTAssertNil(AgentProposals(outputs.map { $0.answered(.rejected, at: now) }).refusal(keepingFor: "a", now: now), "not counted for the hour")
    }

    func testSavesAskedForTogetherLeaveAtMostTwentyWaiting() async throws {
        answerWith(.later)
        // Every request passes the count before any is kept, as when the writes are slow.
        saves.beforeKeeping = { await Task.yield() }
        let broker = broker()
        let answers = await withTaskGroup(of: AgentResponse.self) { group in
            for index in 0..<(AgentProposals.maxPending + 10) {
                group.addTask { @MainActor in
                    await broker.handle(.save("pp://Agents/T\(index)", value: self.value), from: Callers.make(session: "agent:\(index):1", agent: "agent\(index)"))
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(saves.kept.filter { $0.state == .pending }.count, AgentProposals.maxPending)
        XCTAssertEqual(answers.filter { $0.errorCode == .tooManyRequests }.count, 10)
    }

    func testSavesOfOneAgentSentTogetherLeaveAtMostFiveWaiting() async throws {
        saves.beforeKeeping = { await Task.yield() }
        let broker = broker()
        broker.isUnattended = { true }
        let answers = await withTaskGroup(of: AgentResponse.self) { group in
            for index in 0..<10 {
                group.addTask { @MainActor in
                    await broker.handle(.save("pp://Agents/T\(index)", value: self.value), from: Callers.make(session: "agent:\(index):1"))
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(saves.kept.filter { $0.state == .pending }.count, AgentProposals.maxPendingPerAgent)
        XCTAssertEqual(answers.filter { $0.errorCode == .tooManyRequests }.count, 5)
    }

    func testASaveWithNoValueNoCommandAndNoTicketRunsNothing() async throws {
        var ask = AgentRequest.save("pp://Agents/Cloudflare/API token", value: value)
        ask.value = nil
        let answer = await broker().handle(ask, from: Callers.make())
        XCTAssertEqual(answer.errorCode, .usage)
        XCTAssertEqual(answer.detail, "Nothing to save: the value was empty.")
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertTrue(approver.prompts.isEmpty)
        XCTAssertNil(answer.ticket)
    }

    // MARK: Reject All

    func testRejectAllIsOneWriteAndOneActivityLineEach() async throws {
        answerWith(.later)
        let broker = broker()
        _ = await broker.handle(.save("pp://Agents/One", value: value), from: Callers.make())
        _ = await broker.handle(.save("pp://Agents/Two", value: value), from: Callers.make(session: "agent:300:1", agent: "codex"))
        var elsewhere = saves.kept[0]
        elsewhere.id = "ELSEWHERE"
        elsewhere.mac = "another-mac"
        saves.kept.append(elsewhere)
        let before = activity.records.count
        let rejected = await broker.rejectAllProposals()
        XCTAssertEqual(rejected, 3, "those made on another Mac too")
        XCTAssertEqual(saves.writes.filter { $0 == "rejectAll" }.count, 1)
        XCTAssertEqual(saves.writes.filter { $0 == "reject" }.count, 0)
        XCTAssertEqual(saves.kept.map(\.state), [.rejected, .rejected, .rejected])
        XCTAssertTrue(saves.kept.allSatisfy { $0.value == nil }, "the values are gone")
        let lines = activity.records.dropFirst(before)
        XCTAssertEqual(lines.map(\.outcome), [.rejected, .rejected, .rejected])
        XCTAssertEqual(Set(lines.map(\.agent)), ["Claude Code", "Codex"])
        let none = await broker.rejectAllProposals()
        XCTAssertEqual(none, 0)
        XCTAssertEqual(saves.writes.filter { $0 == "rejectAll" }.count, 1, "nothing waits: nothing written")
        XCTAssertFalse(everything([]).contains("PLANTED-sk"))
    }

    func testRejectAllThatCannotBeWrittenSaysSo() async throws {
        answerWith(.later)
        let broker = broker()
        _ = await broker.handle(.save("pp://Agents/One", value: value), from: Callers.make())
        saves.failWrites = true
        let before = activity.records.count
        let rejected = await broker.rejectAllProposals()
        XCTAssertNil(rejected)
        XCTAssertEqual(activity.records.count, before, "nothing rejected, no line")
    }

    private static func pending(_ index: Int) -> AgentProposal {
        AgentProposal(
            id: "p\(index)", created: Date(), mac: "this-mac", agent: "a", agentName: "a", signature: "s", project: "/p", reason: nil, via: nil,
            item: nil, folder: ["Agents"], title: "P\(index)", field: .password, change: .newItem, value: Data("PLANTED-x".utf8)
        )
    }

    // MARK: A command's output (passwordpie_save): approved before it runs

    private func approve(_ broker: VaultBroker, _ ref: String = "pp://Agents/Shop/API key", caller: AgentCaller = Callers.make()) async throws -> String {
        answerWith(.allow([0]))
        let approved = await broker.handle(.saveCommand(ref), from: caller)
        XCTAssertNil(approved.errorCode, approved.detail ?? "")
        approver.onPresent = nil
        return try XCTUnwrap(approved.ticket)
    }

    func testACommandIsShownWithWhereItsOutputGoesAndNothingIsStored() async throws {
        var storedWhenShown: [String]?
        approver.onPresent = { [unowned self] _ in
            storedWhenShown = saves.writes
            DispatchQueue.main.async { self.approver.answer(.allow([0])) }
        }
        let grants = GrantEverything()
        let broker = broker(grants: grants)
        broker.isUnattended = { true }
        let answer = await broker.handle(.saveCommand("pp://Agents/Stripe/API key", argv: ["sh", "-c", "openssl rand -hex 32"], program: "/bin/sh"), from: Callers.make())
        XCTAssertEqual(storedWhenShown, [])
        let prompt = try XCTUnwrap(approver.prompts.first, "the window opens on an unattended Mac too")
        XCTAssertEqual(prompt.kind, .save)
        XCTAssertEqual(prompt.command, "sh -c 'openssl rand -hex 32'")
        XCTAssertEqual(prompt.program, "/bin/sh")
        XCTAssertEqual(prompt.folder, "/tmp/project", "the folder the command runs in, as the app read it from the tool")
        XCTAssertEqual(prompt.rows.map(\.title), ["Stripe"])
        XCTAssertEqual(prompt.rows.map(\.folder), ["Agents"])
        XCTAssertEqual(prompt.rows.map(\.field), ["field API key"])
        XCTAssertEqual(prompt.rows.map(\.note), ["changes it: the value it has now goes into the item's history"])
        XCTAssertEqual(prompt.reason, "Webhook signing key")
        XCTAssertEqual(prompt.lasting, .notOffered)
        XCTAssertEqual(prompt.via, "through MCP")
        let ticket = try XCTUnwrap(answer.ticket)
        XCTAssertEqual(ticket.count, 64)
        XCTAssertTrue(ticket.allSatisfy { $0.isHexDigit })
        XCTAssertNil(answer.save)
        XCTAssertTrue(saves.kept.isEmpty, "approving the command stores nothing")
        XCTAssertEqual(saves.writes, [])
        XCTAssertEqual(grants.asked, 0, "no grant is consulted")
        let line = try XCTUnwrap(activity.records.last)
        XCTAssertEqual(line.outcome, .commandApproved)
        XCTAssertEqual(line.command, "sh -c 'openssl rand -hex 32'")
        XCTAssertEqual(line.items, ["Agents/Stripe › field API key"])
        XCTAssertEqual(line.delivery, ["save: change"])
        XCTAssertEqual(line.kind, "save")
        XCTAssertEqual(line.via, "MCP")
        XCTAssertEqual(AgentOutcome.commandApproved.rawValue, "command approved")
    }

    func testARejectedOrUnansweredCommandGetsNoTicket() async throws {
        answerWith(.deny)
        let broker = broker()
        let denied = await broker.handle(.saveCommand("pp://Agents/A"), from: Callers.make())
        XCTAssertEqual(denied.errorCode, .denied)
        XCTAssertNil(denied.ticket)
        XCTAssertEqual(activity.records.last?.outcome, .rejected)
        approver.onPresent = nil
        broker.approvalSeconds = 0.1
        let unanswered = await broker.handle(.saveCommand("pp://Agents/B"), from: Callers.make(session: "agent:101:1"))
        XCTAssertEqual(unanswered.errorCode, .timeout)
        XCTAssertNil(unanswered.ticket)
        XCTAssertEqual(activity.records.last?.outcome, .timedOut)
        // No Decide Later here: there is no value yet.
        answerWith(.later)
        let later = await broker.handle(.saveCommand("pp://Agents/C"), from: Callers.make(session: "agent:102:1"))
        XCTAssertEqual(later.errorCode, .timeout)
        approver.onPresent = { [unowned self] _ in
            vault.locked = true
            DispatchQueue.main.async { self.approver.answer(.dismissed) }
        }
        let locked = await broker.handle(.saveCommand("pp://Agents/D"), from: Callers.make(session: "agent:103:1"))
        XCTAssertEqual(locked.errorCode, .locked)
        XCTAssertNil(locked.ticket)
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertEqual(saves.writes, [])
        // Rejecting counts toward the denial limit.
        vault.locked = false
        answerWith(.deny)
        _ = await broker.handle(.saveCommand("pp://Agents/E"), from: Callers.make())
        _ = await broker.handle(.saveCommand("pp://Agents/F"), from: Callers.make())
        let blocked = await broker.handle(.saveCommand("pp://Agents/G"), from: Callers.make())
        XCTAssertEqual(blocked.errorCode, .tooManyRequests)
    }

    func testACommandHangingUpWithTheWindowOpenGetsNoTicket() async throws {
        let broker = broker()
        let task = Task { @MainActor in await broker.handle(.saveCommand("pp://Agents/Gone"), from: Callers.make()) }
        approver.onPresent = { _ in task.cancel() }
        let answer = await task.value
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertNil(answer.ticket)
        XCTAssertEqual(activity.records.map(\.outcome), [.timedOut])
    }

    func testACommandOverALimitIsRefusedBeforeAnyWindow() async throws {
        answerWith(.later)
        let broker = broker()
        for index in 0..<AgentProposals.maxPendingPerAgent {
            _ = await broker.handle(.save("pp://Agents/K\(index)", value: value), from: Callers.make())
        }
        let prompts = approver.prompts.count
        let over = await broker.handle(.saveCommand("pp://Agents/Over"), from: Callers.make())
        XCTAssertEqual(over.errorCode, .tooManyRequests)
        XCTAssertNil(over.ticket)
        XCTAssertEqual(approver.prompts.count, prompts)
    }

    func testACommandWaitsForAnUnlockAsAnyRequest() async throws {
        vault.locked = true
        let broker = broker()
        let answer = await broker.handle(.saveCommand("pp://Agents/A", wait: 0), from: Callers.make())
        XCTAssertEqual(answer.errorCode, .locked)
        XCTAssertTrue(approver.prompts.isEmpty)
    }

    func testTheOutputIsSavedWithTheTicketAndNoSecondWindow() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Shop/API key")
        let answer = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertNil(answer.errorCode, answer.detail ?? "")
        XCTAssertEqual(answer.save?.outcome, .saved)
        XCTAssertEqual(answer.save?.change, .newItem)
        XCTAssertNil(answer.ticket)
        XCTAssertEqual(approver.prompts.count, 1, "one window")
        let made = try XCTUnwrap(vault.agentSharedItems().first { $0.title == "Shop" })
        XCTAssertEqual(vault.values[made.id]?[.custom("API key")], Data(value.utf8))
        XCTAssertEqual(answer.save?.ref, AgentReference.id(made.id, field: .custom("API key")))
        XCTAssertEqual(saves.writes, ["saveNow"])
        XCTAssertEqual(saves.kept.map(\.state), [.saved])
        XCTAssertEqual(saves.kept.first?.savedInWindow, true)
        XCTAssertEqual(saves.kept.first?.reason, "Webhook signing key", "from the approval, not from the second request")
        XCTAssertEqual(saves.kept.first?.via, "MCP")
        XCTAssertEqual(activity.records.map(\.outcome), [.commandApproved, .saved])
        XCTAssertEqual(activity.records.map(\.command), ["openssl rand -hex 32", "openssl rand -hex 32"])
        XCTAssertFalse(everything([answer]).contains("PLANTED-sk"))
        // Good once.
        let again = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: "PLANTED-again"), from: Callers.make())
        XCTAssertEqual(again.errorCode, .usage)
        XCTAssertEqual(again.detail, "The approval for this command is no longer valid. Nothing was saved.")
        XCTAssertEqual(saves.writes, ["saveNow"])
        XCTAssertEqual(activity.records.last?.outcome, .usage)
        XCTAssertEqual(vault.values[made.id]?[.custom("API key")], Data(value.utf8))
    }

    func testATicketIsForItsOwnProcessSessionAndReferenceOnly() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Shop/API key")
        var otherProcess = Callers.make()
        otherProcess.cli = AgentProcess(pid: 201, startTime: 2, path: otherProcess.cli.path, name: "passwordpie")
        var restarted = Callers.make()
        restarted.cli = AgentProcess(pid: 200, startTime: 3, path: restarted.cli.path, name: "passwordpie")
        var otherAgent = Callers.make(agent: "codex")
        otherAgent.sessionKey = "agent:100:1"
        for caller in [otherProcess, restarted, Callers.make(session: "agent:555:1"), otherAgent] {
            let refused = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: caller)
            XCTAssertEqual(refused.errorCode, .usage)
            XCTAssertEqual(refused.detail, "The approval for this command is no longer valid. Nothing was saved.")
        }
        let guessed = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: String(repeating: "0", count: 64), value: value), from: Callers.make())
        XCTAssertEqual(guessed.errorCode, .usage)
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertEqual(saves.writes, [])
        // Another caller did not use it up; another reference from the right caller does.
        let elsewhere = await broker.handle(.saveOutput("pp://Agents/Stripe/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(elsewhere.errorCode, .usage)
        let late = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(late.errorCode, .usage, "used up by the wrong reference")
        XCTAssertEqual(vault.values[stripe.id]?[.custom("API key")], Data("PLANTED-old-key".utf8))
        XCTAssertNil(vault.agentSharedItems().first { $0.title == "Shop" })
        XCTAssertTrue(saves.kept.isEmpty)
        XCTAssertEqual(Set(activity.records.dropFirst().map(\.outcome)), [.usage])
    }

    func testAnotherCallerDoesNotUseUpTheTicket() async throws {
        let broker = broker()
        let ticket = try await approve(broker)
        _ = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make(session: "agent:555:1"))
        let mine = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(mine.save?.outcome, .saved)
    }

    func testATicketEndsWithTheCommandsTime() async throws {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let broker = broker()
        broker.clock = { now }
        saves.clock = { now }
        answerWith(.allow([0]))
        let approved = await broker.handle(.saveCommand("pp://Agents/Shop/API key", seconds: 60), from: Callers.make())
        let ticket = try XCTUnwrap(approved.ticket)
        now += 60 + 30 + 1
        let late = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(late.errorCode, .usage)
        XCTAssertEqual(late.detail, "The approval for this command is no longer valid. Nothing was saved.")
        XCTAssertTrue(saves.kept.isEmpty)
        let inTime = await broker.handle(.saveCommand("pp://Agents/Shop/API key", seconds: 60), from: Callers.make())
        now += 60 + 29
        let saved = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: try XCTUnwrap(inTime.ticket), value: value), from: Callers.make())
        XCTAssertEqual(saved.save?.outcome, .saved)
    }

    func testAFailedCommandWritesItsActivityLineAndNothingElse() async throws {
        let broker = broker()
        let ticket = try await approve(broker)
        let answer = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, failed: .exit), from: Callers.make())
        XCTAssertNil(answer.errorCode)
        XCTAssertNil(answer.save)
        XCTAssertEqual(saves.writes, [])
        XCTAssertEqual(activity.records.map(\.outcome), [.commandApproved, .commandFailed])
        XCTAssertEqual(activity.records.last?.command, "openssl rand -hex 32")
        XCTAssertEqual(activity.records.last?.items, ["Agents/Shop › field API key"])
        XCTAssertEqual(AgentOutcome.commandFailed.rawValue, "command failed, nothing saved")
        let reused = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(reused.errorCode, .usage, "the ticket went with the failure")
    }

    func testTheOutputIsCheckedAsAnySaveValue() async throws {
        let broker = broker()
        let empty = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: try await approve(broker), value: ""), from: Callers.make())
        XCTAssertEqual(empty.errorCode, .usage)
        var binary = AgentRequest.saveOutput("pp://Agents/Shop/API key", ticket: try await approve(broker))
        binary.setSaved(Data([0xFF, 0xFE]))
        let notText = await broker.handle(binary, from: Callers.make())
        XCTAssertEqual(notText.errorCode, .usage)
        XCTAssertTrue(saves.kept.isEmpty)
    }

    func testALockBetweenApprovalAndOutputKeepsItWaiting() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Stripe/API key")
        vault.locked = true
        broker.vaultStateChanged()
        vault.locked = false
        broker.vaultStateChanged()
        let answer = await broker.handle(.saveOutput("pp://Agents/Stripe/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending)
        XCTAssertEqual(saves.writes, ["propose"], "not written into the item without the owner's Save")
        XCTAssertEqual(saves.kept.map(\.state), [.pending])
        XCTAssertEqual(vault.values[stripe.id]?[.custom("API key")], Data("PLANTED-old-key".utf8))
        XCTAssertEqual(activity.records.last?.outcome, .waiting)
        XCTAssertEqual(approver.prompts.count, 1)
    }

    /// The switch "Agents may use this database" turning off, or another agents database being chosen, is a lock to agents:
    /// what was approved before is not written into an item without the owner seeing it again.
    func testTheAgentsDatabaseGoingAwayFromAgentsVoidsTheApproval() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Stripe/API key")
        broker.vaultStateChanged(voidingApprovals: true)
        let answer = await broker.handle(.saveOutput("pp://Agents/Stripe/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending)
        XCTAssertEqual(saves.writes, ["propose"], "not written into the item without the owner's Save")
        XCTAssertEqual(vault.values[stripe.id]?[.custom("API key")], Data("PLANTED-old-key".utf8))
    }

    /// A tool that hung up as the owner chose Run and Save gets no approval, and none is left behind for its process.
    func testAToolThatHangsUpAsTheCommandIsApprovedGetsNoTicket() async throws {
        let broker = broker()
        let task = Task { @MainActor in await broker.handle(.saveCommand("pp://Agents/Stripe/API key"), from: Callers.make()) }
        // The window answers Run and Save, and the tool is gone by then: `ask` returns the answer, not a dismissal.
        approver.script = [.allow([0])]
        approver.onPresent = { _ in task.cancel() }
        let answer = await task.value
        XCTAssertNil(answer.ticket)
        XCTAssertEqual(answer.errorCode, .timeout)
        XCTAssertNotEqual(activity.records.last?.outcome, .commandApproved)
        XCTAssertTrue(broker.saveTickets.isEmpty, "no approval waits for a tool that is gone")
    }

    func testOutputThatCannotBeWrittenIntoTheItemWaitsInstead() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Stripe/API key")
        saves.failSaveNow = true
        let answer = await broker.handle(.saveOutput("pp://Agents/Stripe/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending)
        XCTAssertEqual(saves.writes, ["saveNow", "propose"])
    }

    /// The owner approved the command, so its output is not lost to a limit reached after the approval: it waits beyond
    /// them, does not count for the agent's hour, and counts as waiting for the saves after it.
    func testTheOutputOfAnApprovedCommandWaitsWhateverTheLimitsSay() async throws {
        let broker = broker()
        let locked = try await approve(broker, "pp://Agents/Stripe/API key")
        let unwritable = try await approve(broker, "pp://Agents/Shop/API key")
        // After the approvals: five of this agent wait (five kept this hour), and twenty in all.
        answerWith(.later)
        for index in 0..<AgentProposals.maxPendingPerAgent {
            let answer = await broker.handle(.save("pp://Agents/K\(index)", value: value), from: Callers.make())
            XCTAssertEqual(answer.save?.outcome, .pending)
        }
        for index in 0..<(AgentProposals.maxPending - AgentProposals.maxPendingPerAgent) {
            var other = Self.pending(index)
            other.agent = "other\(index)"
            saves.kept.append(other)
        }
        let agent = Callers.make().grantIdentity
        XCTAssertEqual(AgentProposals(saves.kept).refusal(keepingFor: agent, now: Date()), .agentFull)
        vault.locked = true
        broker.vaultStateChanged()
        vault.locked = false
        broker.vaultStateChanged()
        let afterLock = await broker.handle(.saveOutput("pp://Agents/Stripe/API key", ticket: locked, value: value), from: Callers.make())
        XCTAssertEqual(afterLock.save?.outcome, .pending, afterLock.detail ?? "")
        saves.failSaveNow = true
        let notWritten = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: unwritable, value: value), from: Callers.make())
        XCTAssertEqual(notWritten.save?.outcome, .pending, notWritten.detail ?? "")
        let waiting = saves.kept.filter { $0.state == .pending }
        XCTAssertEqual(waiting.count, AgentProposals.maxPending + 2)
        XCTAssertEqual(waiting.filter { $0.approvedCommand == true }.map(\.title), ["Stripe", "Shop"])
        XCTAssertEqual(vault.values[stripe.id]?[.custom("API key")], Data("PLANTED-old-key".utf8))
        // They count as waiting, not for the hour.
        let kept = AgentProposals(saves.kept)
        XCTAssertEqual(kept.refusal(keepingFor: "nobody-yet", now: Date()), .full)
        saves.kept.removeAll { $0.approvedCommand != true }
        XCTAssertNil(AgentProposals(saves.kept).refusal(keepingFor: agent, now: Date()), "two waiting, none counted for the hour")
    }

    /// Approved as a new item, the place is a shared item's by the time the output comes: it is not written into that
    /// item, but waits, described as the place is now.
    func testOutputForANewItemWhosePlaceAnItemTookWaitsInstead() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Shop/API key")
        let shop = vault.add("Shop", password: "", fields: ["API key": "PLANTED-shop-key"])
        let answer = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending, answer.detail ?? "")
        XCTAssertEqual(saves.writes, ["propose"], "not written into the item")
        XCTAssertEqual(vault.values[shop.id]?[.custom("API key")], Data("PLANTED-shop-key".utf8))
        let kept = try XCTUnwrap(saves.kept.first)
        XCTAssertEqual(kept.state, .pending)
        XCTAssertEqual(kept.item, shop.id, "the place as it is now")
        XCTAssertEqual(kept.change, .changed)
        XCTAssertEqual(kept.approvedCommand, true)
        XCTAssertEqual(activity.records.last?.outcome, .waiting)
    }

    /// Approved as a new field, the field has a value by the time the output comes: the change is another kind now.
    func testOutputForANewFieldThatGotAValueWaitsInstead() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Stripe/webhook")
        XCTAssertEqual(approver.prompts.first?.rows.map(\.note), ["a new field of this item"])
        vault.values[stripe.id]?[.custom("webhook")] = Data("PLANTED-between".utf8)
        if let index = vault.items.firstIndex(where: { $0.id == stripe.id }) { vault.items[index].fields.append("webhook") }
        let answer = await broker.handle(.saveOutput("pp://Agents/Stripe/webhook", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending, answer.detail ?? "")
        XCTAssertEqual(saves.writes, ["propose"])
        XCTAssertEqual(vault.values[stripe.id]?[.custom("webhook")], Data("PLANTED-between".utf8))
        XCTAssertEqual(saves.kept.first?.item, stripe.id)
        XCTAssertEqual(saves.kept.first?.change, .changed, "the place as it is now")
    }

    /// Approved as a change of one item, another item holds the place by then, with the same kind of change: it is
    /// another item, so it waits.
    func testOutputForAnItemReplacedByAnotherAtItsPlaceWaitsInstead() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Stripe/API key")
        vault.shared.remove(stripe.id)
        let other = vault.add("Stripe", password: "", fields: ["API key": "PLANTED-other-key"])
        let answer = await broker.handle(.saveOutput("pp://Agents/Stripe/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending, answer.detail ?? "")
        XCTAssertEqual(saves.writes, ["propose"])
        XCTAssertEqual(saves.kept.first?.item, other.id, "the place as it is now")
        XCTAssertEqual(vault.values[other.id]?[.custom("API key")], Data("PLANTED-other-key".utf8))
    }

    /// The reference names no single place any more: it waits with the place the owner approved.
    func testOutputWhosePlaceCannotBeWorkedOutWaitsWithTheApprovedPlace() async throws {
        let broker = broker()
        let ticket = try await approve(broker, "pp://Agents/Stripe/API key")
        let twin = vault.add("Stripe", password: "", fields: ["API key": "PLANTED-twin-key"])
        let answer = await broker.handle(.saveOutput("pp://Agents/Stripe/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(answer.save?.outcome, .pending, answer.detail ?? "")
        XCTAssertEqual(saves.writes, ["propose"])
        XCTAssertEqual(saves.kept.first?.item, stripe.id)
        XCTAssertEqual(saves.kept.first?.change, .changed)
        XCTAssertEqual(vault.values[stripe.id]?[.custom("API key")], Data("PLANTED-old-key".utf8))
        XCTAssertEqual(vault.values[twin.id]?[.custom("API key")], Data("PLANTED-twin-key".utf8))
    }

    func testTheOutputIsNotStoppedByTheDenialLimit() async throws {
        let broker = broker()
        let ticket = try await approve(broker)
        answerWith(.deny)
        for index in 0..<DenialLimiter.denials { _ = await broker.handle(.save("pp://Agents/D\(index)", value: value), from: Callers.make()) }
        let blocked = await broker.handle(.save("pp://Agents/X", value: value), from: Callers.make())
        XCTAssertEqual(blocked.errorCode, .tooManyRequests)
        let saved = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: ticket, value: value), from: Callers.make())
        XCTAssertEqual(saved.save?.outcome, .saved, "the owner approved it")
    }

    func testACommandSaveNeitherConsultsNorMakesAStandingPermission() async throws {
        let grants = CountingGrants()
        let broker = broker(grants: grants)
        answerWith(.allowLasting([0], .days7))
        let approved = await broker.handle(.saveCommand("pp://Agents/Shop/API key"), from: Callers.make())
        let saved = await broker.handle(.saveOutput("pp://Agents/Shop/API key", ticket: try XCTUnwrap(approved.ticket), value: value), from: Callers.make())
        XCTAssertEqual(saved.save?.outcome, .saved)
        XCTAssertEqual(grants.calls, [], "no grant consulted, offered or made")
    }

    /// The owner reads the whole command in the window: one whose shown text is longer than that is refused before any
    /// window, and gets no ticket.
    func testACommandLongerThanTheWindowShowsWholeIsRefusedBeforeAnyWindow() async throws {
        let limit = AgentConstants.maxSaveCommandCharacters
        XCTAssertEqual(limit, 400)
        let broker = broker()
        answerWith(.allow([0]))
        // "sh -c " and the script: the shown text, as `saveCommandText` gives it.
        let fits = ["sh", "-c", String(repeating: "x", count: limit - 6)]
        XCTAssertEqual(VaultBroker.saveCommandText(fits)?.count, limit)
        let approved = await broker.handle(.saveCommand("pp://Agents/A", argv: fits, program: "/bin/sh"), from: Callers.make())
        XCTAssertNotNil(approved.ticket, approved.detail ?? "")
        XCTAssertEqual(approver.prompts.count, 1)
        let long = ["sh", "-c", String(repeating: "x", count: limit - 5)]
        XCTAssertEqual(VaultBroker.saveCommandText(long)?.count, limit + 1)
        let refused = await broker.handle(.saveCommand("pp://Agents/B", argv: long, program: "/bin/sh"), from: Callers.make())
        XCTAssertEqual(refused.errorCode, .usage)
        XCTAssertEqual(refused.detail, "The command is longer than 400 characters, so the owner could not read all of it in the window. Put it in a script file and run that.")
        XCTAssertNil(refused.ticket)
        XCTAssertEqual(approver.prompts.count, 1, "no window")
        XCTAssertEqual(activity.records.last?.outcome, .usage)
        // A hidden character counts as the code the window shows for it.
        let spelled = ["sh", "-c", String(repeating: "x", count: limit - 16) + "\u{2028}x"]
        XCTAssertEqual(VaultBroker.saveCommandText(spelled)?.count, limit + 1)
        let hidden = await broker.handle(.saveCommand("pp://Agents/C", argv: spelled, program: "/bin/sh"), from: Callers.make())
        XCTAssertEqual(hidden.errorCode, .usage)
        XCTAssertNil(hidden.ticket)
        XCTAssertEqual(approver.prompts.count, 1, "no window")
        XCTAssertTrue(saves.kept.isEmpty)
    }

    /// The window shows the command that will run: a line break or a direction override in it is shown as a code.
    func testTheCommandIsShownWithItsHiddenCharactersSpelledOut() async throws {
        let text = try XCTUnwrap(VaultBroker.saveCommandText(["sh", "-c", "echo safe\nrm -rf ~ #\u{202E}gnp.txt", "tab\there"]))
        XCTAssertFalse(text.unicodeScalars.contains { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format })
        XCTAssertTrue(text.contains("\\u{A}"), text)
        XCTAssertTrue(text.contains("\\u{202E}"), text)
        XCTAssertTrue(text.contains("\\u{9}"), text)
        XCTAssertEqual(VaultBroker.saveCommandText(["openssl", "rand", "-hex", "32"]), "openssl rand -hex 32")
        // Spaces other than the plain one, private-use and unassigned characters, and characters that show as blank.
        let blank: [UInt32] = [0xA0, 0x2003, 0x202F, 0x3000, 0xE000, 0xF8FF, 0x10FFFD, 0x0378, 0xE0080, 0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800]
        for value in blank {
            let scalar = try XCTUnwrap(Unicode.Scalar(value))
            let shown = VaultBroker.spelledOut("a\(Character(scalar))b")
            XCTAssertEqual(shown, "a\\u{\(String(value, radix: 16, uppercase: true))}b", "U+\(String(value, radix: 16, uppercase: true))")
        }
        XCTAssertEqual(VaultBroker.spelledOut("rm -rf ./build é 鍵"), "rm -rf ./build é 鍵", "the plain space and letters stay")
        // A typed "\u{…}" cannot pass for a spelled-out character: its backslash is spelled out. Other backslashes stay.
        XCTAssertEqual(VaultBroker.spelledOut("echo \\u{202E}"), "echo \\u{5C}u{202E}")
        XCTAssertNotEqual(VaultBroker.spelledOut("\\u{202E}"), VaultBroker.spelledOut("\u{202E}"))
        XCTAssertEqual(VaultBroker.spelledOut("printf 'a\\tb\\n' C:\\dir \\u \\"), "printf 'a\\tb\\n' C:\\dir \\u \\")
        answerWith(.deny)
        _ = await broker().handle(.saveCommand("pp://Agents/A", argv: ["sh", "-c", "a\u{2028}b"], program: "/bin/sh\u{202E}"), from: Callers.make())
        let prompt = try XCTUnwrap(approver.prompts.first)
        for shown in [prompt.command ?? "", prompt.program ?? ""] {
            XCTAssertFalse(shown.unicodeScalars.contains { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }, shown)
        }
        XCTAssertFalse(activity.records.compactMap(\.command).joined().unicodeScalars.contains { $0.properties.generalCategory == .lineSeparator })
    }

    // MARK: Where it goes

    func testWhichItemAReferenceNames() {
        func target(_ ref: String) -> String {
            guard let reference = try? AgentReference(ref) else { return "not a reference" }
            switch VaultBroker.saveTarget(reference, in: vault.agentSharedItems()) {
            case .success(.existing(let item, let field)): return "change \(item.title) \(field.label)"
            case .success(.new(let folder, let title, let field)): return "new \((folder + [title]).joined(separator: "/")) \(field.label)"
            case .failure(let failure): return failure.code.rawValue
            }
        }
        XCTAssertEqual(target("pp://Agents/Cloudflare token"), "new Agents/Cloudflare token password")
        XCTAssertEqual(target("pp://Agents/Shop/API key"), "new Agents/Shop field API key")
        XCTAssertEqual(target("pp://Agents/Deep/Shop/password"), "new Agents/Deep/Shop password")
        XCTAssertEqual(target("pp://Shop/username"), "new Shop username")
        XCTAssertEqual(target("pp://Developer/Apple/attachment/AuthKey.p8"), "new Developer/Apple attachment AuthKey.p8")
        XCTAssertEqual(target("pp://Agents/Stripe/API key"), "change Stripe field API key")
        XCTAssertEqual(target("pp://Agents/Stripe/Webhook secret"), "change Stripe field Webhook secret", "a field the item does not have yet")
        XCTAssertEqual(target("pp://Agents/Stripe"), "change Stripe password")
        XCTAssertEqual(target(AgentReference.id(stripe.id, field: .custom("API key"))), "change Stripe field API key")
        XCTAssertEqual(target(AgentReference.id(UUID())), "not-available", "an id never makes a new item")
        vault.add("Stripe", password: "")
        XCTAssertEqual(target("pp://Agents/Stripe/API key"), "ambiguous")
    }

    /// An item that is not shared is not found: a path makes a new item beside it, and an id answers as for one that does
    /// not exist. The agent hears the same for both.
    func testAnUnsharedItemAnswersAsOneThatIsNotThere() async throws {
        answerWith(.later)
        let hidden = try XCTUnwrap(vault.items.first { $0.title == "Hidden" })
        let broker = broker()
        let unshared = await broker.handle(.save(AgentReference.id(hidden.id), value: value), from: Callers.make())
        let missing = await broker.handle(.save(AgentReference.id(UUID()), value: value), from: Callers.make())
        XCTAssertEqual(unshared.errorCode, .notAvailable)
        XCTAssertEqual(missing.errorCode, .notAvailable)
        let byPath = await broker.handle(.save("pp://Agents/Hidden", value: value), from: Callers.make())
        let nowhere = await broker.handle(.save("pp://Agents/Nowhere", value: value), from: Callers.make())
        XCTAssertEqual(byPath.save?.outcome, nowhere.save?.outcome)
        XCTAssertEqual(saves.kept.map(\.change), [.newItem, .newItem])
        XCTAssertNil(saves.kept.first?.item, "never the unshared item")
    }

    /// The owner decides on the names a save shows: one holding a character that does not show as itself is refused, the
    /// same characters a command is shown with spelled out.
    func testANameWithACharacterThatDoesNotShowAsItselfIsRefused() async throws {
        let broker = broker()
        // A window that opened would not be answered: it closes at once.
        broker.approvalSeconds = 0.1
        for hidden in ["\u{200B}", "\u{200E}", "\u{2060}", "\u{A0}", "\u{3164}", "\u{E000}", "\u{202E}"] {
            for ref in ["pp://Agents/Pay\(hidden)pal/token", "pp://Age\(hidden)nts/Paypal/token", "pp://Agents/Paypal/to\(hidden)ken"] {
                let answer = await broker.handle(.save(ref, value: value), from: Callers.make())
                XCTAssertEqual(answer.errorCode, .usage, ref.debugDescription)
                XCTAssertEqual(answer.detail, "A name in the reference holds a character that does not show as itself.", ref.debugDescription)
            }
        }
        XCTAssertTrue(approver.prompts.isEmpty)
        XCTAssertTrue(saves.kept.isEmpty)
        for hidden in ["\u{200B}", "\u{A0}", "\u{E000}", "\u{2800}"] {
            XCTAssertFalse(VaultBroker.showsAsItself(hidden.unicodeScalars.first!), hidden.debugDescription)
            XCTAssertEqual(VaultBroker.spelledOut("a\(hidden)b"), "a\\u{\(String(hidden.unicodeScalars.first!.value, radix: 16, uppercase: true))}b")
        }
        XCTAssertTrue(VaultBroker.showsAsItself(" "))
        answerWith(.later)
        let plain = await broker.handle(.save("pp://Agents/Café 鍵 paypal/API key", value: value), from: Callers.make())
        XCTAssertEqual(plain.save?.outcome, .pending, plain.detail ?? "")
    }

    func testFieldsASaveCannotWrite() async throws {
        let broker = broker()
        for ref in ["pp://Agents/Stripe/otp", "pp://Agents/Stripe/Title", "pp://Agents/Stripe/Password", "pp://Agents/Stripe/TOTP Seed",
                    "pp://Agents/Stripe/TimeOtp-Secret-Base32", "pp://Agents/Stripe/PasswordPie.PreviousPasswords"] {
            let answer = await broker.handle(.save(ref, value: value), from: Callers.make())
            XCTAssertEqual(answer.errorCode, .usage, ref)
        }
        XCTAssertTrue(approver.prompts.isEmpty)
        XCTAssertTrue(saves.kept.isEmpty)
    }

    func testEmptyTooLargeAndNotTextAreRefusedBeforeAnyoneIsAsked() async throws {
        let broker = broker()
        let empty = await broker.handle(.save("pp://Agents/A", value: ""), from: Callers.make())
        XCTAssertEqual(empty.errorCode, .usage)
        let large = await broker.handle(.save("pp://Agents/A", value: String(repeating: "x", count: AgentConstants.maxSaveBytes + 1)), from: Callers.make())
        XCTAssertEqual(large.errorCode, .usage)
        var binary = AgentRequest.save("pp://Agents/A", value: "")
        binary.setSaved(Data([0xFF, 0xFE, 0x00]))
        let notText = await broker.handle(binary, from: Callers.make())
        XCTAssertEqual(notText.errorCode, .usage)
        var file = AgentRequest.save("pp://Agents/A/attachment/key.bin", value: "")
        file.setSaved(Data([0xFF, 0xFE, 0x00]))
        answerWith(.later)
        let attached = await broker.handle(file, from: Callers.make())
        XCTAssertEqual(attached.save?.outcome, .pending, "an attached file may be any bytes")
        XCTAssertEqual(approver.prompts.count, 1)
    }

    // MARK: Status and the list

    func testStatusListsThisAgentsProposalsOnThisMacOnly() async throws {
        answerWith(.later)
        let broker = broker()
        let mine = await broker.handle(.save("pp://Agents/Mine", value: value), from: Callers.make())
        _ = await broker.handle(.save("pp://Agents/Theirs", value: value), from: Callers.make(session: "agent:300:1", agent: "codex"))
        var elsewhere = saves.kept[0]
        elsewhere.id = "ELSEWHERE"
        elsewhere.mac = "another-mac"
        saves.kept.append(elsewhere)
        let status = await broker.handle(AgentRequest(type: .status, id: 3), from: Callers.make())
        XCTAssertEqual(status.status?.proposals?.map(\.id), [mine.save?.proposal].compactMap { $0 })
        XCTAssertEqual(status.status?.proposals?.first?.state, .pending)
        XCTAssertEqual(status.status?.proposals?.first?.ref, "pp://Agents/Mine")
        XCTAssertFalse(String(decoding: AgentCoding.encode(status), as: UTF8.self).contains("PLANTED"))
    }

    func testSavingAndRejectingFromTheListWriteOneLineEach() async throws {
        answerWith(.later)
        let broker = broker()
        let first = await broker.handle(.save("pp://Agents/Later", value: value, reason: "night job"), from: Callers.make())
        let second = await broker.handle(.save("pp://Agents/Never", value: value), from: Callers.make())
        let saved = await broker.saveProposal(try XCTUnwrap(first.save?.proposal))
        guard case .saved(let item, .newItem) = saved else { return XCTFail("\(saved)") }
        XCTAssertEqual(vault.values[item]?[.password], Data(value.utf8))
        let rejected = await broker.rejectProposal(try XCTUnwrap(second.save?.proposal))
        XCTAssertTrue(rejected)
        XCTAssertEqual(activity.records.map(\.outcome), [.waiting, .waiting, .savedFromList, .rejected])
        XCTAssertEqual(activity.records[2].agent, "Claude Code", "the proposing agent's name")
        XCTAssertEqual(activity.records[2].reason, "night job")
        // Answered once: a second answer does nothing.
        let again = await broker.saveProposal(try XCTUnwrap(first.save?.proposal))
        XCTAssertEqual(again, .failed("It is no longer waiting."))
        XCTAssertEqual(activity.records.count, 4)
        XCTAssertFalse(everything([]).contains("PLANTED-sk"))
    }

    // MARK: What is kept

    func testProposalsRoundTripAndEndAfterThirtyDays() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let proposal = AgentProposal(
            id: "ABCD1234", created: now, mac: "m", agent: "a", agentName: "Claude Code", signature: "s", project: "/p", reason: nil, via: nil,
            item: nil, folder: ["Agents"], title: "Stripe", field: .attachment("key.p8"), change: .newItem, value: Data([1, 2, 3])
        )
        var custom: [String: String] = [:]
        AgentProposals([proposal]).write(into: &custom)
        let read = AgentProposals(customData: custom)
        XCTAssertEqual(read.all, [proposal])
        XCTAssertEqual(read.all.first?.fieldValue, .attachment("key.p8"))
        XCTAssertEqual(read.all.first?.bytes, Data([1, 2, 3]))
        XCTAssertEqual(read.current(now: now.addingTimeInterval(29 * 86_400)).count, 1)
        XCTAssertEqual(read.current(now: now.addingTimeInterval(31 * 86_400)).count, 0)
        var ended = read
        ended.forgetEnded(now: now.addingTimeInterval(31 * 86_400))
        ended.write(into: &custom)
        XCTAssertNil(custom[AgentProposals.customDataKey], "nothing left: the key goes")
    }

    /// No message deletes, moves, shares or unshares anything: these are every kind a request can be.
    func testNoRequestKindChangesAnythingButASave() {
        let kinds: [AgentRequestKind] = [.hello, .use, .read, .list, .status, .login, .argument, .check, .save]
        let decoded = ["hello", "use", "read", "list", "status", "login", "argument", "check", "save"].compactMap(AgentRequestKind.init(rawValue:))
        XCTAssertEqual(kinds, decoded)
        for word in ["delete", "move", "share", "unshare", "rename", "grant", "unlock"] {
            XCTAssertNil(AgentRequestKind(rawValue: word), word)
        }
    }
}

/// Records every call, to show a command save never reaches standing permissions.
@MainActor
private final class CountingGrants: AgentGrantStore {
    var calls: [String] = []
    func grant(covering query: AgentGrantQuery) -> String? {
        calls.append("grant")
        return "test grant"
    }
    func grants(for caller: AgentCaller) -> [String] { [] }
    func covers(_ item: AgentItem, for caller: AgentCaller) -> Bool { false }
    func approved(_ query: AgentGrantQuery, decision: AgentApprovalDecision) -> String? {
        calls.append("approved")
        return nil
    }
    func lastingChoice(for query: AgentGrantQuery) -> AgentLastingChoice {
        calls.append("lastingChoice")
        return .offered
    }
}
