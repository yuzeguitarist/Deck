// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Keeps macOS from slowing Deck down while no window of it is open ("App Nap"): its timers run late then.
@MainActor
enum BackgroundActivity {
    private static var activity: NSObjectProtocol?

    static var isOn: Bool {
        get { DeckUserDefaults.staysActiveInBackground }
        set {
            DeckUserDefaults.staysActiveInBackground = newValue
            update()
        }
    }

    /// Does what the preference says. The Mac can still go to sleep.
    static func update() {
        if isOn, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Saving what is copied")
        } else if !isOn, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }
}
