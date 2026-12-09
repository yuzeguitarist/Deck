// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension AIPermissionMode {
    /// What the AI may do without asking when a question comes from another device: what this mode
    /// allows, but never something that cannot be taken back.
    nonisolated var forRemoteQuestions: AIPermissionMode {
        self == .full ? .auto : self
    }
}
