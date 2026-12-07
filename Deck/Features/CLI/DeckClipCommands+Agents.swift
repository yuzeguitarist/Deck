// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension DeckClipCommands {
    /// Calls from the MCP server an AI chat's agent started, to list and run Deck's tools for that chat.
    static let agents: [String: Command] = [
        "ai.agent.tools": { request in
            let key = try request.requiredString("session")
            guard let tools = await AgentToolBridge.shared.tools(key: key, peer: request.connection.peer.pid) else {
                throw DeckClipRefusal(code: "UNKNOWN_SESSION", message: "This Deck chat has ended.")
            }
            return ["tools": tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema.foundationObject] }]
        },
        "ai.agent.call": { request in
            let result = await AgentToolBridge.shared.call(
                key: try request.requiredString("session"),
                name: try request.requiredString("name"),
                arguments: request["arguments"]?.objectValue ?? [:],
                peer: request.connection.peer.pid
            )
            return ["text": result.text, "isError": result.isError]
        }
    ]
}
