// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

@propertyWrapper
struct UserDefault<T> {
    let key: String
    let defaultValue: T
    
    var wrappedValue: T {
        get { DeckUserDefaults.storage.object(forKey: key) as? T ?? defaultValue }
        set { DeckUserDefaults.storage.set(newValue, forKey: key) }
    }
}
