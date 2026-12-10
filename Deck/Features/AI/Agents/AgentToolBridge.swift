// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Deck's side of the MCP server that a command-line agent starts to reach Deck's tools. The bundled
// deckclip runs that server and passes each call on over Deck's local socket; here the call is
// matched to its chat by the session key deckclip was started with, and run within the turn that
// chat is answering, with the turn's approvals.

import Foundation

nonisolated struct AgentToolDescriptor: Sendable {
    var name: String
    var description: String
    var inputSchema: AIJSONValue
}

nonisolated struct AgentToolResult: Sendable {
    var text: String
    var isError: Bool
}

actor AgentToolBridge {
    static let shared = AgentToolBridge()

    /// The name agents know Deck's MCP server by; their names for Deck's tools start with it.
    nonisolated static let serverName = "deck"

    private struct Turn {
        let id = UUID()
        var context: AIToolExecutionContext?
        var onToolCall: @Sendable (AIToolCall) -> Void
        /// Tools that change something run one at a time; reading tools run side by side.
        var serial = AgentTurnQueue()
        /// The calls that are being run.
        var calls: [UUID: Task<AIToolExecutionResult?, Never>] = [:]
    }

    private struct Session {
        var tools: [AIToolDefinition]
        var turn: Turn?
    }

    private var sessions: [String: Session] = [:]

    /// Deck's tools for the session `key`: the MCP server its agent starts, run by deckclip; nil
    /// when this copy of Deck has no deckclip.
    nonisolated static func access(key: String, tools: [AIToolDefinition]) -> AgentToolAccess? {
        guard let command = deckclipPath else { return nil }
        let server = ACPServer(
            name: serverName,
            command: command,
            arguments: ["mcp", "agent"],
            environment: [
                "DECKCLIP_AGENT_SESSION": key,
                "DECKCLIP_SOCKET": DeckClipSocketService.socketPath,
                "DECKCLIP_TOKEN": DeckClipAuth.tokenFileURL.path
            ]
        )
        return AgentToolAccess(server: server, key: key, names: Set(tools.map(\.name)))
    }

    nonisolated private static var deckclipPath: String? {
        if let bundled = Bundle.main.path(forResource: "deckclip", ofType: nil) { return bundled }
        #if DEBUG
        // Development builds carry no deckclip; one built from this repository can be named here.
        if let path = ProcessInfo.processInfo.environment["DECK_DECKCLIP"], FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        #endif
        return nil
    }

    /// Whether agents can reach Deck's tools from this copy of Deck.
    nonisolated static var isAvailable: Bool { deckclipPath != nil }

    /// A random key that names one agent session to the bridge.
    nonisolated static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return UUID().uuidString + UUID().uuidString
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    func register(key: String, tools: [AIToolDefinition]) async {
        let first = sessions.isEmpty
        sessions[key] = Session(tools: tools)
        if first { await Self.socketNeeded(true) }
    }

    func unregister(key: String) async {
        guard sessions.removeValue(forKey: key) != nil, sessions.isEmpty else { return }
        await Self.socketNeeded(false)
    }

    func beginTurn(key: String, context: AIToolExecutionContext?, onToolCall: @escaping @Sendable (AIToolCall) -> Void) {
        endTurn(key: key)
        sessions[key]?.turn = Turn(context: context, onToolCall: onToolCall)
    }

    /// Cancels the tool calls that are still running when the turn ends.
    func endTurn(key: String) {
        sessions[key]?.turn?.calls.values.forEach { $0.cancel() }
        sessions[key]?.turn = nil
    }

    /// The tools of session `key`, as MCP lists them, for the process `peer`; nil when Deck does not
    /// know the key or the process does not run under that session's agent.
    func tools(key: String, peer: pid_t) -> [AgentToolDescriptor]? {
        guard AgentProcess.serves(key: key, pid: peer) else { return nil }
        return sessions[key]?.tools.map { definition in
            let payload = definition.openAIToolPayload()
            let parameters = (payload["function"] as? [String: Any])?["parameters"] ?? payload["parameters"] ?? ["type": "object"]
            return AgentToolDescriptor(name: definition.name, description: definition.description, inputSchema: .from(any: parameters))
        }
    }

    /// Runs `name` for session `key` within the turn it is answering. Only a process that runs
    /// under that session's agent, its MCP server, may call.
    func call(key: String, name: String, arguments: [String: AIJSONValue], peer: pid_t) async -> AgentToolResult {
        guard let session = sessions[key], AgentProcess.serves(key: key, pid: peer) else {
            return AgentToolResult(text: "This Deck chat has ended.", isError: true)
        }
        guard session.tools.contains(where: { $0.name == name }) else {
            return AgentToolResult(text: "Deck has no tool named \(name).", isError: true)
        }
        guard let turn = session.turn else {
            return AgentToolResult(text: "Deck is not answering in this chat now; the tool did not run.", isError: true)
        }
        let turnID = turn.id
        let call = AIToolCall(tool: name, parameters: arguments)
        let context = turn.context
        let execute: @Sendable () async -> AIToolExecutionResult = {
            await AIToolService.shared.withExecutionContext(context) {
                await AIToolService.shared.execute(call)
            }
        }
        let isReading = await AIToolService.shared.runsConcurrently(name)
        // Verify the exact same turn is still active across the suspension point so a call from
        // a prior turn can never attach to or pollute a subsequent turn (CLI-08).
        guard sessions[key]?.turn?.id == turnID else {
            return AgentToolResult(text: "The tool was cancelled.", isError: true)
        }
        let task = Task { isReading ? await execute() : try? await turn.serial.run(execute) }
        let id = UUID()
        sessions[key]?.turn?.calls[id] = task
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if sessions[key]?.turn?.id == turnID {
            sessions[key]?.turn?.calls[id] = nil
        }
        guard sessions[key]?.turn?.id == turnID,
              let execution = result, !task.isCancelled else {
            return AgentToolResult(text: "The tool was cancelled.", isError: true)
        }
        turn.onToolCall(execution.toolCall)
        return AgentToolResult(text: execution.modelText, isError: execution.failed)
    }

    @MainActor
    private static func socketNeeded(_ needed: Bool) {
        DeckClipSocketService.shared.setNeededByAgents(needed)
    }
}
