// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

extension RelayApproval {
    /// How much of a report a question takes at most.
    private static let limit = 200_000

    init(_ call: AIToolCall, risk: AIToolRisk) {
        let shown = AIToolPresentation(call)
        var lines: [Line] = []
        var left = Self.limit
        for line in AIToolApprovalPreview(call).lines {
            left -= RemoteAnswer.size(of: line.text) + 40
            guard left > 0 else {
                lines.append(Line(kind: .warning, text: NSLocalizedString("内容过长，无法完整显示。", comment: "AI on iPhone: a change that waits for approval is cut off")))
                break
            }
            lines.append(Line(kind: Line.Kind(line.kind), text: line.text))
        }
        self.init(id: UUID().uuidString, title: shown.title, detail: shown.detail, lines: lines, destroys: risk == .destroys)
    }

    var size: Int { lines.reduce(1_000) { $0 + RemoteAnswer.size(of: $1.text) + 40 } }
}

private extension RelayApproval.Line.Kind {
    init(_ kind: AIToolApprovalPreview.Kind) {
        self = switch kind {
        case .text: .text
        case .label: .label
        case .added: .added
        case .removed: .removed
        case .warning: .warning
        }
    }
}
