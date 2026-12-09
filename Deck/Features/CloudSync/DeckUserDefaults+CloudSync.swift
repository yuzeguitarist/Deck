// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.cloudSyncEnabled.rawValue, defaultValue: false)
    static var cloudSyncEnabled: Bool
}
