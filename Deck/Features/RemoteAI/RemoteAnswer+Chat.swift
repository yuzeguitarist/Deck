// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

extension RemoteAnswer {
    mutating func use(_ call: AIToolCall) {
        let shown = AIToolPresentation(call)
        use(call.tool, call: call.id, title: shown.title, detail: shown.expandedDetail(of: call), outcome: Entry.Outcome(shown.state))
    }

    /// Saved messages as the chat shows them.
    static func entries(of messages: some Sequence<AIMessage>) -> [Entry] {
        messages.flatMap { message -> [Entry] in
            let text = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch message.role {
            case .user:
                let names = message.content.attachments.map(AIChatAttachment.name(of:)).joined(separator: ", ")
                return [Entry(id: message.id.uuidString, role: .person, text: text, detail: names.isEmpty ? nil : names)]
            case .assistant:
                let tools = (message.content.toolCalls ?? []).enumerated().map { number, call in
                    let shown = AIToolPresentation(call)
                    return Entry(
                        id: "\(message.id.uuidString) \(number)", role: .tool, text: shown.title, detail: shown.expandedDetail(of: call), tool: call.tool, outcome: Entry.Outcome(shown.state))
                }
                return tools + (text.isEmpty ? [] : [Entry(id: message.id.uuidString, role: .assistant, text: text)])
            case .system, .tool:
                return []
            }
        }
    }
}

private extension RemoteAnswer.Entry.Outcome {
    init(_ state: AIToolPresentation.State) {
        self = switch state {
        case .running: .running
        case .done: .done
        case .denied: .denied
        case .failed, .stopped: .failed
        }
    }
}
