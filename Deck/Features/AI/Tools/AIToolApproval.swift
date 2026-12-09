// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// A person's answer when the AI asks before a change.
nonisolated enum AIToolApproval: String, Sendable {
    case allow
    /// Allows this tool for the rest of the chat.
    case allowForChat = "allow_for_chat"
    case deny
}

typealias AIToolApprovalHandler = @Sendable (AIToolCall, AIToolRisk) async -> AIToolApproval
