// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum AIChatState: Equatable {
    case idle
    case active
    case loading
    case resolved

    static func == (lhs: AIChatState, rhs: AIChatState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.active, .active), (.loading, .loading), (.resolved, .resolved):
            return true
        default:
            return false
        }
    }
}

// MARK: - Tool Call Status (for UI display)

struct AIToolCallStatus: Identifiable {
    let id = UUID()
    let callID: String
    let toolName: String
    let displayText: String
    let searchCount: Int
}
