// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    /// Search mode: exact, fuzzy, regex, mixed, semantic (default mixed)
    static var searchMode: SearchMode {
        get {
            guard let rawValue = UserDefaults.standard.string(forKey: PrefKey.searchMode.rawValue),
                  let mode = SearchMode(rawValue: rawValue) else {
                return .mixed
            }
            return mode
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: PrefKey.searchMode.rawValue)
        }
    }
}
