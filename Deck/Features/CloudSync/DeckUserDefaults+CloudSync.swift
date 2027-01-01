// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.cloudSyncEnabled.rawValue, defaultValue: false)
    static var cloudSyncEnabled: Bool

    @UserDefault(key: PrefKey.nearbySyncEnabled.rawValue, defaultValue: false)
    static var nearbySyncEnabled: Bool
}
