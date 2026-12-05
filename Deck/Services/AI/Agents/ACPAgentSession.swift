// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The Cursor CLI or the Antigravity CLI holding one chat over the Agent Client Protocol: one process
// per chat, each turn a prompt request on its input, the session loaded again after a restart. When
// the agent asks before running a tool, Deck's own tools are allowed and every other tool refused.

import Foundation

actor ACPAgentSession: AgentSession {
    nonisolated let tool: AgentCLITool

    private struct Turn {
        var onEvent: @Sendable (AgentEvent) -> Void
        var cancelRequested = false
        var heardFrom = false
        var silent = false
    }

    private struct Reply: @unchecked Sendable {
        var result: [String: Any]
        var error: ACPError?
    }

    private let launch: AgentLaunch
    private let profile: ACPAgentProfile
    private let turns = AgentTurnQueue()
    private var process: AgentProcess?
    private var workspace: URL?
    private var nextRequestID = 0
    private var replies: [Int: CheckedContinuation<Reply, Error>] = [:]
    private var agentSessionID: String?
    /// Whether the running process has the session open.
    private var sessionOpen = false
    /// While the agent replays a loaded session's history, which Deck already shows.
    private var loading = false
    private var canLoad = false
    private var runningModel = ""
    private var turn: Turn?

    init(launch: AgentLaunch, profile: ACPAgentProfile) {
        tool = launch.tool
        self.launch = launch
        self.profile = profile
        agentSessionID = launch.resume
    }

    func sessionID() -> String? { agentSessionID }

    var isRunning: Bool { process?.isRunning == true }

    nonisolated func run(_ request: AgentTurnRequest, onEvent: @escaping @Sendable (AgentEvent) -> Void) async throws -> AgentTurnEnd {
        try await turns.run { try await self.runTurn(request, onEvent: onEvent) }
    }

    nonisolated func warmUp(model: String, effort: String) async throws {
        try await turns.run { try await self.open(model: model) }
    }

    func cancelTurn() {
        guard turn != nil, let process, let agentSessionID else { return }
        turn?.cancelRequested = true
        process.write(ACP.notification(method: "session/cancel", params: ACP.sessionParams(sessionID: agentSessionID)))
        Task {
            try? await Task.sleep(for: AgentTimeouts.cancel)
            self.stopIfStillCancelling()
        }
    }

    func close() async {
        guard let process else { return }
        _ = await process.finish(grace: 3)
    }

    // MARK: - Turns

    private func runTurn(_ request: AgentTurnRequest, onEvent: @escaping @Sendable (AgentEvent) -> Void) async throws -> AgentTurnEnd {
        try await open(model: request.model)
        guard let agentSessionID else { throw AgentSessionError.couldNotStart(tool, "") }
        turn = Turn(onEvent: onEvent)
        watchFirstResponse()
        let reply: Reply
        do {
            reply = try await send("session/prompt", ACP.promptParams(sessionID: agentSessionID, text: request.text), timeout: nil)
        } catch {
            let ended = turn
            turn = nil
            if ended?.cancelRequested == true { return .cancelled }
            if ended?.silent == true { throw AgentSessionError.notResponding(tool) }
            throw error
        }
        let cancelled = turn?.cancelRequested == true
        turn = nil
        if let error = reply.error {
            if cancelled { return .cancelled }
            if error.needsSignIn { throw AgentSessionError.signedOut(tool) }
            return .failed(error.message)
        }
        let end = ACP.turnEnd(fromPromptResult: reply.result)
        return cancelled ? .cancelled : end
    }

    /// Starts the agent and opens the session, or brings the open one to `model`.
    private func open(model modelID: String) async throws {
        if let process, process.isRunning, sessionOpen {
            guard modelID != runningModel else { return }
            if profile.choosesModelInSession, let agentSessionID {
                let reply = try await send("session/set_model", ACP.setModelParams(sessionID: agentSessionID, modelID: modelID), timeout: AgentTimeouts.control)
                if reply.error == nil {
                    runningModel = modelID
                    return
                }
            }
            // The model is fixed at launch: continue the session in a new process.
            _ = await process.finish(grace: 3)
        }
        try await start(modelID: modelID)
        do {
            try await openSession(modelID: modelID)
        } catch {
            if let process { _ = await process.finish(grace: 1) }
            throw error
        }
    }

    private func start(modelID: String) async throws {
        let prepared: (workspace: URL, environment: [String: String])
        do {
            prepared = try await profile.prepare(launch)
        } catch {
            throw AgentSessionError.couldNotStart(tool, error.localizedDescription)
        }
        let arguments = profile.arguments(profile.choosesModelInSession ? "" : modelID)
        let process = AgentProcess(
            executable: launch.executable, arguments: arguments, environment: prepared.environment,
            directory: prepared.workspace, toolKey: launch.tools?.key
        )
        do {
            try process.start()
        } catch {
            throw AgentSessionError.couldNotStart(tool, error.localizedDescription)
        }
        self.process = process
        workspace = prepared.workspace
        sessionOpen = false
        runningModel = profile.choosesModelInSession ? "" : modelID
        Task { await self.readLines(of: process) }

        let reply = try await send("initialize", ACP.initializeParams(clientVersion: Self.clientVersion), timeout: AgentTimeouts.handshake)
        if let error = reply.error {
            throw AgentSessionError.couldNotStart(tool, error.message)
        }
        canLoad = (reply.result["agentCapabilities"] as? [String: Any])?["loadSession"] as? Bool ?? false
    }

    private func openSession(modelID: String) async throws {
        let cwd = (workspace ?? launch.workspace).path
        let servers = launch.tools.map { [$0.server] } ?? []
        if let resume = agentSessionID {
            guard canLoad else { throw AgentSessionError.cannotResume }
            loading = true
            let reply = try await send("session/load", ACP.loadSessionParams(sessionID: resume, cwd: cwd, servers: servers), timeout: AgentTimeouts.handshake)
            loading = false
            if let error = reply.error {
                if error.needsSignIn { throw AgentSessionError.signedOut(tool) }
                throw AgentSessionError.cannotResume
            }
        } else {
            let params = ACP.newSessionParams(cwd: cwd, servers: servers, systemPrompt: profile.takesSystemPrompt ? launch.instructions : nil)
            var reply = try await send("session/new", params, timeout: AgentTimeouts.handshake)
            if let error = reply.error, error.needsSignIn, let method = profile.authMethod {
                // Signing in needs a person, in Terminal; an agent that waits for one is signed out.
                let auth = try await send("authenticate", ["methodId": method], timeout: AgentTimeouts.control)
                if auth.error != nil { throw AgentSessionError.signedOut(tool) }
                reply = try await send("session/new", params, timeout: AgentTimeouts.handshake)
            }
            if let error = reply.error {
                if error.needsSignIn { throw AgentSessionError.signedOut(tool) }
                throw AgentSessionError.couldNotStart(tool, error.message)
            }
            guard let id = reply.result["sessionId"] as? String else {
                throw AgentSessionError.couldNotStart(tool, "")
            }
            agentSessionID = id
        }
        sessionOpen = true
        if profile.choosesModelInSession, !modelID.isEmpty, let agentSessionID {
            let reply = try await send("session/set_model", ACP.setModelParams(sessionID: agentSessionID, modelID: modelID), timeout: AgentTimeouts.control)
            if reply.error == nil { runningModel = modelID }
        }
    }

    nonisolated private static var clientVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
    }

    // MARK: - Messages

    private func send(_ method: String, _ params: [String: Any], timeout: Duration?) async throws -> Reply {
        guard let process, process.isRunning else { throw AgentSessionError.exited(tool, "") }
        nextRequestID += 1
        let id = nextRequestID
        let line = ACP.request(id: id, method: method, params: params)
        return try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Reply, Error>) in
            replies[id] = waiter
            process.write(line)
            if let timeout {
                Task {
                    try? await Task.sleep(for: timeout)
                    self.replies.removeValue(forKey: id)?.resume(throwing: AgentSessionError.notResponding(self.tool))
                }
            }
        }
    }

    private func readLines(of process: AgentProcess) async {
        for await line in process.lines where process === self.process {
            handle(line, from: process)
        }
        let exit = await process.waitForExit()
        ended(process, exit: exit)
    }

    private func handle(_ line: Data, from process: AgentProcess) {
        turn?.heardFrom = true
        guard let message = ACP.parse(line) else { return }
        switch message {
        case .response(let id, let result, let error):
            replies.removeValue(forKey: id)?.resume(returning: Reply(result: result, error: error))
        case .notification(let method, let params):
            guard method == "session/update", !loading,
                  params["sessionId"] as? String == agentSessionID,
                  let event = ACP.event(fromUpdate: params) else { return }
            turn?.onEvent(event)
        case .request(let id, let method, let params):
            if method == "session/request_permission" {
                // Only a call of one of this session's Deck tools, in this session, is allowed.
                var allow = false
                if params["sessionId"] as? String == agentSessionID, let tools = launch.tools {
                    allow = ACP.asksForTool(params, server: tools.server.name, tools: tools.names)
                }
                process.write(ACP.reply(to: id, result: ACP.permissionResult(params, allow: allow)))
            } else {
                process.write(ACP.reply(to: id, errorCode: -32601, message: "Deck does not offer \(method)"))
            }
        }
    }

    private func ended(_ ended: AgentProcess, exit: AgentProcess.Exit) {
        guard ended === process else { return }
        process = nil
        sessionOpen = false
        loading = false
        let failure = AgentSessionError.exited(tool, AgentSessionError.detail(exit.errorOutput))
        let waiting = replies
        replies.removeAll()
        waiting.values.forEach { $0.resume(throwing: failure) }
    }

    private func watchFirstResponse() {
        Task {
            try? await Task.sleep(for: AgentTimeouts.firstResponse)
            await self.failIfSilent()
        }
    }

    private func failIfSilent() async {
        guard let current = turn, !current.heardFrom, !current.cancelRequested else { return }
        turn?.silent = true
        if let process { _ = await process.finish(grace: 1) }
    }

    private func stopIfStillCancelling() {
        guard turn?.cancelRequested == true else { return }
        process?.stop(grace: 1)
    }
}

/// What differs between the agents Deck speaks ACP with.
nonisolated struct ACPAgentProfile: Sendable {
    /// Launch arguments for `model` (empty when the session chooses it), ending with the ACP command.
    var arguments: @Sendable (_ model: String) -> [String]
    /// The sign-in method to call when the agent asks for one.
    var authMethod: String?
    /// Whether Deck's instructions go into the session's system prompt; otherwise they lead the first prompt.
    var takesSystemPrompt: Bool
    /// Whether the model is chosen in the session; otherwise it is a launch argument.
    var choosesModelInSession: Bool
    /// Gets the agent's folder ready; returns it and the agent's environment.
    var prepare: @Sendable (_ launch: AgentLaunch) async throws -> (workspace: URL, environment: [String: String])
}
