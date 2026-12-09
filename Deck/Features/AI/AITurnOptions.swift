// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// How one message is answered, where that differs from the settings.
struct AITurnOptions: Sendable {
    /// The model and effort; nil uses the chat model.
    var choice: AIModelChoice?
    /// nil uses the setting.
    var permissions: AIPermissionMode?
    /// Asks before everything that cannot be taken back, also when the person allowed it for the chat.
    var asksEveryTime = false
    /// Names of the tools the model gets; nil gives it all of them.
    var tools: Set<String>?
    /// Added to Deck's instructions.
    var instructions: String?
}
