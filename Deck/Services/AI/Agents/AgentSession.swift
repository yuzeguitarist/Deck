// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// A chat held by a command-line agent in a running process: what starts it, what one turn asks of
// it, and the errors it reports. Claude Code and the agents spoken to over ACP each implement it.

import Foundation

/// Deck's tools for one session: the MCP server the agent starts to reach them, the key that names
/// the session to Deck, and the tools' names.
nonisolated struct AgentToolAccess: Sendable {
    var server: ACPServer
    var key: String
    var names: Set<String>
}

/// What starts an agent's process for a session. Fixed for the life of the process.
nonisolated struct AgentLaunch: Sendable {
    var tool: AgentCLITool
    var executable: URL
    var environment: [String: String]
    /// The folder the agent runs in, empty of project files.
    var workspace: URL
    /// Deck's tools; nil when the session has none.
    var tools: AgentToolAccess?
    /// Deck's standing instructions, given as the system prompt where the agent takes one.
    var instructions: String
    var model: String
    var effort: String
    /// The agent's id of a session to continue; nil starts a new one.
    var resume: String?
    /// False for one-off requests, whose session is never continued.
    var persistent: Bool
}

/// One turn of a session.
nonisolated struct AgentTurnRequest: Sendable {
    var text: String
    /// As the tool names it; empty for its default.
    var model: String
    var effort: String
}

nonisolated enum AgentSessionError: LocalizedError, Equatable {
    /// The session to continue is gone; a new one has to take the conversation from the start.
    case cannotResume
    case signedOut(AgentCLITool)
    case couldNotStart(AgentCLITool, String)
    case notResponding(AgentCLITool)
    /// The agent's process ended during the turn.
    case exited(AgentCLITool, String)

    var errorDescription: String? {
        switch self {
        case .cannotResume:
            return NSLocalizedString("无法继续这段对话。", comment: "AI agent: the saved session cannot be continued")
        case .signedOut(let tool):
            return String(
                format: NSLocalizedString("%@ 还没有登录。请在 AI 设置里登录后再试。", comment: "AI agent: the command-line tool is signed out"),
                tool.displayName
            )
        case .couldNotStart(let tool, let detail):
            let message = String(format: NSLocalizedString("%@ 没能启动。", comment: "AI agent: the command-line tool failed to start"), tool.displayName)
            return detail.isEmpty ? message : message + "\n" + detail
        case .notResponding(let tool):
            return String(format: NSLocalizedString("%@ 没有回应。", comment: "AI agent: the command-line tool stopped answering"), tool.displayName)
        case .exited(let tool, let detail):
            let message = String(format: NSLocalizedString("%@ 意外退出了。", comment: "AI agent: the command-line tool exited during a reply"), tool.displayName)
            return detail.isEmpty ? message : message + "\n" + detail
        }
    }

    /// The last lines of an agent's error output, for a message.
    static func detail(_ errorOutput: String) -> String {
        let lines = errorOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: "\n")
    }
}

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

/// Lets one turn of a session run at a time: a turn sent while the one before it is still being
/// stopped waits for it to end.
actor AgentTurnQueue {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ turn: @Sendable () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer { leave() }
        try Task.checkCancellation()
        return try await turn()
    }

    private func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// How long an agent may take to show any sign of life after it is given a turn.
nonisolated enum AgentTimeouts {
    static let firstResponse: Duration = .seconds(120)
    static let handshake: Duration = .seconds(60)
    static let control: Duration = .seconds(15)
    /// How long a cancelled turn may take to end before its agent is stopped.
    static let cancel: Duration = .seconds(5)
}
