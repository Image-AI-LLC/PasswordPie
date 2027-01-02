import Foundation
import Security

// `save`: an agent hands PasswordPie a value it made (`passwordpie save`, `passwordpie_save`). See docs/AGENTS.md,
// "Saving a secret". The owner is asked first and sees where it goes (folder, title, field, new or a change), never the
// value; only the owner's Save, with Touch ID, writes it into an item. Nothing is kept before the owner answers: Decide
// Later, a window nobody answered, or a Mac that keeps its database unlocked with nobody at it keep it waiting in a
// database (the changed item's, or for a new item the default database for agent saves), within the limits in
// `AgentProposals`, counted over every database open to agents. No standing permission covers a save, and none is made
// by one. The answer never says anything about the value an item holds now.
//
// `passwordpie_save` runs a command and saves what it prints, in two requests: the command is approved first (a window
// that shows it, no value yet), and the answer carries a ticket; the request with the command's output, or with why it
// failed, carries the ticket back and opens no second window.

extension VaultBroker {
    /// Where a save goes.
    enum SaveTarget: Equatable {
        /// A shared item that is there.
        case existing(AgentItem, AgentField)
        case new(folder: [String], title: String, field: AgentField)
    }

    func save(_ request: AgentRequest, caller: AgentCaller) async -> AgentResponse {
        let asked = request.secrets ?? []
        let argv = request.argv ?? []
        // `passwordpie_save` before its command runs: the command, no value.
        let command = request.ticket == nil && request.savedBytes == nil && !argv.isEmpty
        let shownCommand = command ? Self.saveCommandText(argv) : nil
        func refuse(_ code: AgentErrorCode, _ outcome: AgentOutcome, detail: String? = nil, ref: String? = nil, refs: [String]? = nil, items: [String] = []) -> AgentResponse {
            logSave(request, caller: caller, outcome: outcome, command: shownCommand, items: items, delivery: [])
            var answer = AgentResponse.error(code, id: request.id, ref: ref, refs: refs)
            answer.detail = detail
            return answer
        }
        guard let saves else { return refuse(.usage, .usage, detail: "This copy of PasswordPie cannot save secrets.") }
        guard asked.count == 1, asked[0].delivery == .save else {
            return refuse(.usage, .usage, detail: "save takes one reference: where the value goes.")
        }
        let ref = asked[0].ref
        guard let reference = try? AgentReference(ref) else { return refuse(.usage, .usage, ref: ref, items: [ref]) }
        if let ticket = request.ticket { return await saveOutput(request, caller: caller, ticket: ticket, ref: ref, saves: saves) }
        let bytes = request.savedBytes ?? Data()
        if !command {
            // Also what a request of an older `passwordpie_save` gets, which asked without a value: nothing runs.
            guard !bytes.isEmpty else {
                return refuse(.usage, .usage, detail: "Nothing to save: the value was empty.", ref: ref, items: [ref])
            }
            if let problem = Self.unsavableValue(bytes) { return refuse(.usage, .usage, detail: problem, ref: ref, items: [ref]) }
        } else if let shownCommand, shownCommand.unicodeScalars.count > AgentConstants.maxSaveCommandCharacters {
            // The window shows the command whole; one longer than this the owner could not read there.
            let limit = AgentConstants.maxSaveCommandCharacters
            let detail = "The command is longer than \(limit) characters, so the owner could not read all of it in the window. Put it in a script file and run that."
            return refuse(.usage, .usage, detail: detail, ref: ref, items: [ref])
        }
        if limiter.blocksPrompt(for: caller, now: clock()) { return refuse(.tooManyRequests, .tooManyRequests, items: [ref]) }
        // A reference that names a shared item that is there never waits. Anything else may name one in a database that is
        // closed: it waits for it before it is taken as a new item, so a second one is not made beside it.
        func unnamed() -> Bool {
            switch Self.saveTarget(reference, in: vault.agentSharedItems()) {
            case .success(.existing): return false
            case .success(.new): return true
            case .failure(let failure): return failure.code == .notAvailable
            }
        }
        if unnamed() {
            await waitForDatabases(request, caller: caller, count: 1) { unnamed() }
            // The tool hung up while it waited: nothing is kept, and the line says so as for a use.
            if Task.isCancelled { return refuse(.timeout, .timedOut, items: [ref]) }
            if unnamed(), closedMayServe { return refuse(.locked, .locked, items: [ref]) }
        }

        let place: SavePlace
        switch savePlace(reference) {
        case .success(let found): place = found
        case .failure(let failure):
            return refuse(failure.code, Self.outcome(failure.code), ref: ref, refs: failure.refs, items: [ref])
        }
        let (field, folder, title, change) = (place.field, place.folder, place.title, place.change)
        // Kept in the item's own database, or for a new item in the default database for agent saves. Not open to agents
        // there (closed, or its switch off): as if nothing were shared, before anything is proposed or any window opens.
        guard saves.proposals(in: place.database) != nil else { return refuse(.notAvailable, .notAvailable, ref: ref, items: [ref]) }
        if let problem = Self.unsavable(field) { return refuse(.usage, .usage, detail: problem, ref: ref, items: [ref]) }
        // The owner decides on these names alone, so an agent-made name cannot hold a character that does not show as
        // itself (a line break, a direction override, a zero-width or no-break space) to make the window say something
        // else.
        let named = (place.item == nil ? folder + [title] : []) + field.referenceSuffix
        if named.contains(where: Self.hasMisleadingCharacter) {
            return refuse(.usage, .usage, detail: "A name in the reference holds a character that does not show as itself.", ref: ref, items: [ref])
        }
        if !command, !field.isAttachment, String(data: bytes, encoding: .utf8) == nil {
            return refuse(.usage, .usage, detail: "The value is not text. Save a file as an attachment: …/attachment/<name>.", ref: ref, items: [ref])
        }
        let labels = [place.label]
        let delivery = [Self.saveDelivery(change)]
        // Over a limit nobody is asked: the owner would see a window whose Decide Later cannot be kept.
        func overLimit() -> AgentResponse? {
            AgentProposals(saves.proposals ?? []).refusal(keepingFor: caller.grantIdentity, now: clock()).flatMap { refusal in
                Self.limitText(refusal).map { refuse(.tooManyRequests, .tooManyRequests, detail: $0, items: labels) }
            }
        }
        if let over = overLimit() { return over }
        let proposal = command ? nil : AgentProposal(
            id: AgentProposal.newID(avoiding: Set((saves.proposals ?? []).map(\.id))), created: clock(), mac: mac, agent: caller.grantIdentity,
            agentName: caller.agentName, signature: caller.signatureText, project: caller.project,
            reason: request.reason.flatMap { $0.isEmpty ? nil : $0 }, via: request.client == "mcp" ? "MCP" : nil,
            item: place.item, folder: folder, title: title, field: field, change: change, value: bytes
        )
        func keep(_ proposal: AgentProposal) async -> AgentResponse {
            await keepWaiting(proposal, request: request, caller: caller, command: nil, database: place.database, saves: saves)
        }
        // Nobody sits at this Mac: the save waits in the list, and no window opens that nobody would answer.
        if let proposal, isUnattended() { return await keep(proposal) }

        // One window at a time per agent session, as for a use.
        await acquire(caller.sessionKey)
        defer { release(caller.sessionKey) }
        if Task.isCancelled { return refuse(.timeout, .timedOut, items: labels) }
        if limiter.blocksPrompt(for: caller, now: clock()) { return refuse(.tooManyRequests, .tooManyRequests, items: labels) }
        if let code = saveUnreachable(place, saves: saves) { return refuse(code, Self.outcome(code), items: labels) }
        if let over = overLimit() { return over }
        var prompt = AgentApprovalPrompt(
            id: UUID(), kind: .save, raw: false, agent: caller.agentName, signature: caller.signatureText, agentPID: caller.agent?.pid,
            startedIn: Self.startedIn(caller), command: shownCommand, program: command ? request.program.map(Self.spelledOut) : nil,
            project: caller.project, reason: request.reason.flatMap { $0.isEmpty ? nil : $0 },
            rows: [AgentApprovalRow(
                title: title, folder: folder.joined(separator: "/"), field: field.label, delivery: .save, name: nil, tooShortToMask: false,
                note: Self.changeText(change), item: place.item
            )],
            // A save is never a standing permission's start, and none covers one.
            lasting: .notOffered, via: Self.viaText(request), isVerified: Self.isVerifiedCaller(caller)
        )
        // The folder the command runs in, as the kernel gives the tool's: it may be a folder inside the project.
        if command { prompt.folder = Self.spelledOut(caller.cwd) }
        let decision = await ask(prompt)
        switch decision {
        case .allow, .allowLasting:
            guard let proposal else {
                // The tool hung up as the owner answered: nothing will run, so no approval is left behind for it.
                if Task.isCancelled { return refuse(.timeout, .timedOut, items: labels) }
                if let code = saveUnreachable(place, saves: saves) { return refuse(code, Self.outcome(code), items: labels) }
                guard let approved = approveCommand(request, caller: caller, ref: ref, place: place, command: shownCommand) else {
                    return refuse(.appUnavailable, .usage, detail: "PasswordPie could not make an approval for the command.", items: labels)
                }
                return approved
            }
            switch await saves.saveNow(proposal, in: place.database) {
            case .saved(let item, let done):
                logSave(request, caller: caller, outcome: .saved, command: nil, items: labels, delivery: [Self.saveDelivery(done)])
                var answer = AgentResponse(type: request.type.rawValue, id: request.id)
                answer.save = AgentSaveAnswer(
                    outcome: .saved, proposal: proposal.id, ref: AgentReference.id(item, field: field == .password ? nil : field), change: done
                )
                return answer
            case .failed:
                // The item went away or is no longer shared: it waits in the list instead, where the owner sees why.
                return await keep(proposal)
            }
        case .deny:
            limiter.recordDenial(by: caller, now: clock())
            logSave(request, caller: caller, outcome: .rejected, command: shownCommand, items: labels, delivery: delivery)
            return .error(.denied, id: request.id)
        case .dismissed, .later:
            // Decide Later is the owner's answer. A command's window has none: there is no value yet.
            if decision == .later, let proposal { return await keep(proposal) }
            // `ask` answers dismissed for a hang-up, its database closing or leaving agents, and two minutes without an
            // answer. Only the last keeps a value.
            if Task.isCancelled { return refuse(.timeout, .timedOut, items: labels) }
            if let code = saveUnreachable(place, saves: saves) { return refuse(code, Self.outcome(code), items: labels) }
            guard let proposal else { return refuse(.timeout, .timedOut, items: labels) }
            return await keep(proposal)
        }
    }

    /// Why the value cannot be saved (empty, or too large), or nil. Whether it must be text depends on the field.
    private static func unsavableValue(_ bytes: Data) -> String? {
        if bytes.isEmpty { return "Nothing to save: the value was empty." }
        if bytes.count > AgentConstants.maxSaveBytes { return "The value is larger than \(AgentConstants.maxSaveBytes / 1024) KiB." }
        return nil
    }

    /// Why a save can no longer be kept where it goes, or nil while that database is open to agents: `locked` when it
    /// closed (for a new item: when nothing is open to agents), `not-available` when it is open with its switch off.
    func saveUnreachable(_ place: SavePlace, saves: AgentSaveStore) -> AgentErrorCode? {
        guard saves.proposals(in: place.database) == nil else { return nil }
        if let database = place.database { return vault.agentDatabaseIsOpen(database) ? .notAvailable : .locked }
        return vault.agentVaultLocked ? .locked : .notAvailable
    }

    /// Keeps `proposal` waiting for the owner in `database` (nil: the default database for agent saves), within the
    /// limits, and answers pending.
    private func keepWaiting(
        _ proposal: AgentProposal, request: AgentRequest, caller: AgentCaller, command: String?, database: String?, saves: AgentSaveStore
    ) async -> AgentResponse {
        let labels = [proposal.logLabel]
        let result = await saves.propose(proposal, in: database)
        if result == .kept {
            logSave(request, caller: caller, outcome: .waiting, command: command, reason: proposal.reason, via: proposal.via, items: labels, delivery: [Self.saveDelivery(proposal.change)])
            var answer = AgentResponse(type: request.type.rawValue, id: request.id)
            answer.save = AgentSaveAnswer(outcome: .pending, proposal: proposal.id)
            return answer
        }
        var answer: AgentResponse
        if let sentence = Self.limitText(result) {
            logSave(request, caller: caller, outcome: .tooManyRequests, command: command, reason: proposal.reason, via: proposal.via, items: labels, delivery: [])
            answer = .error(.tooManyRequests, id: request.id)
            answer.detail = sentence
        } else {
            logSave(request, caller: caller, outcome: .usage, command: command, reason: proposal.reason, via: proposal.via, items: labels, delivery: [])
            answer = .error(.appUnavailable, id: request.id)
            answer.detail = "PasswordPie could not write the database, so nothing was saved."
        }
        return answer
    }

    /// What the agent hears when a limit keeps a save from waiting. The numbers come from the limits themselves.
    nonisolated static func limitText(_ refusal: AgentProposeResult) -> String? {
        let tell = "Tell the owner to save or reject them in PasswordPie > Preferences > Agents, then save again."
        switch refusal {
        case .full: return "\(AgentProposals.maxPending) saves already wait for the owner and this one was not kept. " + tell
        case .agentFull: return "\(AgentProposals.maxPendingPerAgent) saves from this agent already wait for the owner and this one was not kept. " + tell
        case .tooFast:
            return "\(AgentProposals.maxKeptPerHour) saves from this agent were kept waiting in the last hour and this one was not kept. Try again later."
        case .kept, .notWritten: return nil
        }
    }

    /// One activity line of a save. As `log`, with the command and the agent's claims given: for the output of an approved
    /// command they come from the approval, not from the request that carries the output.
    func logSave(
        _ request: AgentRequest, caller: AgentCaller, outcome: AgentOutcome, command: String?, reason: String?? = nil, via: String?? = nil,
        items: [String], delivery: [String]
    ) {
        activity.append(AgentActivityRecord(
            time: clock(), kind: AgentRequestKind.save.rawValue, outcome: outcome, caller: caller, command: command, items: items,
            delivery: delivery, reason: reason ?? request.reason, via: via ?? (request.client == "mcp" ? "MCP" : nil)
        ))
    }

    /// Where `reference` saves now: the item, or a new one, and whether that is a new item, a new field or a change.
    /// Whether the field holds something decides the words "a change", never the answer's: the agent hears the same
    /// whatever the item held, and nothing is compared with the value.
    func savePlace(_ reference: AgentReference) -> Result<SavePlace, SaveFailure> {
        // A wallet is not a secret, but its path is not a free slot for a new secret either.
        let items = vault.agentSharedItems() + (wallets?.sharedWallets() ?? [])
        return Self.saveTarget(reference, in: items).map { target in
            switch target {
            case .existing(let item, let field):
                let held = item.has(field) ? vault.agentSecret(item, field: field) : nil
                return SavePlace(
                    item: item.id, folder: item.folder, title: item.title, field: field, change: (held?.isEmpty ?? true) ? .newField : .changed,
                    database: item.database
                )
            case .new(let folder, let title, let field):
                return SavePlace(item: nil, folder: folder, title: title, field: field, change: .newItem)
            }
        }
    }

    // MARK: A command's output (passwordpie_save)

    /// Where a save goes, as the window showed it.
    struct SavePlace: Equatable {
        var item: UUID?
        var folder: [String]
        var title: String
        var field: AgentField
        var change: AgentSaveChange
        /// The database of the item it changes, where the proposal is kept and written; nil for a new item, which goes
        /// into the default database for agent saves.
        var database: String? = nil

        /// "Agents/Stripe › field API key", as `AgentProposal.logLabel`.
        var label: String {
            let place = folder.isEmpty ? title : folder.joined(separator: "/") + "/" + title
            return "\(place) › \(field.label)"
        }
    }

    /// The owner approved the command: a ticket for the request that brings its output. Nil when no ticket could be made.
    private func approveCommand(_ request: AgentRequest, caller: AgentCaller, ref: String, place: SavePlace, command: String?) -> AgentResponse? {
        let now = clock()
        guard let id = Self.ticketID() else { return nil }
        let seconds = min(max(request.commandSeconds ?? 120, 1), 3600)
        saveTickets.issue(SaveTicket(
            id: id, cliPID: caller.cli.pid, cliStart: caller.cli.startTime, sessionKey: caller.sessionKey, agent: caller.grantIdentity,
            agentName: caller.agentName, signature: caller.signatureText, project: caller.project, ref: ref, place: place,
            reason: request.reason.flatMap { $0.isEmpty ? nil : $0 }, via: request.client == "mcp" ? "MCP" : nil, command: command,
            ends: now.addingTimeInterval(TimeInterval(seconds + 30))
        ), now: now)
        logSave(request, caller: caller, outcome: .commandApproved, command: command, items: [place.label], delivery: [Self.saveDelivery(place.change)])
        var answer = AgentResponse(type: request.type.rawValue, id: request.id)
        answer.ticket = id
        return answer
    }

    /// The request after the approved command ran: its output, or why there is none. No window, no session turn, and the
    /// denial limit does not stop it: the owner approved it. What is saved is what the approval named.
    private func saveOutput(_ request: AgentRequest, caller: AgentCaller, ticket id: String, ref: String, saves: AgentSaveStore) async -> AgentResponse {
        guard let ticket = saveTickets.take(id, for: caller, ref: ref, now: clock()) else {
            logSave(request, caller: caller, outcome: .usage, command: nil, items: [ref], delivery: [])
            var answer = AgentResponse.error(.usage, id: request.id, ref: ref)
            answer.detail = "The approval for this command is no longer valid. Nothing was saved."
            return answer
        }
        let labels = [ticket.place.label]
        func line(_ outcome: AgentOutcome, delivery: [String] = []) {
            logSave(request, caller: caller, outcome: outcome, command: ticket.command, reason: ticket.reason, via: ticket.via, items: labels, delivery: delivery)
        }
        func refuse(_ code: AgentErrorCode, _ outcome: AgentOutcome, detail: String? = nil) -> AgentResponse {
            line(outcome)
            var answer = AgentResponse.error(code, id: request.id, ref: ref)
            answer.detail = detail
            return answer
        }
        if request.commandFailed != nil {
            line(.commandFailed, delivery: [Self.saveDelivery(ticket.place.change)])
            return AgentResponse(type: request.type.rawValue, id: request.id)
        }
        let bytes = request.savedBytes ?? Data()
        if let problem = Self.unsavableValue(bytes) { return refuse(.usage, .usage, detail: problem) }
        if !ticket.place.field.isAttachment, String(data: bytes, encoding: .utf8) == nil {
            return refuse(.usage, .usage, detail: "The value is not text. Save a file as an attachment: …/attachment/<name>.")
        }
        await waitForDatabases(request, caller: caller, count: 1) { saves.proposals(in: ticket.place.database) == nil }
        if Task.isCancelled { return refuse(.timeout, .timedOut) }
        if let code = saveUnreachable(ticket.place, saves: saves) { return refuse(code, Self.outcome(code)) }
        // The place again, as it is now. Another item or another kind of change than the owner approved is not written:
        // it waits, described as it is now. A place that cannot be worked out any more waits as approved.
        let now = (try? AgentReference(ref)).flatMap { try? savePlace($0).get() }
        let moved = now.map {
            $0.item != ticket.place.item || $0.database != ticket.place.database || $0.field != ticket.place.field || $0.change != ticket.place.change
        } ?? true
        let place = now ?? ticket.place
        var proposal = AgentProposal(
            id: AgentProposal.newID(avoiding: Set((saves.proposals ?? []).map(\.id))), created: clock(), mac: mac, agent: ticket.agent,
            agentName: ticket.agentName, signature: ticket.signature, project: ticket.project, reason: ticket.reason, via: ticket.via,
            item: place.item, folder: place.folder, title: place.title, field: place.field, change: place.change, value: bytes
        )
        // The owner approved the command: what it printed is not lost to a limit reached since.
        proposal.approvedCommand = true
        func keep() async -> AgentResponse {
            await keepWaiting(proposal, request: request, caller: caller, command: ticket.command, database: place.database, saves: saves)
        }
        // The database locked since the approval, or the place is not the one approved: written into an item only by the
        // owner's Save from the list.
        if ticket.voided || moved { return await keep() }
        switch await saves.saveNow(proposal, in: place.database) {
        case .saved(let item, let done):
            line(.saved, delivery: [Self.saveDelivery(done)])
            var answer = AgentResponse(type: request.type.rawValue, id: request.id)
            let field = ticket.place.field
            answer.save = AgentSaveAnswer(outcome: .saved, proposal: proposal.id, ref: AgentReference.id(item, field: field == .password ? nil : field), change: done)
            return answer
        case .failed:
            return await keep()
        }
    }

    /// 64 hex digits from the system's random source; nil when it gives none, and then nothing is approved.
    private static func ticketID() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The command as `commandText` quotes it, with every character that does not show as itself spelled out as `\u{…}`
    /// (a line break, a direction override, a space other than the plain one, a blank-looking letter), so the owner reads
    /// the command that will run.
    public static func saveCommandText(_ argv: [String]?) -> String? {
        commandText(argv?.map(spelledOut))
    }

    nonisolated static func spelledOut(_ text: String) -> String {
        var out = ""
        let scalars = Array(text.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            // A backslash that begins a typed "\u{" is spelled out too, so it never reads as a character spelled out.
            let typedCode = scalar == "\\" && scalars.dropFirst(index + 1).prefix(2).elementsEqual(["u", "{"])
            if typedCode || !showsAsItself(scalar) {
                out += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Whether `scalar` shows as itself, so that what the owner reads is what it is. Not: control and format characters
    /// (a line break, a direction override or mark, a zero-width space or joiner), line and paragraph separators, spaces
    /// other than the plain one, private-use and unassigned characters, and the letters and symbol that show as blank
    /// (the Hangul fillers, the empty Braille pattern). A command is shown with these spelled out; a name the owner
    /// reads in a save's window may not hold them.
    nonisolated static func showsAsItself(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == " " { return true }
        let hidden: Set<Unicode.GeneralCategory> = [
            .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .privateUse, .unassigned,
        ]
        let blank: Set<UInt32> = [0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800]
        return !hidden.contains(scalar.properties.generalCategory) && !blank.contains(scalar.value)
    }

    // MARK: Reject All

    /// Preferences > Agents > Reject All: every waiting save, of every agent and Mac, in one write. One activity line each.
    /// How many were rejected; nil when the database could not be written.
    public func rejectAllProposals() async -> Int? {
        guard let saves, let rejected = await saves.rejectAll() else { return nil }
        for proposal in rejected { logAnswer(proposal, outcome: .rejected, delivery: Self.saveDelivery(proposal.change)) }
        return rejected.count
    }

    // MARK: Answering from the list

    /// The owner saved a waiting proposal from Preferences > Agents, after Touch ID. One activity line, with the agent that
    /// proposed it.
    public func saveProposal(_ id: String) async -> AgentSaveResult {
        guard let saves, let proposal = saves.proposals?.first(where: { $0.id == id && $0.state == .pending }) else {
            return .failed("It is no longer waiting.")
        }
        // The place the item has now, where the save writes.
        var placed = proposal
        if let item = proposal.item, let now = vault.agentSharedItems().first(where: { $0.id == item }) { (placed.folder, placed.title) = (now.folder, now.title) }
        let result = await saves.save(id)
        if case .saved(_, let change) = result {
            logAnswer(placed, outcome: .savedFromList, delivery: Self.saveDelivery(change))
        }
        return result
    }

    /// The owner rejected a waiting proposal from Preferences > Agents.
    @discardableResult
    public func rejectProposal(_ id: String) async -> Bool {
        guard let saves, let proposal = saves.proposals?.first(where: { $0.id == id && $0.state == .pending }) else { return false }
        guard await saves.reject(id) else { return false }
        logAnswer(proposal, outcome: .rejected, delivery: Self.saveDelivery(proposal.change))
        return true
    }

    private func logAnswer(_ proposal: AgentProposal, outcome: AgentOutcome, delivery: String) {
        var record = AgentActivityRecord(
            time: clock(), kind: "save", outcome: outcome, caller: nil, command: nil, items: [proposal.logLabel], delivery: [delivery],
            reason: proposal.reason, via: proposal.via
        )
        record.agent = proposal.agentName
        record.signature = proposal.signature
        record.project = proposal.project
        activity.append(record)
    }

    /// This agent's proposals made on this Mac, for `status`.
    func proposalLines(for caller: AgentCaller) -> [AgentProposalLine] {
        (saves?.proposals ?? []).filter { $0.mac == mac && $0.agent == caller.grantIdentity }.map {
            AgentProposalLine(id: $0.id, ref: $0.ref, state: $0.state, created: $0.created)
        }
    }

    // MARK: Where a save goes

    struct SaveFailure: Error, Equatable {
        var code: AgentErrorCode
        var refs: [String]?
    }

    /// A shared item at the place one reading names (whatever fields it has) is changed; two are `ambiguous`. With none, a
    /// new item: the last part is the field when the reference has three parts or more, or two and the last is a standard
    /// field's name; else the last part is the title. `pp://id/` names a shared item or nothing.
    nonisolated static func saveTarget(_ reference: AgentReference, in shared: [AgentItem]) -> Result<SaveTarget, SaveFailure> {
        switch reference.target {
        case .id(let id, let field):
            guard let item = shared.first(where: { $0.id == id }) else { return .failure(SaveFailure(code: .notAvailable)) }
            if AgentResolver.isDuplicate(item, in: shared) { return .failure(SaveFailure(code: .duplicate)) }
            guard !item.isWallet else { return .failure(SaveFailure(code: .notAvailable)) }
            return .success(.existing(item, field))
        case .site:
            return .failure(SaveFailure(code: .usage))
        case .path(let readings):
            var matches: [(AgentItem, AgentField)] = []
            for reading in readings {
                for item in shared where item.folder == reading.folder && item.title == reading.title {
                    if !matches.contains(where: { $0.0.id == item.id && $0.1 == reading.field }) { matches.append((item, reading.field)) }
                }
            }
            // An item two databases hold: a save into one copy would leave the other as it was.
            if matches.contains(where: { AgentResolver.isDuplicate($0.0, in: shared) }) { return .failure(SaveFailure(code: .duplicate)) }
            if matches.contains(where: { $0.0.isWallet }) { return .failure(SaveFailure(code: .notAvailable)) }
            if matches.count == 1 { return .success(.existing(matches[0].0, matches[0].1)) }
            if matches.count > 1 {
                var refs: [String] = []
                for (item, field) in matches {
                    let ref = AgentReference.id(item.id, field: field == .password ? nil : field)
                    if !refs.contains(ref) { refs.append(ref) }
                }
                return .failure(SaveFailure(code: .ambiguous, refs: refs))
            }
            let parts = readings[0].folder.count + 1
            let standard: Set<String> = ["password", "username", "url", "notes"]
            let reading: AgentReference.Reading
            if readings.count >= 3 {
                reading = readings[2]
            } else if readings.count >= 2, parts >= 3 || standard.contains(readings[0].title) {
                reading = readings[1]
            } else {
                reading = readings[0]
            }
            return .success(.new(folder: reading.folder, title: reading.title, field: reading.field))
        }
    }

    /// A character that does not show as itself (`showsAsItself`): none belongs in a name the owner reads.
    nonisolated static func hasMisleadingCharacter(_ name: String) -> Bool {
        name.unicodeScalars.contains { !showsAsItself($0) }
    }

    /// Why a save cannot write `field`, or nil. Never the title (a save does not rename), a two-step secret, or
    /// PasswordPie's own fields.
    nonisolated public static func unsavable(_ field: AgentField) -> String? {
        if field.isWalletMaterial { return "Wallet fields cannot be saved by agents." }
        switch field {
        case .otp:
            return "A save cannot set a two-step code."
        case .custom(let name):
            let lower = name.lowercased()
            let standard: Set<String> = ["title", "username", "password", "url", "notes", "otp", "totp seed", "totp settings"]
            if name.trimmingCharacters(in: .whitespaces).isEmpty { return "The field needs a name." }
            if standard.contains(lower) || lower.hasPrefix("timeotp") || lower.hasPrefix("passwordpie.") {
                return "A save cannot set the field \(name): name the field in lower case (password, username, url, notes) or choose another name."
            }
            return nil
        case .attachment(let name):
            if name.isEmpty || name.contains("/") { return "The attached file needs a name without /." }
            return nil
        case .password, .username, .url, .notes:
            return nil
        }
    }

    /// The activity line's delivery: "save: new item", "save: new field", "save: change".
    nonisolated static func saveDelivery(_ change: AgentSaveChange) -> String {
        switch change {
        case .newItem: return "save: new item"
        case .newField: return "save: new field"
        case .changed: return "save: change"
        }
    }

    /// The window's line under the item.
    nonisolated public static func changeText(_ change: AgentSaveChange) -> String {
        switch change {
        case .newItem: return "a new item"
        case .newField: return "a new field of this item"
        case .changed: return "changes it: the value it has now goes into the item's history"
        }
    }
}

/// An approved `passwordpie_save` command whose output has not come yet. Held in memory only: a restart of the app ends it.
struct SaveTicket {
    var id: String
    /// The `passwordpie` process that asked, and the agent session and identity it asked for.
    var cliPID: Int32
    var cliStart: UInt64
    var sessionKey: String
    var agent: String
    var agentName: String
    var signature: String
    var project: String
    /// The reference as the agent typed it.
    var ref: String
    var place: VaultBroker.SavePlace
    var reason: String?
    var via: String?
    var command: String?
    var ends: Date
    /// The database locked after the approval: the output waits in the list instead of going into the item.
    var voided = false

    func belongs(to caller: AgentCaller) -> Bool {
        caller.cli.pid == cliPID && caller.cli.startTime == cliStart && caller.sessionKey == sessionKey && caller.grantIdentity == agent
    }
}

/// The tickets the broker gave out. One use each; ended ones are dropped whenever one is given or taken.
struct SaveTickets {
    private var all: [String: SaveTicket] = [:]

    /// No approval waits for its output.
    var isEmpty: Bool { all.isEmpty }

    mutating func issue(_ ticket: SaveTicket, now: Date) {
        dropEnded(now: now)
        all[ticket.id] = ticket
    }

    /// The ticket, removed, when `caller` is the one it was given to and it is still good for `ref`. Another caller's
    /// request leaves it where it is.
    mutating func take(_ id: String, for caller: AgentCaller, ref: String, now: Date) -> SaveTicket? {
        dropEnded(now: now)
        guard let ticket = all[id], ticket.belongs(to: caller) else { return nil }
        all[id] = nil
        return ticket.ref == ref ? ticket : nil
    }

    mutating func voidAll() {
        for id in all.keys { all[id]?.voided = true }
    }

    private mutating func dropEnded(now: Date) {
        all = all.filter { now < $0.value.ends }
    }
}

private extension AgentField {
    /// An attached file may be any bytes; every other field holds text.
    var isAttachment: Bool {
        if case .attachment = self { return true }
        return false
    }
}
