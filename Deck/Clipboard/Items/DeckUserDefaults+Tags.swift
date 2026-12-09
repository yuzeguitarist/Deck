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
            guard newValue != userTags, let data = try? JSONEncoder().encode(newValue) else { return }
            var identities = tagIdentities
            identities.follow(newValue.map(\.id))
            tagIdentities = identities
            UserDefaults.standard.set(data, forKey: PrefKey.userTags.rawValue)
            NotificationCenter.default.post(name: .tagsChanged, object: nil)
        }
    }

    /// Tag display order (ids of system and user tags)
    static var tagDisplayOrder: [Int] {
        get { UserDefaults.standard.object(forKey: PrefKey.tagDisplayOrder.rawValue) as? [Int] ?? [] }
        set {
            guard newValue != tagDisplayOrder else { return }
            UserDefaults.standard.set(newValue, forKey: PrefKey.tagDisplayOrder.rawValue)
            NotificationCenter.default.post(name: .tagsChanged, object: nil)
        }
    }

    /// Which tags these are on other devices.
    static var tagIdentities: TagIdentities {
        get {
            UserDefaults.standard.data(forKey: PrefKey.tagIdentities.rawValue)
                .flatMap { try? JSONDecoder().decode(TagIdentities.self, from: $0) } ?? TagIdentities()
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: PrefKey.tagIdentities.rawValue)
        }
    }
}
