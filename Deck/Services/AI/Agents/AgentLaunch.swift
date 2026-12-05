// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// What starts a command-line agent's process for a session: the tool, its folder and environment,
// Deck's instructions and tools, the model, and the agent's session to continue.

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
