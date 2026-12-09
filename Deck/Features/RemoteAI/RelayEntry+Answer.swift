// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync

extension RelayEntry {
    /// The size of a report. A record in iCloud holds one megabyte.
    static let limit = 500_000

    /// The newest entries that fit into a report, with `question` in it.
    static func entries(of answer: [RemoteAnswer.Entry], besides question: RelayApproval? = nil, most: Int = .max) -> [RelayEntry] {
        // The rest of a report is an id, a title and perhaps a sentence.
        RemoteAnswer.newest(of: answer, limit: limit - 4_000 - (question?.size ?? 0), most: most).map(RelayEntry.init)
    }

    private init(_ entry: RemoteAnswer.Entry) {
        let role: Role = switch entry.role {
        case .person: .person
        case .assistant: .assistant
        case .tool: .tool
        }
        let outcome: Outcome? = switch entry.outcome {
        case .running: .running
        case .done: .done
        case .failed: .failed
        case .denied: .denied
        case nil: nil
        }
        self.init(id: entry.id, role: role, text: entry.text, detail: entry.detail, tool: entry.tool, outcome: outcome)
    }
}
