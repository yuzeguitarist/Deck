// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated extension AITokenEstimator {
    private static let messageOverhead = 6
    private static let toolCallOverhead = 12

    @concurrent
    static func estimateContextTokens(for messages: [AIMessage], tools: [AIToolDefinition] = []) async -> Int {
        estimateTokenCount(for: messages) + estimateTokenCount(for: tools)
    }

    static func estimateTokenCount(for messages: [AIMessage]) -> Int {
        messages.reduce(0) { $0 + estimateTokenCount(for: $1) }
    }

    /// What a message takes as it is sent: a person's message with what is attached, a tool call
    /// with its parameters. What the tool returned is a message of its own.
    static func estimateTokenCount(for message: AIMessage) -> Int {
        var total = messageOverhead + estimateTokenCount(for: message.providerSerializedText())
        total += message.content.attachments.compactMap(\.picture).reduce(0) { $0 + $1.tokens }
        for call in message.content.toolCalls ?? [] {
            total += toolCallOverhead + estimateTokenCount(for: call.tool) + estimateTokenCount(for: json(call.parameters.mapValues(\.foundationObject)))
        }
        return total
    }

    static func estimateTokenCount(for tools: [AIToolDefinition]) -> Int {
        tools.reduce(0) { $0 + estimateTokenCount(for: json($1.anthropicToolPayload())) }
    }

    private static func json(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
