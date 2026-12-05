// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Claude Code's stream-json protocol, both ways: the lines Deck writes to a running Claude Code
// (user turns and control requests) and the lines it reads back, turned into agent events.

import Foundation

nonisolated enum ClaudeCodeInput {
    /// One user turn.
    static func user(_ text: String) -> Data {
        AgentJSONLine.encode([
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
            "parent_tool_use_id": NSNull()
        ])
    }

    /// Stops the turn in progress; Claude Code ends it with an error result and waits for the next.
    static func interrupt(requestID: String) -> Data {
        control(requestID: requestID, ["subtype": "interrupt"])
    }

    /// Answers the following turns with `model`.
    static func setModel(_ model: String, requestID: String) -> Data {
        control(requestID: requestID, ["subtype": "set_model", "model": model])
    }

    private static func control(requestID: String, _ request: [String: Any]) -> Data {
        AgentJSONLine.encode(["type": "control_request", "request_id": requestID, "request": request])
    }
}

nonisolated enum ClaudeCodeOutput: Equatable, Sendable {
    case event(AgentEvent)
    /// A turn began on `sessionID`; MCP servers that failed to connect are named.
    case ready(sessionID: String, model: String?, failedServers: [String])
    /// The answer to a control request; `error` is nil when it succeeded.
    case controlResponse(requestID: String, error: String?)
}

/// Reads Claude Code's output, one line at a time.
nonisolated struct ClaudeCodeOutputReader: Sendable {
    /// Messages whose text already arrived in parts, so their whole copy is not shown twice.
    private var streamedMessages = Set<String>()
    private var currentMessage: String?
    private var startedTools = Set<String>()

    mutating func read(_ line: Data, at now: Date = Date()) -> [ClaudeCodeOutput] {
        guard let object = AgentJSONLine.decode(line) else { return [] }
        switch object["type"] as? String {
        case "system":
            guard object["subtype"] as? String == "init", let session = object["session_id"] as? String else { return [] }
            let servers = object["mcp_servers"] as? [[String: Any]] ?? []
            let failed = servers.compactMap { server -> String? in
                let status = server["status"] as? String ?? ""
                return status == "connected" ? nil : server["name"] as? String
            }
            return [.ready(sessionID: session, model: object["model"] as? String, failedServers: failed)]
        case "stream_event":
            return streamEvent(object["event"] as? [String: Any] ?? [:])
        case "assistant":
            return assistantMessage(object["message"] as? [String: Any] ?? [:])
        case "result":
            streamedMessages.removeAll()
            startedTools.removeAll()
            currentMessage = nil
            return [.event(.turnEnded(Self.turnEnd(object)))]
        case "control_response":
            guard let response = object["response"] as? [String: Any],
                  let requestID = response["request_id"] as? String else { return [] }
            if response["subtype"] as? String == "success" {
                return [.controlResponse(requestID: requestID, error: nil)]
            }
            return [.controlResponse(requestID: requestID, error: response["error"] as? String ?? "error")]
        case "rate_limit_event":
            guard let usage = AIPlanUsageReader.claudeRateLimits(object, readAt: now) else { return [] }
            return [.event(.planUsage(usage))]
        default:
            return []
        }
    }

    private mutating func streamEvent(_ event: [String: Any]) -> [ClaudeCodeOutput] {
        switch event["type"] as? String {
        case "message_start":
            currentMessage = (event["message"] as? [String: Any])?["id"] as? String
            return []
        case "content_block_start":
            guard let block = event["content_block"] as? [String: Any] else { return [] }
            return toolStarted(block)
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String, !text.isEmpty else { return [] }
            if let currentMessage { streamedMessages.insert(currentMessage) }
            return [.event(.text(text))]
        default:
            return []
        }
    }

    private mutating func assistantMessage(_ message: [String: Any]) -> [ClaudeCodeOutput] {
        let blocks = message["content"] as? [[String: Any]] ?? []
        let streamed = (message["id"] as? String).map(streamedMessages.contains) ?? false
        var output: [ClaudeCodeOutput] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text" where !streamed:
                if let text = block["text"] as? String, !text.isEmpty { output.append(.event(.text(text))) }
            case "tool_use":
                output += toolStarted(block)
            default:
                break
            }
        }
        return output
    }

    private mutating func toolStarted(_ block: [String: Any]) -> [ClaudeCodeOutput] {
        guard block["type"] as? String == "tool_use", let id = block["id"] as? String,
              let name = block["name"] as? String, startedTools.insert(id).inserted else { return [] }
        return [.event(.toolStarted(id: id, name: name))]
    }

    private static func turnEnd(_ result: [String: Any]) -> AgentTurnEnd {
        let subtype = result["subtype"] as? String ?? "success"
        if subtype == "success", result["is_error"] as? Bool != true { return .completed }
        let errors = (result["errors"] as? [Any] ?? []).compactMap { entry -> String? in
            (entry as? String) ?? (entry as? [String: Any])?["message"] as? String
        }
        let candidates: [String?] = [result["result"] as? String, errors.joined(separator: "\n"), subtype]
        let message = candidates.lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return .failed(message ?? subtype)
    }
}
