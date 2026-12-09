// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension DeckUserDefaults {
    /// Whether this Mac answers questions from the person's other devices.
    @UserDefault(key: PrefKey.remoteAIEnabled.rawValue, defaultValue: false)
    static var remoteAIEnabled: Bool

    /// Whether it does so also while a protected history is locked.
    @UserDefault(key: PrefKey.remoteAIWhenLocked.rawValue, defaultValue: false)
    static var remoteAIWhenLocked: Bool
}
