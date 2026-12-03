// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Automatic context compaction for long AI conversations.

import Foundation

struct CompactResult: Sendable {
    let boundary: CompactBoundary
    let outboundMessages: [AIMessage]
}

enum AICompactError: LocalizedError {
    case invalidCompactionResponse

    var errorDescription: String? {
        switch self {
        case .invalidCompactionResponse:
            return NSLocalizedString("压缩摘要返回为空或格式无效。", comment: "AI compact error: invalid compaction response")
        }
    }
}

final class AICompactService {
    static let shared = AICompactService()

    private let recentUserTurnCount = 2
    private let summaryOutputReserveTokens = 20_000
    private let autoCompactBufferTokens = 13_000
    private let maxToolHistoryLines = 8

    private init() {}

    func shouldCompact(estimatedTokens: Int, provider: AIProviderProtocol) -> Bool {
        estimatedTokens >= autoCompactThreshold(for: provider)
    }

    func autoCompactThreshold(for provider: AIProviderProtocol) -> Int {
        let effectiveWindow = max(1, provider.contextWindowSize - summaryOutputReserveTokens)
        return max(1, effectiveWindow - autoCompactBufferTokens)
    }

    func buildOutboundMessages(
        for conversation: AIConversation,
        systemPrompt: String
    ) -> [AIMessage] {
        var messages: [AIMessage] = [.system(systemPrompt)]

        if let boundary = conversation.latestCompactBoundary {
            messages.append(.user(text: wrappedSummaryText(for: boundary.summary)))
            if let toolHistorySummary = boundary.toolHistorySummary,
               !toolHistorySummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.append(.user(text: toolHistorySummary))
            }

            let preservedMessages = conversation.messages.dropFirst(boundary.summarizedMessageCount)
            messages.append(contentsOf: preservedMessages)
            return messages
        }

        messages.append(contentsOf: conversation.messages)
        return messages
    }

    func estimatedTokenCount(
        for conversation: AIConversation,
        systemPrompt: String
    ) -> Int {
        AITokenEstimator.estimateTokenCount(for: buildOutboundMessages(for: conversation, systemPrompt: systemPrompt))
    }

    func compactConversation(
        _ conversation: AIConversation,
        systemPrompt: String,
        provider: AIProviderProtocol
    ) async throws -> CompactResult? {
        let existingBoundary = conversation.latestCompactBoundary
        let currentSummarizedCount = existingBoundary?.summarizedMessageCount ?? 0

        guard let summarizedMessageCount = nextSummarizedMessageCount(
            in: conversation.messages,
            currentSummarizedCount: currentSummarizedCount
        ) else {
            return nil
        }

        let preCompactMessages = buildOutboundMessages(for: conversation, systemPrompt: systemPrompt)
        let preCompactTokenEstimate = AITokenEstimator.estimateTokenCount(for: preCompactMessages)

        let compactionMessages = buildCompactionMessages(
            from: conversation,
            summarizedMessageCount: summarizedMessageCount
        )
        let rawSummary = try await requestSummary(
            using: provider,
            messages: compactionMessages,
            codexSessionID: conversation.id
        )
        let formattedSummary = extractFormattedSummary(from: rawSummary)
        guard !formattedSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AICompactError.invalidCompactionResponse
        }

        let toolHistorySummary = buildToolHistorySummary(
            from: conversation.messages.prefix(summarizedMessageCount)
        )

        let boundary = CompactBoundary(
            messageIndex: max(0, conversation.messages.count - 1),
            summarizedMessageCount: summarizedMessageCount,
            compressedCount: summarizedMessageCount - currentSummarizedCount,
            summary: formattedSummary,
            toolHistorySummary: toolHistorySummary,
            preTokenEstimate: preCompactTokenEstimate,
            postTokenEstimate: 0
        )

        var updatedConversation = conversation
        updatedConversation.appendCompactBoundary(boundary)
        let outboundMessages = buildOutboundMessages(for: updatedConversation, systemPrompt: systemPrompt)
        let postCompactTokenEstimate = AITokenEstimator.estimateTokenCount(for: outboundMessages)

        var finalizedBoundary = boundary
        finalizedBoundary.postTokenEstimate = postCompactTokenEstimate
        updatedConversation.compactBoundaries.removeAll { $0.id == boundary.id }
        updatedConversation.appendCompactBoundary(finalizedBoundary)

        return CompactResult(
            boundary: finalizedBoundary,
            outboundMessages: buildOutboundMessages(for: updatedConversation, systemPrompt: systemPrompt)
        )
    }

    private func buildCompactionMessages(
        from conversation: AIConversation,
        summarizedMessageCount: Int
    ) -> [AIMessage] {
        var messages: [AIMessage] = [
            .system(Self.compactionSystemPrompt)
        ]

        if let existingBoundary = conversation.latestCompactBoundary {
            messages.append(.user(text: wrappedSummaryText(for: existingBoundary.summary)))
            if let toolHistorySummary = existingBoundary.toolHistorySummary,
               !toolHistorySummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.append(.user(text: toolHistorySummary))
            }
        }

        let currentSummarizedCount = conversation.latestCompactBoundary?.summarizedMessageCount ?? 0
        if summarizedMessageCount > currentSummarizedCount {
            messages.append(contentsOf: conversation.messages[currentSummarizedCount..<summarizedMessageCount])
        }

        messages.append(.user(text: Self.compactionRequestText))
        return messages
    }

    private func requestSummary(
        using provider: AIProviderProtocol,
        messages: [AIMessage],
        codexSessionID: UUID
    ) async throws -> String {
        let stream = provider.sendMessage(
            messages: messages,
            tools: [],
            stream: false,
            context: AIProviderCallContext(codexSessionID: codexSessionID)
        )
        var collectedText = ""
        var doneText = ""

        for try await event in stream {
            switch event {
            case .textDelta(let delta):
                collectedText.append(contentsOf: delta)
            case .done(let message):
                doneText = message.content.text
            case .error(let error):
                throw error
            case .toolCall, .conversationUpdated, .compacting, .compactCompleted:
                continue
            }
        }

        let raw = doneText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? collectedText : doneText
        let summary = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            throw AICompactError.invalidCompactionResponse
        }
        return summary
    }

    private func nextSummarizedMessageCount(
        in messages: [AIMessage],
        currentSummarizedCount: Int
    ) -> Int? {
        guard !messages.isEmpty else { return nil }

        let userIndexes = messages.indices.filter { messages[$0].role == .user }
        guard !userIndexes.isEmpty else { return nil }

        // Prefer to keep the latest two user turns, but if the session is still
        // short we fall back to keeping only the newest turn so compaction can
        // still happen once there is any earlier conversational state to fold.
        let preservedTurnCount = min(
            recentUserTurnCount,
            max(1, userIndexes.count - 1)
        )
        let preserveStartIndex = userIndexes[userIndexes.count - preservedTurnCount]
        guard preserveStartIndex > currentSummarizedCount else { return nil }
        return preserveStartIndex
    }

    private func extractFormattedSummary(from rawSummary: String) -> String {
        var text = rawSummary

        if let analysisRange = text.range(
            of: "<analysis>[\\s\\S]*?<\\/analysis>",
            options: .regularExpression
        ) {
            text.removeSubrange(analysisRange)
        }

        if let matchRange = text.range(
            of: "<summary>([\\s\\S]*?)<\\/summary>",
            options: .regularExpression
        ) {
            let matched = String(text[matchRange])
            let stripped = matched
                .replacingOccurrences(of: "<summary>", with: "")
                .replacingOccurrences(of: "</summary>", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return stripped
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func wrappedSummaryText(for summary: String) -> String {
        """
        This conversation was automatically compacted because the running context grew too large. The summary below covers the earlier portion of the conversation.

        \(summary)

        Recent messages after this summary are preserved verbatim.
        """
    }

    private func buildToolHistorySummary(from messages: ArraySlice<AIMessage>) -> String? {
        var seenCallIDs = Set<String>()
        var lines: [String] = []

        for message in messages {
            guard message.role == .assistant,
                  let toolCalls = message.content.toolCalls,
                  !toolCalls.isEmpty else {
                continue
            }

            for call in toolCalls {
                guard seenCallIDs.insert(call.id).inserted else { continue }
                lines.append("- \(toolLine(for: call))")
            }
        }

        guard !lines.isEmpty else { return nil }

        let visibleLines = Array(lines.prefix(maxToolHistoryLines))
        var summary = """
        Previously used tools in this conversation:
        \(visibleLines.joined(separator: "\n"))
        """

        if lines.count > visibleLines.count {
            summary += "\n- ... and \(lines.count - visibleLines.count) more tool calls"
        }

        return summary
    }

    private func toolLine(for call: AIToolCall) -> String {
        let parameterPairs = call.parameters
            .sorted { $0.key < $1.key }
            .prefix(2)
            .map { key, value in
                "\(key): \(compactValueString(for: value))"
            }

        guard !parameterPairs.isEmpty else { return call.tool }
        return "\(call.tool) (\(parameterPairs.joined(separator: ", ")))"
    }

    private func compactValueString(for value: AIJSONValue) -> String {
        switch value {
        case .string(let string):
            let compacted = string
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            let limited = String(compacted.prefix(32))
            return "\"\(limited)\(compacted.count > 32 ? "..." : "")\""
        case .number(let number):
            return number.rounded() == number ? String(Int(number)) : String(number)
        case .bool(let value):
            return value ? "true" : "false"
        case .array(let values):
            return "[\(values.count) items]"
        case .object(let object):
            return "{\(object.keys.count) keys}"
        case .null:
            return "null"
        }
    }

    private static let compactionRequestText = """
    Please compact the conversation above according to the system instructions. Respond with plain text only: one <analysis> block followed by one <summary> block.
    """

    private static let compactionSystemPrompt = """
    CRITICAL: Respond with TEXT ONLY. Do NOT call any tools.

    - Do NOT use any tools.
    - You already have all the context you need in the messages above.
    - Tool calls will be rejected and waste your only turn.
    - Your full response must be plain text: first an <analysis> block, then a <summary> block.

    Your task is to create a detailed summary of the conversation so far. The summary must preserve enough state so the assistant can continue the work without losing intent, progress, or important decisions.

    Before writing the final summary, think inside <analysis> tags and make sure you cover the recent chronology, the user's goals, key decisions, important outputs, failures, and anything still in progress.

    Your <summary> block must contain these sections:
    1. Primary Request and Intent
    2. Key Technical Concepts
    3. Errors and Fixes
    4. Problem Solving
    5. Pending Tasks
    6. Current Work
    7. Optional Next Step

    Keep the summary detailed but efficient. Focus on the user's goals, the assistant's progress, tool outcomes, and concrete state needed to continue the conversation. Do not mention that you are an AI model. Do not ask follow-up questions.
    """
}
