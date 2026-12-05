// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// How Deck starts each agent it speaks ACP with, so that the agent answers with Deck's tools only:
// the Antigravity CLI with its own file, command and web tools denied by a policy given at launch,
// and the Cursor CLI in a folder of its own whose configuration allows Deck's MCP server and denies
// Cursor's own tools.

import Foundation

nonisolated enum ACPAgentProfiles {
    static func profile(for tool: AgentCLITool) -> ACPAgentProfile? {
        switch tool {
        case .antigravity: return antigravity
        case .cursor: return cursor
        case .claudeCode: return nil
        }
    }

    // MARK: Antigravity

    /// Denies the agent's own file, command, web and subagent tools for this run only; any other
    /// tool is put to Deck, which allows only its own.
    static let antigravityPolicy = #"{"permissions":{"deny":["read_file(*)","write_file(*)","command(*)","read_url(*)","execute_url(*)","invoke_subagent(*)"],"allow":[],"ask":["*"]}}"#

    static let antigravity = ACPAgentProfile(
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

    static let cursor = ACPAgentProfile(
        arguments: { model in ["--sandbox", "enabled"] + (model.isEmpty ? [] : ["--model", model]) + ["acp"] },
        authMethod: "cursor_login",
        takesSystemPrompt: false,
        choosesModelInSession: false,
        prepare: { launch in try await CursorWorkspace.prepare(launch) }
    )
}

/// The folder a Cursor chat runs in: its MCP configuration names only Deck's server, its policy
/// allows that server and denies Cursor's shell, file and web tools, and its own configuration
/// folder keeps out the MCP servers and saved grants of the user's Cursor.
nonisolated enum CursorWorkspace {
    /// The folder of the Cursor chat `id`, or of a request outside any chat.
    static func folder(_ id: UUID) -> URL {
        AgentCLI.workspace.appendingPathComponent("Cursor", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Removes the folder of a chat that was deleted, or of a request that is over.
    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    static func prepare(_ launch: AgentLaunch) async throws -> (workspace: URL, environment: [String: String]) {
        let folder = launch.workspace
        let settings = folder.appendingPathComponent(".cursor", isDirectory: true)
        let configuration = folder.appendingPathComponent(".cursor-user", isDirectory: true)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)

        var servers: [String: Any] = [:]
        if let server = launch.tools?.server {
            servers[server.name] = ["command": server.command, "args": server.arguments, "env": server.environment]
        }
        let denied = ["Shell(*)", "Read(**)", "Write(**)", "WebFetch(*)"]
        let allowed = launch.tools.map { ["Mcp(\($0.server.name):*)"] } ?? []
        try write(["mcpServers": servers], to: settings.appendingPathComponent("mcp.json"))
        try write(["permissions": ["allow": allowed, "deny": denied]], to: settings.appendingPathComponent("cli.json"))

        var environment = launch.environment
        environment["CURSOR_CONFIG_DIR"] = configuration.path
        if let server = launch.tools?.server {
            // Cursor starts a workspace's MCP server only once it is approved.
            _ = await AgentCLI.run(launch.executable, ["mcp", "enable", server.name], environment: environment, directory: folder, timeout: 30)
        }
        return (folder, environment)
    }

    private static func write(_ object: [String: Any], to file: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file, options: [.atomic])
    }
}
