// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import ServiceManagement

/// Whether macOS opens Deck when the person logs in. System Settings can change it, too.
@MainActor
enum LaunchAtLogin {
    static var isOn: Bool {
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval:
            return true
        case .notRegistered, .notFound:
            return false
        @unknown default:
            return false
        }
    }

    /// Changes it, and returns what it is then: after an update the system may already be in the requested state or wait for
    /// an approval, and then says no.
    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        #if DEBUG
        // A check is no app to open at login.
        if MemOptIsolation.isActive { return enabled }
        #endif
        if isOn != enabled {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                log.info("Launch at login: \(enabled)")
            } catch {
                log.error("Failed to set launch at login: \(error)")
            }
        }
        DeckUserDefaults.launchAtLogin = isOn
        return isOn
    }
}
