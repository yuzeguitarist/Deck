// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The Agent Client Protocol (JSON-RPC 2.0, one message per line over stdio) as Deck speaks it to
// the Cursor and Antigravity command-line agents: the requests Deck sends, the session updates it
// reads into agent events, and its answer when an agent asks before running a tool.

import Foundation

/// An MCP server an agent starts for a session, speaking over its standard input and output.
nonisolated struct ACPServer: Equatable, Sendable {
    var name: String
    var command: String
    var arguments: [String]
    var environment: [String: String]
}

nonisolated struct ACPError: Error, Equatable, Sendable {
    var code: Int
    var message: String

    /// The agent wants its user signed in.
    var needsSignIn: Bool { code == -32000 }
}

/// The id of a request the agent sent, echoed back as it came.
nonisolated enum ACPRequestID: Hashable, Sendable {
    case number(Int)
    case string(String)

    var json: Any {
        switch self {
        case .number(let value): return value
        case .string(let value): return value
        }
    }
}

/// A message from the agent.
nonisolated enum ACPIncoming {
    case response(id: Int, result: [String: Any], error: ACPError?)
    case request(id: ACPRequestID, method: String, params: [String: Any])
    case notification(method: String, params: [String: Any])
}

nonisolated enum ACP {
    static let protocolVersion = 1

    // MARK: Writing

    static func request(id: Int, method: String, params: [String: Any]) -> Data {
        AgentJSONLine.encode(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    static func notification(method: String, params: [String: Any]) -> Data {
        AgentJSONLine.encode(["jsonrpc": "2.0", "method": method, "params": params])
    }

    static func reply(to id: ACPRequestID, result: [String: Any]) -> Data {
        AgentJSONLine.encode(["jsonrpc": "2.0", "id": id.json, "result": result])
    }

    static func reply(to id: ACPRequestID, errorCode: Int, message: String) -> Data {
        AgentJSONLine.encode(["jsonrpc": "2.0", "id": id.json, "error": ["code": errorCode, "message": message]])
    }

    /// Deck reads and writes no files and runs no terminals for the agent.
    static func initializeParams(clientVersion: String) -> [String: Any] {
        [
            "protocolVersion": protocolVersion,
            "clientInfo": ["name": "deck", "version": clientVersion],
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false]
        ]
    }

    /// `systemPrompt` goes where Antigravity takes text added to its system prompt; agents that take
    /// none ignore it.
    static func newSessionParams(cwd: String, servers: [ACPServer], systemPrompt: String?) -> [String: Any] {
        var params: [String: Any] = ["cwd": cwd, "mcpServers": servers.map(serverParams)]
        if let systemPrompt {
            params["_meta"] = ["antigravity": ["systemPrompt": ["append": systemPrompt]]]
        }
        return params
    }

    static func loadSessionParams(sessionID: String, cwd: String, servers: [ACPServer]) -> [String: Any] {
        ["sessionId": sessionID, "cwd": cwd, "mcpServers": servers.map(serverParams)]
    }

    static func promptParams(sessionID: String, text: String, pictures: [AgentPicture] = []) -> [String: Any] {
        let blocks = pictures.map { ["type": "image", "mimeType": $0.type, "data": $0.base64] }
        return ["sessionId": sessionID, "prompt": [["type": "text", "text": text]] + blocks]
    }

    /// Whether an agent takes pictures, from its answer to `initialize`.
    static func takesPictures(_ result: [String: Any]) -> Bool {
        let prompt = (result["agentCapabilities"] as? [String: Any])?["promptCapabilities"] as? [String: Any]
        return prompt?["image"] as? Bool ?? false
    }

    static func sessionParams(sessionID: String) -> [String: Any] {
        ["sessionId": sessionID]
    }

    static func setModelParams(sessionID: String, modelID: String) -> [String: Any] {
        ["sessionId": sessionID, "modelId": modelID]
    }

    private static func serverParams(_ server: ACPServer) -> [String: Any] {
        [
            "name": server.name,
            "command": server.command,
            "args": server.arguments,
            "env": server.environment.sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] }
        ]
    }

    // MARK: Reading

    static func parse(_ line: Data) -> ACPIncoming? {
        guard let object = AgentJSONLine.decode(line) else { return nil }
        let method = object["method"] as? String
        let params = object["params"] as? [String: Any] ?? [:]
        if let method {
            guard let rawID = object["id"], !(rawID is NSNull) else { return .notification(method: method, params: params) }
            if let text = rawID as? String { return .request(id: .string(text), method: method, params: params) }
            guard let number = rawID as? NSNumber else { return nil }
            return .request(id: .number(number.intValue), method: method, params: params)
        }
        guard let id = (object["id"] as? NSNumber)?.intValue else { return nil }
        let error = (object["error"] as? [String: Any]).map { error in
            ACPError(code: (error["code"] as? NSNumber)?.intValue ?? 0, message: errorMessage(error))
        }
        return .response(id: id, result: object["result"] as? [String: Any] ?? [:], error: error)
    }

    /// What a `session/update` notification says, when it is something Deck shows.
    static func event(fromUpdate params: [String: Any]) -> AgentEvent? {
        guard let update = params["update"] as? [String: Any] else { return nil }
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            guard let content = update["content"] as? [String: Any], content["type"] as? String == "text",
                  let text = content["text"] as? String, !text.isEmpty else { return nil }
            return .text(text)
        case "tool_call":
            guard let id = update["toolCallId"] as? String else { return nil }
            return .toolStarted(id: id, name: update["name"] as? String ?? update["title"] as? String ?? "")
        case "usage_update":
            guard let used = (update["used"] as? NSNumber)?.intValue,
                  let size = (update["size"] as? NSNumber)?.intValue, size > 0 else { return nil }
            return .contextUsage(used: used, size: size)
        default:
            return nil
        }
    }

    /// How a turn ended, from the answer to `session/prompt`.
    static func turnEnd(fromPromptResult result: [String: Any]) -> AgentTurnEnd {
        switch result["stopReason"] as? String ?? "end_turn" {
        case "end_turn": return .completed
        case "cancelled": return .cancelled
        case let reason: return .failed(reason)
        }
    }

    /// The answer to `session/request_permission`: the agent's own option to allow once when
    /// `allow`, otherwise its option to reject once.
    static func permissionResult(_ params: [String: Any], allow: Bool) -> [String: Any] {
        let options = params["options"] as? [[String: Any]] ?? []
        let kind = allow ? "allow_once" : "reject_once"
        let fallback = allow ? "allow" : "reject"
        let option = options.first { $0["kind"] as? String == kind }
            ?? options.first { ($0["kind"] as? String)?.hasPrefix(fallback) == true }
        guard let optionID = option?["optionId"] as? String else {
            return ["outcome": ["outcome": "cancelled"]]
        }
        return ["outcome": ["outcome": "selected", "optionId": optionID]]
    }

    /// Whether the tool call an agent asks about is one of `tools` of the MCP server `server`,
    /// told by the call's exact name alone: its title and arguments come from the model.
    static func asksForTool(_ params: [String: Any], server: String, tools: Set<String>) -> Bool {
        guard let name = (params["toolCall"] as? [String: Any])?["name"] as? String else { return false }
        for prefix in ["mcp_\(server)_", "mcp__\(server)__"] where name.hasPrefix(prefix) {
            return tools.contains(String(name.dropFirst(prefix.count)))
        }
        return false
    }

    private static func errorMessage(_ error: [String: Any]) -> String {
        if let data = error["data"] as? [String: Any], let message = data["message"] as? String, !message.isEmpty {
            return message
        }
        return error["message"] as? String ?? ""
    }
}
