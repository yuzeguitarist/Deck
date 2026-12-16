// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.diagnosticsUploadEnabled.rawValue, defaultValue: false)
    nonisolated(unsafe) static var diagnosticsUploadEnabled: Bool

    static var diagnosticsLastUploadAt: Date? {
        get {
            guard let timestamp = storage.object(forKey: PrefKey.diagnosticsLastUploadAt.rawValue) as? Double else {
                return nil
            }
            return Date(timeIntervalSince1970: timestamp)
        }
        set {
            if let date = newValue {
                storage.set(date.timeIntervalSince1970, forKey: PrefKey.diagnosticsLastUploadAt.rawValue)
            } else {
                storage.removeObject(forKey: PrefKey.diagnosticsLastUploadAt.rawValue)
            }
        }
    }

    static var diagnosticsClientId: String {
        get { storage.string(forKey: PrefKey.diagnosticsClientId.rawValue) ?? "" }
        set { storage.set(newValue, forKey: PrefKey.diagnosticsClientId.rawValue) }
    }
}
