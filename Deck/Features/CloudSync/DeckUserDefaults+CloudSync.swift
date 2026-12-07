// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.iCloudSyncEnabled.rawValue, defaultValue: false)
    static var iCloudSyncEnabled: Bool

    @UserDefault(key: PrefKey.iCloudEncryptionEnabled.rawValue, defaultValue: true)
    static var iCloudEncryptionEnabled: Bool

    static var iCloudLastSyncDate: Date? {
        get {
            guard let timestamp = UserDefaults.standard.object(forKey: PrefKey.iCloudLastSyncDate.rawValue) as? Double else {
                return nil
            }
            return Date(timeIntervalSince1970: timestamp)
        }
        set {
            if let date = newValue {
                UserDefaults.standard.set(date.timeIntervalSince1970, forKey: PrefKey.iCloudLastSyncDate.rawValue)
            } else {
                UserDefaults.standard.removeObject(forKey: PrefKey.iCloudLastSyncDate.rawValue)
            }
        }
    }
}
