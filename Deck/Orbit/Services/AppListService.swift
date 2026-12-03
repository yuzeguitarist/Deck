// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

final class AppListService {
    static let shared = AppListService()
    private let iconCache = NSCache<NSString, NSImage>()

    private init() {
        iconCache.countLimit = 128
    }

    static func appIdentifier(for app: NSRunningApplication) -> String {
        app.bundleIdentifier ?? app.bundleURL?.path ?? String(app.processIdentifier)
    }

    /// - Parameter excludingProcessIdentifier: PID to exclude (e.g. the current frontmost app)
    func getRunningApps(excludingProcessIdentifier: pid_t? = nil) -> [AppInfo] {
        let workspace = NSWorkspace.shared
        let runningApps = workspace.runningApplications
        let activePid: pid_t? = {
            if let excludingProcessIdentifier {
                return excludingProcessIdentifier
            }
            guard let activeApp = runningApps.first(where: { $0.isActive }) else {
                return nil
            }
            guard WindowVisibilityChecker.hasVisibleWindow(processIdentifier: activeApp.processIdentifier) else {
                return nil
            }
            return activeApp.processIdentifier
        }()

        var apps: [AppInfo] = []

        for app in runningApps {
            // Regular apps only (apps with a UI)
            guard app.activationPolicy == .regular else { continue }
            guard app.bundleIdentifier != Bundle.main.bundleIdentifier else { continue }
            if let excludePid = activePid, app.processIdentifier == excludePid {
                continue
            }

            let appId = AppListService.appIdentifier(for: app)
            let name = app.localizedName ?? "Unknown"
            let cacheKey = appId as NSString
            let cachedIcon = iconCache.object(forKey: cacheKey)
            let icon = cachedIcon
                ?? app.icon
                ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)
                ?? NSImage()

            if cachedIcon == nil {
                iconCache.setObject(icon, forKey: cacheKey)
            }

            let appInfo = AppInfo(
                id: appId,
                name: name,
                icon: icon,
                bundleURL: app.bundleURL,
                processIdentifier: app.processIdentifier
            )
            apps.append(appInfo)
        }

        return apps
    }
}
