import Darwin
import Foundation
import PasswordPieAgent

/// `passwordpie mcp`: an MCP server on standard input and output (JSON-RPC 2.0, one message per line), started by an
/// agent from its MCP configuration. It is the command-line tool in another form: the same binary, the same socket, so
/// the same broker, prompts, permissions and Activity. One server process is one agent session.
///
/// It holds no vault and no token. No tool creates, widens or extends a standing permission, shares an item or unlocks:
/// those exist only in PasswordPie, behind Touch ID. The agent in the approval window is the app's reading of the process
/// tree; the client's own name (`clientInfo`) is only shown beside it as the client's claim. See docs/AGENTS.md, "MCP".
final class MCPServer: @unchecked Sendable {
    /// Protocol versions this server speaks, newest first. A client asking for another gets the newest.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let toolNames = tools.compactMap { $0["name"] as? String }

    private let output = NSLock()
    /// One request to the app at a time: the app reads this process's working folder as the project, so the server moves
    /// to the folder a tool call names for as long as the app takes to answer it.
    private let appLock = NSLock()
    private let state = NSLock()
    private var clientName: String?
    private var calls: [String: Cancellation] = [:]
    private var finishing = false
    private let running = DispatchGroup()
    /// The folder the agent started the server in: the project for the tools that name none.
    private let home = FileManager.default.currentDirectoryPath

    func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var signals: [DispatchSourceSignal] = []
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [self] in finish() }
            source.resume()
            signals.append(source)
        }
        while let line = readLine(strippingNewline: true) {
            handle(line)
        }
        finish()
    }

    /// The client went away (end of input, a signal, or its end of our output closed): every call is cancelled, its
    /// command ended and its files removed, then the server exits. Runs once; a second caller waits for the exit.
    private func finish() -> Never {
        state.lock()
        if finishing {
            state.unlock()
            while true { DispatchSemaphore(value: 0).wait() }
        }
        finishing = true
        let open = Array(calls.values)
        state.unlock()
        open.forEach { $0.cancel() }
        if running.wait(timeout: .now() + 3) == .timedOut { open.forEach { $0.forceEnd() } }
        _ = running.wait(timeout: .now() + 1)
        ArgumentNotice.wait()
        exit(0)
    }

    // MARK: JSON-RPC

    func handle(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else {
            return send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let message = parsed as? [String: Any] else {
            return send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Batches are not supported; send one message per line."]])
        }
        // A response to something this server asked: it asks nothing.
        guard let method = message["method"] as? String else { return }
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            if let info = params["clientInfo"] as? [String: Any] {
                let name = [info["name"] as? String, info["version"] as? String].compactMap { $0 }.joined(separator: " ")
                state.lock()
                clientName = name.isEmpty ? nil : name
                state.unlock()
            }
            let asked = params["protocolVersion"] as? String
            reply(id, result: [
                "protocolVersion": asked.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "passwordpie", "title": "PasswordPie", "version": AppConnection.version],
                "instructions": Self.instructions,
            ])
        case "ping":
            reply(id, result: [:])
        case "tools/list":
            reply(id, result: ["tools": Self.tools])
        case "tools/call":
            guard let id else { return }
            let name = params["name"] as? String ?? ""
            guard Self.toolNames.contains(name) else {
                return send(["jsonrpc": "2.0", "id": id, "error": [
                    "code": -32602,
                    "message": "Unknown tool \(name). PasswordPie's tools are \(Self.toolNames.joined(separator: ", ")).",
                ]])
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let cancellation = Cancellation()
            let key = Self.key(id)
            state.lock()
            if finishing {
                state.unlock()
                return
            }
            // An id still in use would take over the first call's cancellation: the first could no longer be ended.
            guard calls[key] == nil else {
                state.unlock()
                return send(["jsonrpc": "2.0", "id": id, "error": ["code": -32600, "message": "Request id \(id) is already in use."]])
            }
            calls[key] = cancellation
            state.unlock()
            running.enter()
            Thread.detachNewThread { [self] in
                let result = call(name, arguments, cancellation: cancellation)
                state.lock()
                calls[key] = nil
                state.unlock()
                // Done before the reply: a reply that finds the client gone shuts the server down, which must not wait
                // for this call.
                running.leave()
                // A cancelled call gets no answer (MCP's rule); its command has been ended.
                if !cancellation.isCancelled { reply(id, result: result) }
            }
        case "notifications/cancelled":
            guard let requestID = params["requestId"] else { return }
            state.lock()
            let cancellation = calls[Self.key(requestID)]
            state.unlock()
            cancellation?.cancel()
        default:
            // Notifications this server has no use for are ignored; a request it does not know is answered.
            if let id { send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]]) }
        }
    }

    private static func key(_ id: Any) -> String {
        if id is NSNull { return "null" }
        if let number = id as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? "b:\(number.boolValue)" : "n:\(number.stringValue)"
        }
        return "s:\(id)"
    }

    private func reply(_ id: Any?, result: [String: Any]) {
        guard let id else { return }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        output.lock()
        let written = (try? FileHandle.standardOutput.write(contentsOf: data)) != nil
        output.unlock()
        // The client closed its end: it is gone, so everything it started ends as when its input ends.
        if !written { finish() }
    }

    // MARK: Tools

    func call(_ name: String, _ arguments: [String: Any], cancellation: Cancellation) -> [String: Any] {
        do {
            let structured: [String: Any]
            switch name {
            case "passwordpie_status": structured = try status(arguments, cancellation: cancellation)
            case "passwordpie_list": structured = try list(arguments, cancellation: cancellation)
            case "passwordpie_run": structured = try run(arguments, cancellation: cancellation)
            case "passwordpie_login": structured = try login(arguments, cancellation: cancellation)
            case "passwordpie_save": structured = try save(arguments, cancellation: cancellation)
            case "passwordpie_read": structured = try read(arguments, cancellation: cancellation)
            default:
                guard let tool = WalletCLI.allCases.first(where: { $0.toolName == name }) else { throw Refusal(.usage) }
                structured = try wallet(tool, arguments, cancellation: cancellation)
            }
            // A login that ran but signed nothing in (another tab in front, a site the item does not list) is an error
            // to the agent, with what to do in its message.
            let failed = name == "passwordpie_login"
                && ((structured["outcome"] as? String).flatMap(AgentLoginOutcome.init(rawValue:)).map { !$0.succeeded } ?? false)
            return ["content": [["type": "text", "text": Self.text(structured)]], "structuredContent": structured, "isError": failed]
        } catch let refusal as Refusal {
            var structured: [String: Any] = ["error": refusal.code.rawValue]
            // `asked-owner`: the record's short id, so the agent can say which request the owner should look for.
            if refusal.code == .askedOwner, let request = refusal.detail { structured["request"] = request }
            return [
                "content": [["type": "text", "text": refusal.mcpText]],
                "structuredContent": structured,
                "isError": true,
            ]
        } catch {
            let refusal = Refusal(.appUnavailable)
            return ["content": [["type": "text", "text": refusal.mcpText]], "structuredContent": ["error": refusal.code.rawValue], "isError": true]
        }
    }

    private static func text(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private var mcpClient: String? {
        state.lock()
        defer { state.unlock() }
        return clientName
    }

    private func request(_ type: AgentRequestKind) -> AgentRequest {
        var request = AgentRequest(type: type, id: 1)
        request.version = AgentConstants.protocolVersion
        request.client = "mcp"
        request.mcpClient = mcpClient
        return request
    }

    /// Sends `request` from `folder`, which the app reads as this process's working folder.
    private func exchange(_ request: AgentRequest, in folder: String, cancellation: Cancellation) throws -> Result<AgentResponse, AppConnection.Failure> {
        appLock.lock()
        defer { appLock.unlock() }
        guard chdir(folder) == 0 else { throw Refusal(.usage, detail: "Cannot use the folder \(folder).") }
        return AppConnection.send(request, cancellation: cancellation)
    }

    private func ask(_ request: AgentRequest, in folder: String, cancellation: Cancellation) throws -> AgentResponse {
        switch try exchange(request, in: folder, cancellation: cancellation) {
        case .failure(let failure):
            throw Refusal(failure.code, detail: failure.detail)
        case .success(let answer):
            if let code = answer.errorCode { throw Refusal(code, ref: answer.ref, refs: answer.refs ?? [], detail: answer.detail) }
            return answer
        }
    }

    private func status(_ arguments: [String: Any], cancellation: Cancellation) throws -> [String: Any] {
        try Input(arguments, allowed: []).done()
        switch try exchange(request(.status), in: home, cancellation: cancellation) {
        case .failure(let failure):
            let running = failure.code == .accessOff
            return [
                "running": running,
                "agentAccess": false,
                "message": running
                    ? "PasswordPie is running with agent access off. Ask the owner to turn it on in PasswordPie > Preferences > Agents."
                    : "PasswordPie is not running. passwordpie_list, passwordpie_run and passwordpie_read start it.",
            ]
        case .success(let answer):
            if let code = answer.errorCode { throw Refusal(code) }
            guard let status = answer.status else { throw Refusal(.appUnavailable) }
            return [
                "running": true,
                "locked": status.locked,
                "agentAccess": status.access,
                "agent": status.agent,
                "project": status.project,
                "grants": status.grants,
                "proposals": (try? JSONSerialization.jsonObject(with: AgentCoding.encode(status.proposals ?? []))) ?? [],
                "requests": (try? JSONSerialization.jsonObject(with: AgentCoding.encode(status.requests ?? []))) ?? [],
            ]
        }
    }

    private func list(_ arguments: [String: Any], cancellation: Cancellation) throws -> [String: Any] {
        let input = Input(arguments, allowed: ["query", "cwd"])
        let query = try input.string("query")
        let cwd = try input.folder("cwd")
        try input.done()
        var request = request(.list)
        request.query = query.flatMap { $0.isEmpty ? nil : $0 }
        let items = try ask(request, in: cwd, cancellation: cancellation).items ?? []
        let listed = (try? JSONSerialization.jsonObject(with: AgentCoding.encode(items))) ?? []
        return ["items": listed]
    }

    private func wallet(_ tool: WalletCLI, _ arguments: [String: Any], cancellation: Cancellation) throws -> [String: Any] {
        if tool == .sign, arguments["method"] as? String == "eth_sign" || !Set(arguments.keys).isDisjoint(with: ["digest", "hash", "eth_sign"]) {
            throw Refusal(.blindSignForbidden)
        }
        let input = Input(arguments, allowed: Set(tool.properties.keys))
        try input.done()
        var request = try tool.request(client: "mcp", ref: input.string("ref"),
            wait: input.integer("wait", in: 0...AgentConstants.maxWaitSeconds), reason: input.string("reason"),
            transaction: input.string("transaction"), typedData: input.string("typedData"))
        request.mcpClient = mcpClient
        let reply = try ask(request, in: home, cancellation: cancellation)
        guard let data = WalletCLI.output(reply, for: request) else { throw Refusal(.appUnavailable) }
        let object = try JSONSerialization.jsonObject(with: data)
        switch tool {
        case .list: return ["wallets": object]
        case .log: return ["log": object]
        case .address, .sign:
            guard let result = object as? [String: Any] else { throw Refusal(.appUnavailable) }
            return result
        }
    }

    private func read(_ arguments: [String: Any], cancellation: Cancellation) throws -> [String: Any] {
        let input = Input(arguments, allowed: ["ref", "reason"])
        guard let ref = try input.string("ref") else { throw Refusal(.usage, detail: "ref is required: pp://folder/item[/field].") }
        try Input.check(reference: ref)
        let reason = try input.string("reason")
        try input.done()
        var request = request(.read)
        request.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .shown)]
        request.reason = reason
        let answer = try ask(request, in: home, cancellation: cancellation)
        guard let value = answer.secrets?.first, value.bytes != nil else { throw Refusal(.denied) }
        if let text = value.value { return ["value": text] }
        return ["base64": value.base64 ?? ""]
    }

    /// `passwordpie login` as a tool: the same request, the same window, the same answer. Never a value.
    private func login(_ arguments: [String: Any], cancellation: Cancellation) throws -> [String: Any] {
        let input = Input(arguments, allowed: ["ref", "url", "submit", "browser", "reason"])
        let ref = try input.string("ref").flatMap { $0.isEmpty ? nil : $0 }
        let url = try input.string("url").flatMap { $0.isEmpty ? nil : $0 }
        let submit = try input.boolean("submit") ?? false
        let browser = try input.string("browser")
        let reason = try input.string("reason")
        try input.done()
        if let ref { try Input.check(reference: ref) }
        guard ref != nil || url != nil else {
            throw Refusal(.usage, detail: "ref or url is required: the item to log in with, or the page to be offered the visible items for.")
        }
        if let browser, AgentBrowserName(rawValue: browser) == nil { throw Refusal(.usage, detail: "browser must be chrome or safari.") }
        var request = request(.login)
        request.secrets = ref.map { [AgentSecretRequest(name: nil, ref: $0, delivery: .fill)] }
        request.url = url
        request.submit = submit
        request.browser = browser
        request.reason = reason
        guard let login = try ask(request, in: home, cancellation: cancellation).login else { throw Refusal(.appUnavailable) }
        var result = (try? JSONSerialization.jsonObject(with: AgentCoding.encode(login))) as? [String: Any] ?? [:]
        result["message"] = login.line(mcp: true)
        return result
    }

    private func run(_ arguments: [String: Any], cancellation: Cancellation) throws -> [String: Any] {
        let input = Input(arguments, allowed: ["command", "cwd", "env", "files", "stdin", "envFile", "envFiles", "reason", "timeoutSeconds"])
        let command = try input.strings("command")
        guard !command.isEmpty, !command[0].isEmpty else { throw Refusal(.usage, detail: "command is required: the program and its arguments, as an array.") }
        let cwd = try input.folder("cwd")
        var inputs = RunInputs()
        do {
            for (name, ref) in try input.map("env") { try inputs.add(AgentSecretRequest(name: name, ref: ref, delivery: .env)) }
            for (name, ref) in try input.map("files") { try inputs.add(AgentSecretRequest(name: name, ref: ref, delivery: .file)) }
            if let ref = try input.string("stdin") { try inputs.add(AgentSecretRequest(name: nil, ref: ref, delivery: .stdin)) }
            // `envFile`, then each of `envFiles`: a later file's line replaces an earlier one's of the same name.
            for path in (try input.string("envFile").map { [$0] } ?? []) + (try input.strings("envFiles")) {
                let file = try Self.envFile(path, cwd: cwd)
                guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { throw Refusal(.usage, detail: "Could not read \(path).") }
                try inputs.add(envFile: text, path: path)
            }
        } catch let problem as RunInputs.Problem {
            throw Refusal(.usage, detail: problem.message)
        }
        let secrets = inputs.secrets
        let literals = inputs.literals.map { ($0.name, $0.value) }
        let reason = try input.string("reason")
        let timeout = try input.integer("timeoutSeconds", in: 1...MCPLimits.maxTimeoutSeconds) ?? MCPLimits.defaultTimeoutSeconds
        try input.done()
        guard !secrets.isEmpty else {
            throw Refusal(.usage, detail: "passwordpie_run needs at least one secret in env, files, stdin, envFile or envFiles.")
        }

        var environment = ProcessInfo.processInfo.environment
        guard let program = ProgramPath.resolve(command[0], path: environment["PATH"], cwd: cwd) else {
            throw Refusal(.usage, detail: "Command not found: \(command[0]).")
        }
        var request = request(.use)
        request.secrets = secrets
        request.program = program
        request.argv = command
        request.reason = reason
        request.masking = true
        // What the run adds from its .env.pp, each name with a hash of its value: a standing permission is bound to them,
        // and is not used when one makes programs load code.
        request.setAdded(inputs.literals)
        let answer = try ask(request, in: cwd, cancellation: cancellation)

        for (name, value) in literals { environment[name] = value }
        let prepared = try PreparedRun.make(secrets: secrets, answer: answer, environment: environment, masking: true)
        defer { prepared.removeFiles() }
        let warnings = Lines(prepared.notes)
        let client = mcpClient
        let outcome = try CapturedRun.run(CapturedRun.Plan(
            path: program,
            argv: command,
            environment: prepared.environment,
            cwd: cwd,
            stdin: prepared.stdin,
            mask: prepared.values,
            timeout: TimeInterval(timeout),
            watched: prepared.watched,
            report: { [self] finding in
                warnings.append(finding.warning)
                FileHandle.standardError.write(Data((finding.warning + "\n").utf8))
                // From the run's folder, in turn with the other requests, so Activity names the run's project.
                let notice = ArgumentNotice.request(finding, client: "mcp", mcpClient: client)
                ArgumentNotice.dispatch { [self] in _ = try? exchange(notice, in: cwd, cancellation: Cancellation()) }
            }
        ), cancellation: cancellation)
        var result: [String: Any] = [
            "exitCode": Int(outcome.exitCode),
            "stdout": outcome.stdout,
            "stderr": outcome.stderr,
            "concealed": outcome.concealed,
            "truncated": outcome.truncated,
        ]
        if outcome.timedOut {
            result["timedOut"] = true
            warnings.append("PasswordPie: the command did not finish in \(timeout) seconds and was ended.")
        }
        let all = warnings.all
        if !all.isEmpty { result["warnings"] = all }
        return result
    }

    /// The file an `envFile` names, with every link followed: a file inside the project of `cwd` (the nearest folder at
    /// or above it holding `.git`, else `cwd` itself, as the app works the project out), so a subfolder may name
    /// `../.env.pp`. Anything else is refused: an agent names these paths, and what a file sets reaches the command.
    static func envFile(_ path: String, cwd: String) throws -> String {
        /// Every link followed; nil when there is no such file.
        func real(_ path: String) -> String? {
            guard let resolved = Darwin.realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let full = path.hasPrefix("/") ? path : (cwd as NSString).appendingPathComponent(path)
        guard let file = real(full) else { throw Refusal(.usage, detail: "Could not read \(path).") }
        // Both sides with their links followed: `/tmp` is a link, and so may a folder of the project be.
        let found = CallerInspector.project(for: real(cwd) ?? cwd)
        let project = real(found) ?? found
        guard file.hasPrefix(project == "/" ? "/" : project + "/") else {
            throw Refusal(.usage, detail: "\(path) is outside the project (\(project)). passwordpie_run reads env files inside the project only.")
        }
        return file
    }

    /// `passwordpie save` as a tool: runs `command` and saves what it prints, so the value never passes through the
    /// conversation. The owner approves the command first, in a window that shows it and where its output goes; nothing
    /// runs without that, and the command's standard output is never returned.
    private func save(_ arguments: [String: Any], cancellation: Cancellation) throws -> [String: Any] {
        let input = Input(arguments, allowed: ["ref", "command", "cwd", "reason", "timeoutSeconds"])
        guard let ref = try input.string("ref") else { throw Refusal(.usage, detail: "ref is required: where the value goes, pp://folder/item[/field].") }
        try Input.check(reference: ref)
        let command = try input.strings("command")
        guard !command.isEmpty, !command[0].isEmpty else {
            throw Refusal(.usage, detail: "command is required: the program that prints the value and its arguments, as an array.")
        }
        let cwd = try input.folder("cwd")
        let reason = try input.string("reason")
        let timeout = try input.integer("timeoutSeconds", in: 1...MCPLimits.maxTimeoutSeconds) ?? MCPLimits.defaultSaveTimeoutSeconds
        try input.done()
        let environment = ProcessInfo.processInfo.environment
        guard let program = ProgramPath.resolve(command[0], path: environment["PATH"], cwd: cwd) else {
            throw Refusal(.usage, detail: "Command not found: \(command[0]).")
        }
        // Before anything runs: the owner sees the command, where its output goes, and approves with Touch ID. The answer
        // is a ticket for the request that brings the output; the app keeps nothing yet.
        var approval = request(.save)
        approval.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
        approval.argv = command
        approval.program = program
        approval.reason = reason
        approval.commandSeconds = timeout
        let ticket: String
        do {
            guard let given = try ask(approval, in: cwd, cancellation: cancellation).ticket, !given.isEmpty else {
                throw Refusal(.appUnavailable, detail: "PasswordPie gave no approval for the command.")
            }
            ticket = given
        } catch let refusal as Refusal {
            throw Refusal(refusal.code, ref: refusal.ref, refs: refusal.refs, detail: refusal.detail, note: "Nothing was run.")
        }
        func output() -> AgentRequest {
            var carrying = self.request(.save)
            carrying.secrets = [AgentSecretRequest(name: nil, ref: ref, delivery: .save)]
            carrying.ticket = ticket
            return carrying
        }
        // Best effort: the app writes the failure to Activity and forgets the approval. Sent even when this call was
        // cancelled, so on its own connection.
        func reportFailure(_ why: AgentSaveCommandFailure) {
            var failed = output()
            failed.commandFailed = why
            _ = try? exchange(failed, in: cwd, cancellation: Cancellation())
        }

        let outcome: CapturedRun.Outcome
        do {
            outcome = try CapturedRun.run(CapturedRun.Plan(
                path: program, argv: command, environment: environment, cwd: cwd, stdin: nil, mask: [], timeout: TimeInterval(timeout),
                raw: true, rawLimit: AgentConstants.maxSaveBytes + 2
            ), cancellation: cancellation)
        } catch {
            reportFailure(cancellation.isCancelled ? .cancelled : .exit)
            throw error
        }
        let printed = outcome.raw[0]
        let attachment = RunFolder.namesAttachment(ref)
        let value = try? SaveInput.value(printed, attachment: attachment)
        // Standard error is the agent's, with the value (and whatever was printed instead) concealed.
        var masker = OutputMasker(values: [value ?? printed].filter { !$0.isEmpty })
        var errors = Clipped(limit: MCPLimits.streamBytes)
        errors.append(masker.feed(outcome.raw[1]))
        errors.append(masker.finish(cut: outcome.rawDropped[1] > 0 || outcome.timedOut))
        let stderr = errors.text
        func failed(_ why: String, _ failure: AgentSaveCommandFailure) -> Refusal {
            reportFailure(cancellation.isCancelled ? .cancelled : failure)
            let end = stderr.isEmpty ? "" : " Its standard error ends: " + String(stderr.suffix(1000))
            return Refusal(.usage, detail: why + " Nothing was saved." + end)
        }
        if cancellation.isCancelled { throw failed("The call was cancelled.", .cancelled) }
        if outcome.timedOut { throw failed("The command did not finish in \(timeout) seconds and was ended.", .timedOut) }
        guard outcome.exitCode == 0 else { throw failed("The command exited with \(outcome.exitCode).", .exit) }
        guard outcome.rawDropped[0] == 0 else { throw failed("The command printed more than \(AgentConstants.maxSaveBytes / 1024) KiB.", .tooLarge) }
        let bytes: Data
        do {
            bytes = try SaveInput.value(printed, attachment: attachment)
        } catch let problem as UsageError {
            throw failed(problem.message, .unusable)
        }

        var carrying = output()
        carrying.setSaved(bytes)
        guard let save = try ask(carrying, in: cwd, cancellation: cancellation).save else { throw Refusal(.appUnavailable) }
        var result: [String: Any] = [
            "outcome": save.outcome.rawValue,
            "proposal": save.proposal,
            "exitCode": Int(outcome.exitCode),
            "stderr": stderr,
        ]
        if let saved = save.ref { result["ref"] = saved }
        if let change = save.change { result["change"] = change.rawValue }
        result["message"] = save.outcome == .saved
            ? "PasswordPie: saved \(ref) (\(save.change?.rawValue ?? "saved")). Use it with passwordpie_run; reading it back asks the owner."
            : AgentRefusal.mcp(.pending, detail: "The save of \(ref) waits for the owner (proposal \(save.proposal)).")
        return result
    }

    // MARK: What the agent sees

    static let instructions = """
    PasswordPie keeps the owner's passwords and keys on this Mac. Use passwordpie_run to run a command with secrets: \
    PasswordPie gives the values to the command, not to you, and conceals them in its output. passwordpie_list shows \
    what the owner explicitly made visible to agents; for a website account not listed there, you may still request \
    it by domain using pp://site/<domain>[/<field>] (in passwordpie_run or passwordpie_read) or passwordpie_login \
    with url. Domain lookups are rate-limited to prevent account scanning, and every match still requires owner \
    approval. To sign in on a website in the owner's browser, open its sign-in page and use \
    passwordpie_login: PasswordPie fills the form, and you never see the password. When you create a key or token, \
    save it with passwordpie_save, which runs the command that prints it and hands the output to PasswordPie, rather \
    than printing it or writing it to a file: the owner is shown the command and where its output goes, and approves \
    with Touch ID before it runs. Each use and each save asks the owner, who approves with Touch ID. \
    For visible wallets use passwordpie_wallet_list, passwordpie_wallet_address, passwordpie_wallet_log and \
    passwordpie_wallet_sign. Never request a wallet password, private key or seed phrase. \
    \(AgentConstants.mcpGuidance)
    """

    static var tools: [[String: Any]] {
        let reference = "A reference: pp://<folder>/<item>[/<field>], pp://id/<UUID>[/<field>], or pp://site/<domain>[/<field>]; the field is password (the default), username, url, notes, a custom field's name, or attachment/<name>."
        let guidance = " " + AgentConstants.mcpGuidance
        return [
            [
                "name": "passwordpie_status",
                "title": "PasswordPie status",
                "description": "Whether PasswordPie is running and unlocked, whether agent access is on, who PasswordPie sees asking (worked out from the process tree) and the project, the standing permissions that apply, and your saves (passwordpie_save) with whether the owner saved them. No values and no items." + guidance,
                "inputSchema": ["type": "object", "properties": [String: Any](), "additionalProperties": false],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "passwordpie_list",
                "title": "List visible secrets",
                "description": "The items visible to agents: their references (pp://…), titles, folders, field and attachment names, and whether a standing permission covers this agent and project. Never a value. Use a reference from here in passwordpie_run." + guidance,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Words to match in titles, folders, fields and attachments. Leave out to list everything visible."],
                        "cwd": ["type": "string", "description": "The absolute path of the project folder you work in."],
                    ],
                    "required": ["cwd"],
                    "additionalProperties": false,
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "passwordpie_run",
                "title": "Run a command with secrets",
                "description": "Runs a command with secrets from PasswordPie without you seeing them, after the owner approves with Touch ID. `command` is the program and its arguments as an array, run without a shell; to use a shell, pass [\"sh\", \"-c\", \"…\"], where $NAME then expands inside the command. `env` sets variables to values, `files` writes values to short-lived files (0600, removed when the command ends) and sets the variables to their paths, `stdin` writes one value to standard input. Every value in the output is replaced with [concealed by PasswordPie]; each of stdout and stderr is cut to 64 KiB (the start and the end). Never put a value on the command line: PasswordPie warns when one appears on a command line under the command. The result has the exit code, the output, how many values were concealed, and any warnings." + guidance,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "command": ["type": "array", "items": ["type": "string"], "minItems": 1, "description": "The program and its arguments, for example [\"npm\", \"run\", \"deploy\"]."],
                        "cwd": ["type": "string", "description": "The absolute path of the folder to run the command in: your project."],
                        "env": ["type": "object", "additionalProperties": ["type": "string"], "description": "Environment variables to set to secrets: {\"NAME\": \"pp://…\"}. " + reference],
                        "files": ["type": "object", "additionalProperties": ["type": "string"], "description": "Secrets to write to short-lived files: {\"NAME\": \"pp://…\"}; NAME holds the file's path."],
                        "stdin": ["type": "string", "description": "A reference whose value is written to the command's standard input."],
                        "envFile": ["type": "string", "description": "A .env.pp file of NAME=pp://… lines (NAME=file:pp://… for a file), relative to cwd. It must be inside the project (the folder holding .git, else cwd): ../.env.pp from a subfolder is fine, a path outside the project is refused."],
                        "envFiles": ["type": "array", "items": ["type": "string"], "description": "More .env.pp files, read after envFile in this order. A later file's line replaces an earlier file's line of the same name, so a file kept on this Mac only can add or change what the committed one says; env and files win over both."],
                        "reason": ["type": "string", "description": "Why, in a few words, for the owner's approval window."],
                        "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": MCPLimits.maxTimeoutSeconds, "description": "How long the command may run once approved, in seconds. Default \(MCPLimits.defaultTimeoutSeconds), at most \(MCPLimits.maxTimeoutSeconds)."],
                    ],
                    "required": ["command", "cwd"],
                    "additionalProperties": false,
                ],
                "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": true],
            ],
            [
                "name": "passwordpie_read",
                "title": "Show a secret to the agent",
                "description": "Returns the value itself. It enters this conversation, and the model provider's records, and stays there: prefer passwordpie_run, which gives the value to a command without you seeing it. Use this only when you must see the value. It asks the owner every time, saying you will see it; no standing permission covers it." + guidance,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "ref": ["type": "string", "description": reference],
                        "reason": ["type": "string", "description": "Why you need to see the value, for the owner's approval window."],
                    ],
                    "required": ["ref"],
                    "additionalProperties": false,
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "passwordpie_save",
                "title": "Save a new secret",
                "description": "Saves a key or token you created into PasswordPie without it passing through this conversation. The owner is shown `command` (an argument array, run without a shell; [\"sh\", \"-c\", \"…\"] for a pipeline), the folder it runs in, and where its output goes, and approves with Touch ID before anything runs; rejected, or not answered in 2 minutes, means it did not run. Once approved it runs in `cwd`, and what it prints on standard output (one line break at the end dropped; at most 64 KiB) is saved to `ref` with no second question. Nothing runs while PasswordPie is locked, or when it would refuse the save (a reference it cannot save to, a command longer than 400 characters as shown, too many saves already waiting). The owner never sees the value. A visible item at that place is changed and its old value kept in its history; else a new item is made, visible to agents: with three parts or more the last part of ref is the field (pp://Agents/Stripe/API key), with two the item's password. The result has `outcome` (saved, or pending: the owner answers later in PasswordPie, and passwordpie_status lists it), `proposal`, the item's `ref` when saved, the exit code and the command's standard error with the value concealed. Never the value. Do not print the value yourself first." + guidance,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "ref": ["type": "string", "description": "Where the value goes: pp://<folder>/<item>[/<field>] or pp://id/<UUID>[/<field>]; the field is password, username, url, notes, a custom field's name, or attachment/<name>."],
                        "command": ["type": "array", "items": ["type": "string"], "minItems": 1, "description": "The program that prints the value, and its arguments, for example [\"openssl\", \"rand\", \"-hex\", \"32\"]."],
                        "cwd": ["type": "string", "description": "The absolute path of the folder to run the command in: your project."],
                        "reason": ["type": "string", "description": "What the secret is, in a few words, for the owner's window."],
                        "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": MCPLimits.maxTimeoutSeconds, "description": "How long the command may run, in seconds. Default \(MCPLimits.defaultSaveTimeoutSeconds), at most \(MCPLimits.maxTimeoutSeconds)."],
                    ],
                    "required": ["ref", "command", "cwd"],
                    "additionalProperties": false,
                ],
                "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": true],
            ],
            [
                "name": "passwordpie_login",
                "title": "Log in on a website",
                "description": "Signs in on a website in the owner's own browser (Chrome or Safari, with PasswordPie's extension), after the owner approves with Touch ID: PasswordPie fills the username and password into the sign-in form of the tab in front, and with submit also presses the form's own button. Open the site's sign-in page in that tab first; PasswordPie never switches tabs. You never see the password or the two-step code. The result is the outcome (filled, submitted, no-matching-tab, site-mismatch, timed-out, no-fields) and, once the owner allowed it, the item's title, username and websites. Check the page afterwards to see whether the site accepted it. Not for a headless browser: use passwordpie_run there." + guidance,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "ref": ["type": "string", "description": "The item to log in with: pp://<folder>/<item>, pp://id/<UUID>, or pp://site/<domain> (no field). Leave out to look up matching accounts for url's website."],
                        "url": ["type": "string", "description": "The sign-in page's address. Without ref, looks up matching accounts for its website across open agent-enabled databases and asks the owner."],
                        "submit": ["type": "boolean", "description": "Also press the form's own button after filling it. Default false."],
                        "browser": ["type": "string", "enum": ["chrome", "safari"], "description": "Which browser. Leave out for the one whose PasswordPie extension is connected."],
                        "reason": ["type": "string", "description": "Why, in a few words, for the owner's approval window."],
                    ],
                    "additionalProperties": false,
                ],
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": true],
            ],
        ] + WalletCLI.allCases.map(\.tool)
    }
}

/// A tool call's arguments, checked: every key known, every value of its type. A key the tool does not take is refused
/// rather than ignored, so nothing the agent sends is taken for an option that does not exist.
struct Input {
    private let arguments: [String: Any]
    private let allowed: Set<String>

    init(_ arguments: [String: Any], allowed: Set<String>) {
        self.arguments = arguments
        self.allowed = allowed
    }

    func done() throws {
        if let unknown = arguments.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw Refusal(.usage, detail: "Unknown argument \(unknown).")
        }
    }

    func string(_ key: String) throws -> String? {
        guard let value = arguments[key], !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw Refusal(.usage, detail: "\(key) must be a string.") }
        return text
    }

    func strings(_ key: String) throws -> [String] {
        guard let value = arguments[key], !(value is NSNull) else { return [] }
        guard let list = value as? [Any], let texts = list as? [String] else { throw Refusal(.usage, detail: "\(key) must be an array of strings.") }
        guard !texts.contains(where: { $0.contains("\0") }) else { throw Refusal(.usage, detail: "\(key) holds a NUL character.") }
        return texts
    }

    /// `{NAME: ref}`, sorted by name.
    func map(_ key: String) throws -> [(String, String)] {
        guard let value = arguments[key], !(value is NSNull) else { return [] }
        guard let object = value as? [String: Any] else { throw Refusal(.usage, detail: "\(key) must be an object of NAME: \"pp://…\".") }
        return try object.keys.sorted().map { name in
            guard let ref = object[name] as? String else { throw Refusal(.usage, detail: "\(key).\(name) must be a reference string.") }
            return (name, ref)
        }
    }

    func boolean(_ key: String) throws -> Bool? {
        guard let value = arguments[key], !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw Refusal(.usage, detail: "\(key) must be true or false.") }
        return number.boolValue
    }

    func integer(_ key: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let value = arguments[key], !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded(), let integer = Int(exactly: number.doubleValue), range.contains(integer) else {
            throw Refusal(.usage, detail: "\(key) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return integer
    }

    /// An absolute path of an existing folder, standardized.
    func folder(_ key: String) throws -> String {
        guard let path = try string(key), path.hasPrefix("/") else {
            throw Refusal(.usage, detail: "\(key) is required: the absolute path of an existing folder.")
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            throw Refusal(.usage, detail: "\(key) is not an existing folder: \(path).")
        }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func check(reference ref: String) throws {
        guard (try? AgentReference(ref)) != nil else { throw Refusal(.usage, detail: "\(ref) is not a reference (pp://folder/item[/field]).") }
    }
}

/// Warnings gathered from the argument watch's thread and this one.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String]

    init(_ lines: [String]) {
        self.lines = lines
    }

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}
