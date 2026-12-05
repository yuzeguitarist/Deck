// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// What the command-line agents that carry an AI plan (Claude Code, Cursor CLI, Antigravity CLI)
// report during a turn, in one vocabulary for all of them.

import Foundation

nonisolated enum AgentEvent: Equatable, Sendable {
    /// Answer text as it arrives.
    case text(String)
    /// The agent started one of its tools; `name` is as the agent reports it.
    case toolStarted(id: String, name: String)
    /// The plan's allowance, when the agent reports it while it works.
    case planUsage(AIPlanUsage)
    /// How much of the context window the conversation fills.
    case contextUsage(used: Int, size: Int)
    /// The turn is over.
    case turnEnded(AgentTurnEnd)
}

nonisolated enum AgentTurnEnd: Equatable, Sendable {
    case completed
    /// Stopped because Deck asked the agent to stop.
    case cancelled
    /// Ended with an error worth showing as it is.
    case failed(String)
}
