// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    static var globalHotKeys: [HotKeyInfo] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.globalHotKeys.rawValue),
                  let keys = try? JSONDecoder().decode([HotKeyInfo].self, from: data) else {
                return []
            }
            return keys
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.globalHotKeys.rawValue)
            }
        }
    }

    // MARK: - Modifier Hotkey

    @UserDefault(key: PrefKey.doubleOptionToToggle.rawValue, defaultValue: false)
    static var doubleOptionToToggle: Bool

    @UserDefault(key: PrefKey.doubleCommandToToggle.rawValue, defaultValue: false)
    static var doubleCommandToToggle: Bool
}
