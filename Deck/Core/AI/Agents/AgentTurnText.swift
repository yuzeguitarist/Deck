// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The text Deck sends a command-line agent for a turn: Deck's instructions when the agent takes no
// system prompt, the conversation so far when the session joins a chat already under way, Deck's
// context when it changed, and what the user wrote.

import Foundation

nonisolated struct AgentHistoryEntry: Equatable, Sendable {
    enum Role: String, Sendable {
        case user
        case assistant
    }

    var role: Role
    var text: String
}

nonisolated struct AgentTurnText: Equatable, Sendable {
    /// Deck's standing instructions, for an agent that takes no system prompt (first turn only).
    var instructions: String?
    /// The conversation before this session started (first turn only).
    var history: [AgentHistoryEntry] = []
    /// Deck's context for this turn, when the session does not have it yet.
    var context: String?
    /// What the user wrote, attachments included.
    var message: String
    /// The most an agent reads of one message, in UTF-8 bytes. The history gets what the rest
    /// leaves, its newest messages first, so the message itself is never what gets cut.
    var limit = Int.max

    /// Room for the history block's own wording and tags.
    private static let historyOverhead = 512

    var text: String {
        var parts: [String] = []
        if let instructions = Self.nonEmpty(instructions) {
            parts.append("<deck_instructions>\n\(instructions)\n</deck_instructions>")
        }
        if let context = Self.nonEmpty(context) {
            parts.append("<deck_context>\n\(context)\n</deck_context>")
        }
        parts.append(message)
        let fixed = parts.reduce(0) { $0 + $1.utf8.count + 2 }
        let room = limit == .max ? .max : max(0, limit - fixed - Self.historyOverhead)
        if let history = Self.history(history, budget: room) {
            parts.insert(history, at: parts.count - (Self.nonEmpty(context) == nil ? 1 : 2))
        }
        return parts.joined(separator: "\n\n")
    }

    /// The history as one block, newest messages kept whole within `budget` UTF-8 bytes.
    static func history(_ entries: [AgentHistoryEntry], budget: Int) -> String? {
        var kept: [String] = []
        var used = 0
        var omitted = false
        for entry in entries.reversed() {
            guard let text = nonEmpty(entry.text) else { continue }
            var block = "<\(entry.role.rawValue)>\n\(text)\n</\(entry.role.rawValue)>"
            if used + block.utf8.count > budget {
                omitted = true
                // The newest message is kept even when it alone is too long: its end matters most.
                guard kept.isEmpty, budget > 64 else { break }
                block = "<\(entry.role.rawValue)>\n…\(suffix(of: text, bytes: budget - 64))\n</\(entry.role.rawValue)>"
            }
            kept.append(block)
            used += block.utf8.count
        }
        guard !kept.isEmpty else { return nil }
        let note = omitted
            ? "The earlier part of this conversation, oldest first; older messages were left out. Answer the message after this block."
            : "The earlier part of this conversation, oldest first. Answer the message after this block."
        return "<deck_history>\n\(note)\n" + kept.reversed().joined(separator: "\n") + "\n</deck_history>"
    }

    /// The end of `text` that fits in `bytes` UTF-8 bytes, whole characters only.
    private static func suffix(of text: String, bytes: Int) -> Substring {
        var start = text.endIndex
        var used = 0
        while start > text.startIndex {
            let previous = text.index(before: start)
            let size = text[previous].utf8.count
            guard used + size <= bytes else { break }
            used += size
            start = previous
        }
        return text[start...]
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
