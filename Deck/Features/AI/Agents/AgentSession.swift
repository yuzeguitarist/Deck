// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// A chat held by a command-line agent in a running process: what every session does, what one
// turn asks of it, and how long Deck waits on it. Claude Code and the agents spoken to over ACP
// each implement it.

nonisolated protocol AgentSession: AnyObject, Sendable {
    nonisolated var tool: AgentCLITool { get }

    /// Starts the agent when it is not running, then runs one turn. `onEvent` gets the turn's
    /// events in order; the turn's end is returned.
    func run(_ request: AgentTurnRequest, onEvent: @escaping @Sendable (AgentEvent) -> Void) async throws -> AgentTurnEnd

    /// Starts the agent and gets its session ready, so the first turn does not wait for it.
    func warmUp(model: String, effort: String) async throws

    /// Asks the agent to stop the turn it is on; a running turn then ends as cancelled.
    func cancelTurn() async

    /// Ends the agent's process. A persistent session stays with the agent, to continue later.
    func close() async

    /// The agent's id for the session, once it has one.
    func sessionID() async -> String?

    var isRunning: Bool { get async }
}

/// One turn of a session.
nonisolated struct AgentTurnRequest: Sendable {
    var text: String
    var pictures: [AgentPicture] = []
    /// As the tool names it; empty for its default.
    var model: String
    var effort: String
}

/// How long Deck waits on an agent.
nonisolated enum AgentTimeouts {
    /// For any sign of life after the agent is given a turn.
    static let firstResponse: Duration = .seconds(120)
    /// For the agent to start and open a session.
    static let handshake: Duration = .seconds(60)
    /// For the answer to a control request, such as a change of model.
    static let control: Duration = .seconds(15)
    /// How long a cancelled turn may take to end before its agent is stopped.
    static let cancel: Duration = .seconds(5)
}
