// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Combine

enum AIChatScrollReason: Equatable {
    case send
    case streaming
    case completion
    case toolStatus
    case toolPrompt
    case conversationSwitch
    case error
}

struct AIChatScrollRequest: Equatable {
    var sequence: UInt64 = 0
    var reason: AIChatScrollReason = .streaming
    var animated: Bool = true

    var forcesVisible: Bool {
        switch reason {
        case .send, .toolPrompt, .conversationSwitch, .error:
            return true
        case .streaming, .completion, .toolStatus:
            return false
        }
    }
}

@MainActor
final class AIChatScrollRequests: ObservableObject {
    @Published var latest = AIChatScrollRequest()
}
