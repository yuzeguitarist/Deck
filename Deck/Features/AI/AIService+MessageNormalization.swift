// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIService {
    nonisolated static func normalizedConversationMessagesAsync(_ messages: [AIMessage]) async -> [AIMessage] {
        await Task.detached(priority: .userInitiated) {
            Self.normalizedConversationMessages(messages)
        }.value
    }

    private nonisolated static func normalizedConversationMessages(_ messages: [AIMessage]) -> [AIMessage] {
        guard messages.contains(where: { $0.role == .tool }) else { return messages }

        var normalized: [AIMessage] = []
        normalized.reserveCapacity(messages.count)

        var index = 0
        while index < messages.count {
            let message = messages[index]

            if let normalizedTurn = normalizedAssistantToolTurn(
                assistant: message,
                followingMessages: messages,
                startIndex: index + 1
            ) {
                normalized.append(contentsOf: normalizedTurn.messages)
                index = normalizedTurn.nextIndex
                continue
            }

            if message.role == .tool {
                var cursor = index + 1
                while cursor < messages.count, messages[cursor].role == .tool {
                    cursor += 1
                }

                if cursor < messages.count,
                   let normalizedLegacyTurn = normalizedLegacyAssistantToolTurn(
                    assistant: messages[cursor],
                    toolMessages: messages[index..<cursor]
                   ) {
                    normalized.append(contentsOf: messages[index..<normalizedLegacyTurn.firstToolIndex])
                    normalized.append(contentsOf: normalizedLegacyTurn.messages)
                    index = cursor + 1
                    continue
                }

                normalized.append(contentsOf: messages[index..<cursor])
                index = cursor
                continue
            }

            normalized.append(message)
            index += 1
        }

        return normalized
    }

    private nonisolated static func normalizedAssistantToolTurn(
        assistant: AIMessage,
        followingMessages: [AIMessage],
        startIndex: Int
    ) -> (messages: [AIMessage], nextIndex: Int)? {
        guard assistant.role == .assistant,
              let toolCalls = assistant.content.toolCalls,
              !toolCalls.isEmpty else {
            return nil
        }

        let toolCallIDs = Set(toolCalls.map(\.id).filter { !$0.isEmpty })
        guard !toolCallIDs.isEmpty else { return nil }

        var cursor = startIndex
        while cursor < followingMessages.count, followingMessages[cursor].role == .tool {
            guard let toolCallID = followingMessages[cursor].content.toolCallId,
                  toolCallIDs.contains(toolCallID) else {
                break
            }
            cursor += 1
        }

        guard cursor > startIndex else { return nil }
        return (
            messages: splitAssistantToolTurn(
                assistant: assistant,
                toolCalls: toolCalls,
                toolMessages: followingMessages[startIndex..<cursor]
            ),
            nextIndex: cursor
        )
    }

    private nonisolated static func normalizedLegacyAssistantToolTurn(
        assistant: AIMessage,
        toolMessages: ArraySlice<AIMessage>
    ) -> (firstToolIndex: Int, messages: [AIMessage])? {
        guard assistant.role == .assistant,
              let toolCalls = assistant.content.toolCalls,
              !toolCalls.isEmpty else {
            return nil
        }

        let toolCallIDs = Set(toolCalls.map(\.id).filter { !$0.isEmpty })
        guard !toolCallIDs.isEmpty else { return nil }

        // Older histories stored the assistant after its tool results. Keep the
        // longest matching suffix, leaving any preceding orphan results in place.
        var firstToolIndex = toolMessages.endIndex
        while firstToolIndex > toolMessages.startIndex,
              let toolCallID = toolMessages[firstToolIndex - 1].content.toolCallId,
              toolCallIDs.contains(toolCallID) {
            firstToolIndex -= 1
        }
        guard firstToolIndex < toolMessages.endIndex else { return nil }

        return (
            firstToolIndex: firstToolIndex,
            messages: splitAssistantToolTurn(
                assistant: assistant,
                toolCalls: toolCalls,
                toolMessages: toolMessages[firstToolIndex...]
            )
        )
    }

    private nonisolated static func splitAssistantToolTurn(
        assistant: AIMessage,
        toolCalls: [AIToolCall],
        toolMessages: ArraySlice<AIMessage>
    ) -> [AIMessage] {
        var output: [AIMessage] = []
        output.reserveCapacity(toolMessages.count + 2)
        let hasVisibleAssistantText = !assistant.content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var toolDispatchMessage = assistant
        if hasVisibleAssistantText {
            toolDispatchMessage.id = UUID()
        }
        toolDispatchMessage.content.text = ""
        toolDispatchMessage.content.toolCalls = toolCalls
        output.append(toolDispatchMessage)
        output.append(contentsOf: toolMessages)

        if hasVisibleAssistantText {
            var finalAssistantMessage = assistant
            finalAssistantMessage.content.toolCalls = nil
            output.append(finalAssistantMessage)
        }

        return output
    }
}
