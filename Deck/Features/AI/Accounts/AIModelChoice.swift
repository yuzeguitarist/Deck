// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// A model of a provider, and the effort to run it at (empty: the model's own default).
struct AIModelChoice: Codable, Equatable, Sendable {
    var provider: AIProviderType
    var model: String
    var effort: String = ""
}

/// Runs a piece of work on another model than the chat's (smart rules have their own).
nonisolated enum AIModelOverride {
    @TaskLocal static var current: AIModelChoice?
}
