// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What stands in a conversation, from top to bottom.
enum AIChatItem: Identifiable {
    case message(AIChatSentMessage)
    case answer(AIChatAnswer)
    /// Above this line the model only knows a summary.
    case compaction(UUID)

    var id: UUID {
        switch self {
        case .message(let message): return message.id
        case .answer(let answer): return answer.id
        case .compaction(let id): return id
        }
    }

    /// The items of a conversation. Answers that are already shown keep their objects, so a chat that
    /// was changed elsewhere does not lose its place.
    static func items(of conversation: AIConversation, reusing shown: [AIChatItem] = []) -> [AIChatItem] {
        let known = shown.compactMap { if case .answer(let answer) = $0, answer.state != .writing { answer } else { nil } }
        let sent = shown.compactMap { if case .message(let message) = $0 { message } else { nil } }
        let compactions = Dictionary(grouping: conversation.compactBoundaries, by: \.messageIndex)
        var items: [AIChatItem] = []
        var answerStart: Int?

        func endAnswer(before index: Int) {
            guard let start = answerStart else { return }
            answerStart = nil
            let messages = conversation.messages[start..<index]
            guard messages.contains(where: { $0.role == .assistant }) else { return }
            let ids = Set(messages.map(\.id))
            items.append(.answer(known.first { !$0.messageIDs.isEmpty && $0.messageIDs == ids } ?? AIChatAnswer(messages)))
        }

        for (index, message) in conversation.messages.enumerated() {
            switch message.role {
            case .user:
                endAnswer(before: index)
                items.append(.message(sent.first { $0.message == message } ?? AIChatSentMessage(message)))
            case .assistant, .tool:
                if answerStart == nil { answerStart = index }
            case .system:
                break
            }
            if let boundaries = compactions[index] {
                endAnswer(before: index + 1)
                items += boundaries.map { .compaction($0.id) }
            }
        }
        endAnswer(before: conversation.messages.count)
        return items
    }
}
