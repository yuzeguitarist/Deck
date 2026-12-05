// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The agents Deck speaks ACP with, and how each is started so that it answers with Deck's tools
// only: the Antigravity CLI with its own file, command and web tools denied by a policy given at
// launch, and the Cursor CLI in a folder of its own (see CursorWorkspace).

import Foundation

/// What differs between the agents Deck speaks ACP with.
nonisolated struct ACPAgent: Sendable {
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

nonisolated extension ACPAgent {
    /// The agent for `tool`, when Deck speaks ACP with it.
    init?(tool: AgentCLITool) {
        switch tool {
        case .antigravity: self = .antigravity
        case .cursor: self = .cursor
        case .claudeCode: return nil
        }
    }

    // MARK: Antigravity

    /// Denies the agent's own file, command, web and subagent tools for this run only; any other
    /// tool is put to Deck, which allows only its own.
    static let antigravityPolicy = #"{"permissions":{"deny":["read_file(*)","write_file(*)","command(*)","read_url(*)","execute_url(*)","invoke_subagent(*)"],"allow":[],"ask":["*"]}}"#

    static let antigravity = ACPAgent(
        arguments: { _ in ["--settings", antigravityPolicy, "acp"] },
        authMethod: nil,
        takesSystemPrompt: true,
        choosesModelInSession: true,
        prepare: { launch in
            var environment = launch.environment
            environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
            return (launch.workspace, environment)
        }
    )

    // MARK: Cursor

    static let cursor = ACPAgent(
        arguments: { model in ["--sandbox", "enabled"] + (model.isEmpty ? [] : ["--model", model]) + ["acp"] },
        authMethod: "cursor_login",
        takesSystemPrompt: false,
        choosesModelInSession: false,
        prepare: { launch in try await CursorWorkspace.prepare(launch) }
    )
}
