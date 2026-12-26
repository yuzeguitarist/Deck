// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    /// Deck explained how to allow Input Monitoring, and it has not worked since.
    @UserDefault(key: PrefKey.hasOfferedInputMonitoring.rawValue, defaultValue: false)
    static var hasOfferedInputMonitoring: Bool
}
