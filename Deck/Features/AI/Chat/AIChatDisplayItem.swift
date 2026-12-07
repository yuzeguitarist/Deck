// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum AIChatDisplayItem: Identifiable, Equatable {
    case message(AIMessage)
    case compactDivider(CompactBoundary)

    var id: UUID {
        switch self {
        case .message(let message):
            return message.id
        case .compactDivider(let boundary):
            return boundary.id
        }
    }
}
