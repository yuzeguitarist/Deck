// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    static var userTags: [DeckTag] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.userTags.rawValue),
                  let tags = try? JSONDecoder().decode([DeckTag].self, from: data) else {
                return []
            }
            return tags
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.userTags.rawValue)
            }
        }
    }

    /// Tag display order (ids of system and user tags)
    @UserDefault(key: PrefKey.tagDisplayOrder.rawValue, defaultValue: [])
    static var tagDisplayOrder: [Int]
}
