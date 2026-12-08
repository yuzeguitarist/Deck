// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// What the AI may do in Deck without asking first. One setting for the chat window and deckclip.
nonisolated enum AIPermissionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Asks before every change.
    case ask
    /// Makes changes that can be taken back; asks before the others.
    case auto
    /// Never asks.
    case full

    var id: String { rawValue }

    func asks(before risk: AIToolRisk) -> Bool {
        switch self {
        case .ask: return risk > .reads
        case .auto: return risk > .changes
        case .full: return false
        }
    }
}
