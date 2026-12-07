// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.cliBridgeEnabled.rawValue, defaultValue: false)
    static var cliBridgeEnabled: Bool

    @UserDefault(key: PrefKey.cliBridgePort.rawValue, defaultValue: 19999)
    static var cliBridgePort: Int
}
