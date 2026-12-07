// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.iosSyncEnabled.rawValue, defaultValue: false)
    static var iosSyncEnabled: Bool

    /// Comma-separated port list cache (non-sensitive; used for UI and template hints)
    @UserDefault(key: PrefKey.iosSyncPortHints.rawValue, defaultValue: "")
    static var iosSyncPortHints: String

    @UserDefault(key: PrefKey.iosSyncLastSuccessfulPort.rawValue, defaultValue: 0)
    static var iosSyncLastSuccessfulPort: Int

    static var iosSyncLastSyncAt: Date? {
        get {
            guard let ts = UserDefaults.standard.object(forKey: PrefKey.iosSyncLastSyncAt.rawValue) as? Double else { return nil }
            return Date(timeIntervalSince1970: ts)
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: PrefKey.iosSyncLastSyncAt.rawValue)
            } else {
                UserDefaults.standard.removeObject(forKey: PrefKey.iosSyncLastSyncAt.rawValue)
            }
        }
    }

    @UserDefault(key: PrefKey.iosSyncOnboardingCompleted.rawValue, defaultValue: false)
    static var iosSyncOnboardingCompleted: Bool
}
