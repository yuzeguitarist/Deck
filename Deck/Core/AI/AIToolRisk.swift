// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// What running a tool can do to the person's data.
nonisolated enum AIToolRisk: Int, Comparable, Sendable {
    /// Only reads, or computes from its input.
    case reads
    /// Adds or changes something that can be taken back in Deck.
    case changes
    /// Deletes, overwrites, sends something out, opens the network to a plugin, or sets up something that will.
    case destroys

    static func < (lhs: AIToolRisk, rhs: AIToolRisk) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
