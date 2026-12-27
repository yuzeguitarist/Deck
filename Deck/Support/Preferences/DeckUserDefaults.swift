// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct DeckUserDefaults {
    /// Backing defaults store. Uses an ephemeral per-run suite under `MemOptIsolation` so headless
    /// Debug checks never mutate or corrupt the user's live `com.yuzeguitar.Deck` preferences.
    nonisolated static var storage: UserDefaults {
        #if DEBUG
        if let isolated = MemOptIsolation.isolatedDefaults {
            return isolated
        }
        #endif
        return UserDefaults.standard
    }

    @UserDefault(key: PrefKey.historyRetentionDays.rawValue, defaultValue: 30)
    static var historyRetentionDays: Int

    @UserDefault(key: PrefKey.launchAtLogin.rawValue, defaultValue: false)
    static var launchAtLogin: Bool

    @UserDefault(key: PrefKey.staysActiveInBackground.rawValue, defaultValue: false)
    static var staysActiveInBackground: Bool

    @UserDefault(key: PrefKey.soundEnabled.rawValue, defaultValue: true)
    static var soundEnabled: Bool

    @UserDefault(key: PrefKey.showInMenuBar.rawValue, defaultValue: true)
    static var showInMenuBar: Bool

    @UserDefault(key: PrefKey.pasteDirectly.rawValue, defaultValue: true)
    static var pasteDirectly: Bool

    @UserDefault(key: PrefKey.useCustomStorage.rawValue, defaultValue: false)
    nonisolated(unsafe) static var useCustomStorage: Bool

    nonisolated static var databaseAutoBackupEnabled: Bool {
        get {
            #if DEBUG
            if MemOptIsolation.isActive { return MemOptIsolation.isRecoveryBackupEnabled }
            #endif
            return storage.object(forKey: PrefKey.databaseAutoBackupEnabled.rawValue) as? Bool ?? true
        }
        set {
            storage.set(newValue, forKey: PrefKey.databaseAutoBackupEnabled.rawValue)
        }
    }

    @UserDefault(key: PrefKey.appearance.rawValue, defaultValue: 0)
    static var appearance: Int

    @UserDefault(key: PrefKey.ignoreSensitiveContent.rawValue, defaultValue: true)
    static var ignoreSensitiveContent: Bool

    nonisolated static var securityModeEnabled: Bool {
        get {
            #if DEBUG
            if MemOptIsolation.isActive { return MemOptIsolation.isProtected }
            #endif
            return storage.object(forKey: PrefKey.securityModeEnabled.rawValue) as? Bool ?? false
        }
        set {
            storage.set(newValue, forKey: PrefKey.securityModeEnabled.rawValue)
        }
    }

    @UserDefault(key: PrefKey.authEveryTime.rawValue, defaultValue: false)
    static var authEveryTime: Bool

    @UserDefault(key: PrefKey.hasLaunchedBefore.rawValue, defaultValue: false)
    static var hasLaunchedBefore: Bool

    @UserDefault(key: PrefKey.enableLinkPreview.rawValue, defaultValue: true)
    static var enableLinkPreview: Bool

    @UserDefault(key: PrefKey.showDuringScreenShare.rawValue, defaultValue: true)
    static var showDuringScreenShare: Bool

    @UserDefault(key: PrefKey.hideDockWhenPanelActive.rawValue, defaultValue: false)
    static var hideDockWhenPanelActive: Bool

    @UserDefault(key: PrefKey.keepPanelAboveOtherApps.rawValue, defaultValue: true)
    static var keepPanelAboveOtherApps: Bool

    @UserDefault(key: PrefKey.deleteConfirmation.rawValue, defaultValue: false)
    static var deleteConfirmation: Bool

    @UserDefault(key: PrefKey.feedbackSurveyCardPermanentlyHidden.rawValue, defaultValue: false)
    static var feedbackSurveyCardPermanentlyHidden: Bool

    @UserDefault(key: PrefKey.phoneAppCardHidden.rawValue, defaultValue: false)
    static var phoneAppCardHidden: Bool

    @UserDefault(key: PrefKey.cleanTrackingParams.rawValue, defaultValue: true)
    static var cleanTrackingParams: Bool

    @UserDefault(key: PrefKey.instantCalculation.rawValue, defaultValue: true)
    static var instantCalculation: Bool

    @UserDefault(key: PrefKey.smartLineBreakRemoval.rawValue, defaultValue: true)
    static var smartLineBreakRemoval: Bool

    @UserDefault(key: PrefKey.smartPurePaste.rawValue, defaultValue: true)
    static var smartPurePaste: Bool

    @UserDefault(key: PrefKey.isPaused.rawValue, defaultValue: false)
    static var isPaused: Bool

    /// Seconds since 1970. Until then Deck asks for no clipboard of another device by itself: see `ClipboardService`.
    @UserDefault(key: PrefKey.universalClipboardPausedUntil.rawValue, defaultValue: 0)
    static var universalClipboardPausedUntil: Double

    @UserDefault(key: PrefKey.smartWindowTitleDetection.rawValue, defaultValue: true)
    static var smartWindowTitleDetection: Bool

    @UserDefault(key: PrefKey.fileSearchTextBackfillVersion.rawValue, defaultValue: 0)
    static var fileSearchTextBackfillVersion: Int

    @UserDefault(key: PrefKey.autoScanRedundantBinaryOnLaunch.rawValue, defaultValue: false)
    static var autoScanRedundantBinaryOnLaunch: Bool

    @UserDefault(key: PrefKey.includeBinarySlimInOneClickMaintenance.rawValue, defaultValue: false)
    static var includeBinarySlimInOneClickMaintenance: Bool

    static var pauseEndTime: Date? {
        get {
            guard let timestamp = storage.object(forKey: PrefKey.pauseEndTime.rawValue) as? Double else {
                return nil
            }
            return Date(timeIntervalSince1970: timestamp)
        }
        set {
            if let date = newValue {
                storage.set(date.timeIntervalSince1970, forKey: PrefKey.pauseEndTime.rawValue)
            } else {
                storage.removeObject(forKey: PrefKey.pauseEndTime.rawValue)
            }
        }
    }

    static var ignoredApps: [IgnoredAppInfo] {
        get {
            guard let data = storage.data(forKey: PrefKey.ignoredApps.rawValue),
                  let apps = try? JSONDecoder().decode([IgnoredAppInfo].self, from: data) else {
                // Default ignored apps (password managers)
                return [
                    IgnoredAppInfo(
                        name: NSLocalizedString("密码", comment: "Default ignored app name: Passwords"),
                        bundleIdentifier: "com.apple.Passwords",
                        path: "/System/Applications/Passwords.app"
                    ),
                    IgnoredAppInfo(
                        name: NSLocalizedString("钥匙串访问", comment: "Default ignored app name: Keychain Access"),
                        bundleIdentifier: "com.apple.keychainaccess",
                        path: "/System/Applications/Utilities/Keychain Access.app"
                    )
                ]
            }
            return apps
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                storage.set(data, forKey: PrefKey.ignoredApps.rawValue)
            }
        }
    }

    nonisolated static var customStoragePath: String? {
        get { storage.string(forKey: PrefKey.customStoragePath.rawValue) }
        set { storage.set(newValue, forKey: PrefKey.customStoragePath.rawValue) }
    }

    nonisolated static var storageBookmark: Data? {
        get { storage.data(forKey: PrefKey.storageBookmark.rawValue) }
        set { storage.set(newValue, forKey: PrefKey.storageBookmark.rawValue) }
    }

    static var appColorCache: [String: String] {
        get {
            storage.dictionary(forKey: PrefKey.appColorCache.rawValue) as? [String: String] ?? [:]
        }
        set {
            storage.set(newValue, forKey: PrefKey.appColorCache.rawValue)
        }
    }

    /// User overrides of per-app type preferences (take precedence over built-in config)
    static var userAppTypePreferences: [String: [String]] {
        get {
            guard let data = storage.data(forKey: PrefKey.userAppTypePreferences.rawValue),
                  let prefs = try? JSONDecoder().decode([String: [String]].self, from: data) else {
                return [:]
            }
            return prefs
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                storage.set(data, forKey: PrefKey.userAppTypePreferences.rawValue)
            }
        }
    }

    /// Ignore bank card numbers (detected with the Luhn algorithm)
    @UserDefault(key: PrefKey.ignoreBankCardNumbers.rawValue, defaultValue: true)
    static var ignoreBankCardNumbers: Bool

    /// Ignore national ID / document numbers (validated against multi-country formats)
    @UserDefault(key: PrefKey.ignoreIdentityNumbers.rawValue, defaultValue: true)
    static var ignoreIdentityNumbers: Bool
}

extension DeckUserDefaults {
    private static let contextAwareKey = "contextAwareEnabled"

    static var contextAwareEnabled: Bool {
        get { storage.bool(forKey: contextAwareKey) }
        set { storage.set(newValue, forKey: contextAwareKey) }
    }
}
