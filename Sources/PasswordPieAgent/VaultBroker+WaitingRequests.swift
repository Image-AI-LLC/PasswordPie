import Foundation

// A request nobody answered in 2 minutes, passed to the owner's other Macs (docs/WAITING_REQUESTS.md, "Recording" and
// "What the caller hears"). Only a run that can hold a standing permission is recorded; everything else answers
// `timeout` as before.

public extension AgentGrantQuery {
    /// What a run's command is bound to, or why it asks every time: the program rule, on what the request says and what
    /// the app read from the kernel.
    var programVerdict: AgentProgramVerdict {
        AgentProgramRule.bind(
            program: program, argv: argv, cwd: caller.cwd, project: caller.project, environment: caller.environment, added: added
        )
    }
}

extension VaultBroker {
    /// The sentence added to `timeout` for a request of a kind that is never recorded.
    static let cannotPassNote = "This kind of request cannot be approved from another Mac."
    /// `cannotPassNote` while this Mac's setting is on, nil while it is off.
    var notPassedNote: String? { waitingRequests?.isOn() == true ? Self.cannotPassNote : nil }

    /// Said after `timeout` for a request whose items are in two databases.
    static let twoDatabasesNote = "A request over two databases cannot be approved from another Mac."

    /// What is recorded for `query`, bound to `binding`. The window's words where it has them.
    static func ask(for query: AgentGrantQuery, binding: AgentProgramBinding, mac: String, macName: String = "", prompt: AgentApprovalPrompt? = nil, premium: Bool = false) -> AgentRequestAsk {
        AgentRequestAsk(
            mac: mac, macName: macName, agent: query.caller.grantIdentity, agentName: query.caller.agentName,
            signature: query.caller.signatureText, pid: query.caller.agent?.pid, startedIn: prompt?.startedIn, via: prompt?.via,
            longGrants: query.caller.holdsLongGrants, premium: premium, project: query.caller.project,
            command: prompt?.command ?? commandText(query.argv), program: binding, reason: prompt?.reason,
            secrets: query.secrets.map(AgentGrantSecret.init)
        )
    }

    /// Nobody answered in the full 2 minutes. Records the request for the owner's other Macs when it can be, and answers
    /// `asked-owner` once the file holds it; otherwise `timeout`, with a sentence when there is something to say.
    func passToOtherMacs(
        _ request: AgentRequest, caller: AgentCaller, query: AgentGrantQuery, resolved: [AgentResolvedSecret], prompt: AgentApprovalPrompt,
        shown: AgentProgramVerdict?
    ) async -> AgentResponse {
        func timeout(_ note: String?) -> AgentResponse {
            log(request, caller: caller, outcome: .timedOut, items: resolved.map(\.logLabel), delivery: resolved.map(\.deliveryLabel))
            var answer = AgentResponse.error(.timeout, id: request.id)
            answer.detail = note
            return answer
        }
        guard let waiting = waitingRequests, waiting.isOn() else { return timeout(nil) }
        // A read, a run with masking off, or a run whose command can hold no standing permission.
        guard request.type == .use, !query.raw, case .bound(let binding)? = shown else { return timeout(Self.cannotPassNote) }
        // A tool that does not know `asked-owner` would read it as "PasswordPie did not answer".
        guard (request.version ?? 0) >= AgentConstants.askedOwnerVersion else { return timeout(nil) }
        // The command changed while the window was up: not what the owner would be shown.
        guard case .bound(let again) = query.programVerdict, again.key == binding.key else { return timeout(nil) }
        let databases = Set(resolved.map(\.item.database))
        guard databases.count == 1, let database = databases.first else { return timeout(Self.twoDatabasesNote) }
        guard let scripts = AgentRequestScripts.collect(binding, project: caller.project) else { return timeout(nil) }
        let ask = Self.ask(for: query, binding: binding, mac: waiting.mac, macName: waiting.macName(), prompt: prompt, premium: waiting.hasPremium())
        switch await waiting.record(ask, texts: scripts.texts, withoutText: scripts.withoutText, in: database) {
        case .recorded(let record):
            log(request, caller: caller, outcome: .recordedForOwner, items: resolved.map(\.logLabel), delivery: resolved.map(\.deliveryLabel),
                requestID: record.shortID)
            var answer = AgentResponse.error(.askedOwner, id: request.id)
            answer.request = record.shortID
            answer.detail = record.shortID
            return answer
        case .notRecorded(let note):
            return timeout(note)
        }
    }

    /// Writes `expired` over this Mac's records past their time, with an Activity line for each. Looked for when a
    /// request is handled; the app also calls it when a merge ends.
    public func expireWaitingRequests() async {
        guard let waitingRequests else { return }
        for record in await waitingRequests.expireDue() {
            activity.append(AgentActivityRecord(
                time: clock(), kind: "run", outcome: .expired, caller: nil, command: record.ask.command, items: [], delivery: [],
                reason: nil, request: record.shortID
            ))
        }
    }
}

/// The text of the project's files that say what runs, as a record carries it (docs/WAITING_REQUESTS.md, "Script
/// text").
public enum AgentRequestScripts {
    /// For each file `binding` binds by content: inside the project and not a package manager's settings file, its text
    /// when it still has the content bound (up to 16 KiB together); else why there is none. Nil when a file's content is
    /// no longer the one bound: the command changed.
    public static func collect(_ binding: AgentProgramBinding, project: String) -> (texts: [String: String], withoutText: [String: AgentRequestWithoutText])? {
        let roots = Set([project, (project as NSString).resolvingSymlinksInPath, realPath(project) ?? project])
        func inProject(_ path: String) -> Bool { roots.contains { path.hasPrefix($0 + "/") } }
        // The entry first, then what the launchers run, then the rest, so the file that says most is carried first.
        let order = [binding.program] + binding.targets + binding.contents.keys.sorted()
        var seen = Set<String>()
        var files: [(path: String, bytes: Data?)] = []
        var without: [String: AgentRequestWithoutText] = [:]
        for path in order where seen.insert(path).inserted {
            guard let bound = binding.contents[path], bound.hasPrefix("sha256:") else { continue }
            let name = (path as NSString).lastPathComponent
            guard inProject(path), !AgentProgramRule.packageManagerSettings.contains(name) else {
                without[path] = .notCarried
                continue
            }
            // A file larger than all the text a record may carry is never read: its text would not be carried.
            if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int,
               size > AgentRequestLimits.scriptTextBytes {
                without[path] = .tooLarge
                continue
            }
            let bytes = FileManager.default.contents(atPath: path)
            if let bytes, "sha256:" + AgentEnvironment.digest(bytes: bytes) != bound { return nil }
            files.append((path, bytes))
        }
        let carried = AgentRequestLimits.carried(files)
        return (carried.texts, carried.withoutText.merging(without) { first, _ in first })
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
