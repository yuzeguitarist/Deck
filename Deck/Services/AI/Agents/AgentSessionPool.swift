// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The agent sessions behind Deck's chats. A chat keeps its agent running between turns and stops
// it after a while without one; the next turn then continues the agent's saved session in a new
// process. What each session has been sent is kept on disk, so a chat goes on with its session only
// while the session has seen exactly the chat so far.

import Foundation

actor AgentSessionPool {
    static let shared = AgentSessionPool()

    // An idle agent holds 100–250 MB, so few are kept running and not for long.

    /// How long a chat's agent keeps running after its last turn.
    private static let idleLifetime: Duration = .seconds(5 * 60)
    /// Agents kept running at most; the one idle longest stops first.
    private static let runningLimit = 2
    /// How long an agent started ahead of a new chat waits for it.
    private static let spareLifetime: Duration = .seconds(2 * 60)

    struct Lease: Sendable {
        let session: AgentSession
        /// Names the session to Deck's tool bridge.
        let key: String
        /// Whether the session begins with this turn, so the turn brings the conversation so far.
        let isNew: Bool
    }

    /// Builds what starts a session: given the agent's session to continue (nil for a new one),
    /// the bridge key, and whether the session is kept.
    typealias LaunchMaker = @Sendable (_ resume: String?, _ key: String, _ persistent: Bool) async throws -> AgentLaunch

    private struct Running {
        var session: AgentSession
        var key: String
        var tool: AgentCLITool
        /// Whether the agent's session already has the conversation: it continues a saved one or
        /// has been sent a turn.
        var hasConversation: Bool
        var lastTurn = Date()
        /// Turns handed out and not yet finished; a turn sent while one is being stopped waits for it.
        var activeTurns = 1
        var idleStop: Task<Void, Never>?
    }

    /// An agent started before a new chat's first message, taken by the first new chat of its tool.
    private struct Spare {
        var session: AgentSession
        var key: String
        var tool: AgentCLITool
        var expiry: Task<Void, Never>?
    }

    private var running: [UUID: Running] = [:]
    private var spare: Spare?
    private var ledgers: [UUID: AgentSessionLedger]?
    /// Sessions are handed out one at a time, so two quick turns of a chat never start two agents.
    private let handing = AgentTurnQueue()

    // MARK: - Turns

    /// The session for the next turn of `conversation`, whose earlier user messages have the
    /// fingerprints `earlier`: the running or saved session when it has seen exactly those, a new one otherwise.
    func lease(conversation: UUID, tool: AgentCLITool, earlier: [String], tools: [AIToolDefinition], makeLaunch: @escaping LaunchMaker) async throws -> Lease {
        try await handing.run {
            try await self.handOut(conversation: conversation, tool: tool, earlier: earlier, tools: tools, makeLaunch: makeLaunch)
        }
    }

    private func handOut(conversation: UUID, tool: AgentCLITool, earlier: [String], tools: [AIToolDefinition], makeLaunch: LaunchMaker) async throws -> Lease {
        var ledger = loadLedgers()[conversation]
        if let ledger, !ledger.canContinue(tool: tool.rawValue, earlierUserMessages: earlier) {
            await stop(conversation)
            setLedger(nil, for: conversation)
        }
        ledger = loadLedgers()[conversation]
        // An agent that never confirmed a session has not received the conversation yet.
        let resume = ledger.flatMap { $0.sessionID.isEmpty ? nil : $0.sessionID }
        if var current = running[conversation] {
            current.activeTurns += 1
            current.lastTurn = Date()
            current.idleStop?.cancel()
            current.idleStop = nil
            running[conversation] = current
            return Lease(session: current.session, key: current.key, isNew: !current.hasConversation)
        }
        let session: AgentSession
        let key: String
        if resume == nil, let ready = spare, ready.tool == tool {
            ready.expiry?.cancel()
            spare = nil
            session = ready.session
            key = ready.key
        } else {
            key = AgentToolBridge.newKey()
            session = Self.makeSession(try await makeLaunch(resume, key, true))
            await AgentToolBridge.shared.register(key: key, tools: tools)
        }
        running[conversation] = Running(session: session, key: key, tool: tool, hasConversation: resume != nil)
        if ledger == nil {
            // A new session receives the conversation so far with its first turn.
            setLedger(AgentSessionLedger(tool: tool.rawValue, sessionID: "", userMessages: earlier, context: nil), for: conversation)
        }
        await stopBeyondLimit()
        return Lease(session: session, key: key, isNew: resume == nil)
    }

    /// Records that a turn of `userMessage` with `context` is being handed to the session of
    /// `conversation`. Recorded before the turn runs, so a turn sent while it is being stopped
    /// still finds the session in step with the chat.
    func sending(_ lease: Lease, conversation: UUID, userMessage: String, context: String?) {
        guard running[conversation]?.session === lease.session, var ledger = loadLedgers()[conversation] else { return }
        ledger.record(userMessage: userMessage, context: context)
        setLedger(ledger, for: conversation)
        running[conversation]?.hasConversation = true
    }

    /// The session of `conversation` finished a turn: it keeps running until it has been idle a while.
    func finished(_ lease: Lease, conversation: UUID) async {
        let id = await lease.session.sessionID()
        guard var current = running[conversation], current.session === lease.session else { return }
        if let id, var ledger = loadLedgers()[conversation], ledger.sessionID != id {
            ledger.sessionID = id
            setLedger(ledger, for: conversation)
        }
        current.activeTurns = max(0, current.activeTurns - 1)
        current.lastTurn = Date()
        current.idleStop?.cancel()
        current.idleStop = nil
        if current.activeTurns == 0 {
            current.idleStop = Task {
                try? await Task.sleep(for: Self.idleLifetime)
                guard !Task.isCancelled else { return }
                await self.stopIfIdle(conversation)
            }
        }
        running[conversation] = current
    }

    /// The context the session of `conversation` still needs, or nil when it has it.
    func contextToSend(conversation: UUID, context: String) -> String? {
        guard let ledger = loadLedgers()[conversation] else { return context }
        return ledger.contextToSend(context)
    }

    /// Drops the session `lease` holds for `conversation`, so the next turn starts a new one with
    /// the conversation so far. Nothing happens when the chat has moved on to another session.
    func discard(_ lease: Lease, conversation: UUID) async {
        if let current = running[conversation] {
            guard current.session === lease.session else { return }
            await stop(conversation)
        }
        setLedger(nil, for: conversation)
    }

    /// Starts an agent for the next new chat of `tool`, so its first message does not wait for the
    /// agent to start. One agent waits at a time, and stops when no chat takes it for a while.
    func prepareSpare(tool: AgentCLITool, tools: [AIToolDefinition], model: String, effort: String, makeLaunch: @escaping LaunchMaker) async {
        let installed = try? await handing.run {
            await self.installSpare(tool: tool, tools: tools, makeLaunch: makeLaunch)
        }
        guard let session = installed ?? nil else { return }
        do {
            try await session.warmUp(model: model, effort: effort)
        } catch {
            await dropSpare(session)
        }
    }

    /// Sets up the spare agent for `tool`; nil when one is already waiting.
    private func installSpare(tool: AgentCLITool, tools: [AIToolDefinition], makeLaunch: LaunchMaker) async -> AgentSession? {
        if let ready = spare {
            guard ready.tool != tool else { return nil }
            spare = nil
            await Self.end(ready)
        }
        let key = AgentToolBridge.newKey()
        guard let launch = try? await makeLaunch(nil, key, true) else { return nil }
        let session = Self.makeSession(launch)
        await AgentToolBridge.shared.register(key: key, tools: tools)
        let expiry = Task {
            try? await Task.sleep(for: Self.spareLifetime)
            guard !Task.isCancelled else { return }
            await self.dropSpare(session)
        }
        spare = Spare(session: session, key: key, tool: tool, expiry: expiry)
        return session
    }

    private func dropSpare(_ session: AgentSession) async {
        guard let ready = spare, ready.session === session else { return }
        spare = nil
        await Self.end(ready)
    }

    private static func end(_ spare: Spare) async {
        spare.expiry?.cancel()
        await spare.session.close()
        await AgentToolBridge.shared.unregister(key: spare.key)
    }

    /// Runs a request that belongs to no chat in a session of its own, closed afterwards.
    func oneOff<T: Sendable>(
        tool: AgentCLITool,
        tools: [AIToolDefinition],
        makeLaunch: LaunchMaker,
        _ body: @Sendable (Lease) async throws -> T
    ) async throws -> T {
        let key = AgentToolBridge.newKey()
        let session = Self.makeSession(try await makeLaunch(nil, key, false))
        await AgentToolBridge.shared.register(key: key, tools: tools)
        do {
            let result = try await body(Lease(session: session, key: key, isNew: true))
            await session.close()
            await AgentToolBridge.shared.unregister(key: key)
            return result
        } catch {
            await session.close()
            await AgentToolBridge.shared.unregister(key: key)
            throw error
        }
    }

    /// Forgets a deleted chat: its agent stops and its session is no longer continued.
    func forget(conversation: UUID) async {
        await stop(conversation)
        setLedger(nil, for: conversation)
    }

    // MARK: - Running agents

    nonisolated private static func makeSession(_ launch: AgentLaunch) -> AgentSession {
        if let profile = ACPAgentProfiles.profile(for: launch.tool) {
            return ACPAgentSession(launch: launch, profile: profile)
        }
        return ClaudeCodeSession(launch: launch)
    }

    private func stop(_ conversation: UUID) async {
        guard let current = running.removeValue(forKey: conversation) else { return }
        current.idleStop?.cancel()
        await current.session.cancelTurn()
        await current.session.close()
        await AgentToolBridge.shared.unregister(key: current.key)
    }

    private func stopIfIdle(_ conversation: UUID) async {
        guard let current = running[conversation], current.activeTurns == 0,
              -current.lastTurn.timeIntervalSinceNow >= Double(Self.idleLifetime.components.seconds) - 1 else { return }
        await stop(conversation)
    }

    private func stopBeyondLimit() async {
        let idle = running.filter { $0.value.activeTurns == 0 }.sorted { $0.value.lastTurn < $1.value.lastTurn }
        let excess = running.count - Self.runningLimit
        guard excess > 0 else { return }
        for (conversation, _) in idle.prefix(excess) {
            await stop(conversation)
        }
    }

    // MARK: - Ledgers on disk

    nonisolated private static var ledgerFile: URL {
        AgentCLI.workspace.deletingLastPathComponent().appendingPathComponent("Sessions.json")
    }

    private func loadLedgers() -> [UUID: AgentSessionLedger] {
        if let ledgers { return ledgers }
        var loaded: [UUID: AgentSessionLedger] = [:]
        if let data = try? Data(contentsOf: Self.ledgerFile),
           let decoded = try? JSONDecoder().decode([String: AgentSessionLedger].self, from: data) {
            for (key, ledger) in decoded {
                if let id = UUID(uuidString: key) { loaded[id] = ledger }
            }
        }
        ledgers = loaded
        return loaded
    }

    private func setLedger(_ ledger: AgentSessionLedger?, for conversation: UUID) {
        var all = loadLedgers()
        all[conversation] = ledger
        ledgers = all
        let encoded = Dictionary(uniqueKeysWithValues: all.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        try? data.write(to: Self.ledgerFile, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.ledgerFile.path)
    }
}
