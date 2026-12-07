// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
