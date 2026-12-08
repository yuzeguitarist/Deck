// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Part of a chat as text, for a model that is to summarize it. Text, because services refuse tool
/// calls in a request that offers no tools.
nonisolated enum AIChatTranscript {
    private static let longestMessage = 6_000
    private static let longestResult = 1_200

    /// The messages as text in pieces of at most `limit` tokens each.
    static func pieces(of messages: ArraySlice<AIMessage>, limit: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        var size = 0
        for entry in messages.flatMap(entries) {
            let tokens = AITokenEstimator.estimateTokenCount(for: entry)
            if size + tokens > limit, !current.isEmpty {
                pieces.append(current)
                (current, size) = ("", 0)
            }
            current += entry + "\n\n"
            size += tokens
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static func entries(of message: AIMessage) -> [String] {
        switch message.role {
        case .system: return []
        case .user: return [entry("Person", shortened(message.serializedTextForProvider(), to: longestMessage))]
        case .tool: return [entry("Result", shortened(message.content.text, to: longestResult))]
        case .assistant:
            let calls = (message.content.toolCalls ?? []).map { call in
                let parameters = AIToolExecutionResult(toolCall: AIToolCall(tool: call.tool, parameters: [:], result: .object(call.parameters)), outputText: "")
                return entry("Assistant used \(call.tool)", shortened(parameters.modelText, to: longestResult))
            }
            let text = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return calls + (text.isEmpty ? [] : [entry("Assistant", shortened(text, to: longestMessage))])
        }
    }

    private static func entry(_ who: String, _ text: String) -> String {
        "[\(who)]\n\(text)"
    }

    /// The beginning and the end of a long text, where what it is about usually stands.
    static func shortened(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return "\(text.prefix(limit * 3 / 4))\n[… \(text.count - limit) characters left out …]\n\(text.suffix(limit / 4))"
    }
}
