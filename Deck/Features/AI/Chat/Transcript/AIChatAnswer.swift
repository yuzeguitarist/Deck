// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Observation

/// An answer as the conversation shows it: text and the tools it used, in the order they came. The
/// same object is shown while it is written and afterwards, so nothing moves when it ends.
@Observable
final class AIChatAnswer: Identifiable {
    enum Part: Identifiable {
        case text(Int, AIChatText)
        case tool(AIToolCall)

        var id: String {
            switch self {
            case .text(let number, _): return "text \(number)"
            case .tool(let call): return call.id
            }
        }
    }

    enum State: Equatable {
        case writing
        case complete
        /// Stopped by the person, or cut off.
        case interrupted
    }

    let id: UUID
    private(set) var parts: [Part] = []
    private(set) var state: State
    /// What is being done before the next text comes, when it is not the model thinking.
    var status: String?
    /// The messages of the conversation it was saved as.
    private(set) var messageIDs: Set<UUID> = []

    init() {
        id = UUID()
        state = .writing
    }

    /// An answer from the history: the messages between two of the person's.
    init(_ messages: ArraySlice<AIMessage>) {
        id = messages.last?.id ?? UUID()
        state = messages.contains { $0.content.interrupted == true } ? .interrupted : .complete
        messageIDs = Set(messages.map(\.id))
        for message in messages where message.role == .assistant {
            for call in message.content.toolCalls ?? [] { parts.append(.tool(call)) }
            let text = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.append(.text(parts.count, AIChatText(text))) }
        }
    }

    /// The whole text as Markdown.
    var text: String {
        parts.compactMap { part in
            if case .text(_, let text) = part { return text.source.trimmingCharacters(in: .whitespacesAndNewlines) }
            return nil
        }.joined(separator: "\n\n")
    }

    var hasText: Bool {
        parts.contains { if case .text = $0 { true } else { false } }
    }

    // MARK: - Writing

    func append(_ delta: String) {
        status = nil
        if case .text(_, let text)? = parts.last {
            text.append(delta)
        } else {
            // Space around a tool call is not part of the text after it.
            let trimmed = delta.drop(while: \.isWhitespace)
            guard !trimmed.isEmpty else { return }
            finishText()
            let text = AIChatText()
            parts.append(.text(parts.count, text))
            text.append(String(trimmed))
        }
    }

    /// A tool that was called, or one of those that has finished.
    func update(_ call: AIToolCall) {
        status = nil
        if let index = parts.lastIndex(where: { if case .tool(let known) = $0 { known.id == call.id } else { false } }) {
            parts[index] = .tool(call)
        } else {
            finishText()
            parts.append(.tool(call))
        }
    }

    func finish(_ state: State, savedAs messages: ArraySlice<AIMessage>) {
        finishText()
        status = nil
        messageIDs = Set(messages.map(\.id))
        // A tool that was running when the answer was stopped did not finish.
        if state == .interrupted {
            parts.removeAll { if case .tool(let call) = $0 { call.result == nil && call.approved == nil } else { false } }
        }
        self.state = state
    }

    private func finishText() {
        if case .text(_, let text)? = parts.last { text.finish() }
    }
}
