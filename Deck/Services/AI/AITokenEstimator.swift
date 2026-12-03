// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Lightweight token estimation for automatic context compaction.

import Foundation

nonisolated enum AITokenEstimator {
    private static let asciiCharsPerToken = 4.0
    private static let cjkCharsPerToken = 2.0
    private static let messageOverheadTokens = 6
    private static let toolCallOverheadTokens = 12

    @concurrent
    static func estimateContextTokens(for messages: [AIMessage]) async -> Int {
        estimateTokenCount(for: messages)
    }

    static func estimateTokenCount(
        for messages: [AIMessage],
        systemPrompt: String? = nil
    ) -> Int {
        var total = 0

        if let systemPrompt {
            total += estimateTokenCount(for: systemPrompt)
            total += messageOverheadTokens
        }

        for message in messages {
            total += estimateTokenCount(for: message)
        }

        return total
    }

    static func estimateTokenCount(for message: AIMessage) -> Int {
        var total = messageOverheadTokens
        total += estimateTokenCount(for: message.role.rawValue)
        total += estimateTokenCount(for: message.providerSerializedText())

        for attachment in message.content.attachments {
            total += estimateTokenCount(for: attachment.displayText)
            total += estimateTokenCount(for: attachment.fullContent)
            total += estimateTokenCount(for: attachment.ocrText ?? "")
        }

        if let toolCalls = message.content.toolCalls, !toolCalls.isEmpty {
            total += toolCallOverheadTokens * toolCalls.count
            total += estimateTokenCount(for: serializedToolCalls(toolCalls))
        }

        if let toolCallID = message.content.toolCallId {
            total += estimateTokenCount(for: toolCallID)
        }

        return total
    }

    static func estimateTokenCount(for text: String) -> Int {
        let scalars = text.unicodeScalars
        let whitespace = CharacterSet.whitespacesAndNewlines
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end, whitespace.contains(scalars[start]) {
            scalars.formIndex(after: &start)
        }
        while end > start {
            let previous = scalars.index(before: end)
            guard whitespace.contains(scalars[previous]) else { break }
            end = previous
        }
        guard start < end else { return 0 }

        var estimatedTokens = 0.0
        for scalar in scalars[start..<end] {
            switch scalar.value {
            case 0x09...0x0D, 0x20:
                estimatedTokens += 0.15
            case 0..<0x80:
                estimatedTokens += 1.0 / asciiCharsPerToken
            default:
                if scalar.properties.isWhitespace {
                    estimatedTokens += 0.15
                } else if isCJK(scalar) {
                    estimatedTokens += 1.0 / cjkCharsPerToken
                } else {
                    estimatedTokens += 1.0 / asciiCharsPerToken
                }
            }
        }

        return max(1, Int(estimatedTokens.rounded(.up)))
    }

    private static func serializedToolCalls(_ toolCalls: [AIToolCall]) -> String {
        let payload: [[String: Any]] = toolCalls.map { call in
            var object: [String: Any] = [
                "id": call.id,
                "tool": call.tool,
                "parameters": call.parameters.mapValues(\.foundationObject)
            ]
            if let result = call.result {
                object["result"] = result.foundationObject
            }
            if let approved = call.approved {
                object["approved"] = approved
            }
            return object
        }

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return toolCalls.map(\.tool).joined(separator: "\n")
        }

        return json
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x2FDF,
             0x3040...0x30FF,
             0x31F0...0x31FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xAC00...0xD7AF,
             0xF900...0xFAFF,
             0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }
}
