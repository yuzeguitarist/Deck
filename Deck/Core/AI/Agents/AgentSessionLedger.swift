// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// What a command-line agent's session has been sent, kept per conversation, so the next turn can
// continue the session when it has seen exactly the conversation so far, and start a new one when
// the conversation changed under it (an answer regenerated, history compacted, another tool used).

import Foundation

nonisolated struct AgentSessionLedger: Codable, Equatable, Sendable {
    /// The tool that holds the session, by `AgentCLITool` raw value.
    var tool: String
    var sessionID: String
    /// Fingerprints of the user messages the session has received, oldest first.
    var userMessages: [String]
    /// Fingerprint of the Deck context the session last received.
    var context: String?

    /// Whether a turn that follows `earlierUserMessages` can be sent on this session.
    func canContinue(tool: String, earlierUserMessages: [String]) -> Bool {
        self.tool == tool && userMessages == earlierUserMessages
    }

    /// The context to send with the next turn: nil when the session already has it.
    func contextToSend(_ context: String) -> String? {
        let trimmed = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Self.fingerprint(trimmed) == self.context ? nil : trimmed
    }

    /// Records a turn the session answered.
    mutating func record(userMessage: String, context: String?) {
        userMessages.append(userMessage)
        if let context { self.context = Self.fingerprint(context) }
    }

    /// A stable fingerprint of `text` (64-bit FNV-1a, hexadecimal).
    static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
