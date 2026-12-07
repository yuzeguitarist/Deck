// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// App icons for list rows, cached by bundle identifier or path.
@MainActor
enum SettingsAppIcons {
    private static var cache: [String: NSImage?] = [:]

    static func icon(bundleIdentifier: String?, path: String?) -> NSImage? {
        let key = (bundleIdentifier ?? "") + "|" + (path ?? "")
        if let cached = cache[key] { return cached }
        var image: NSImage?
        if let path, FileManager.default.fileExists(atPath: path) {
            image = IconCache.shared.icon(forFile: path)
        } else if let bundleIdentifier,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            image = IconCache.shared.icon(forFile: url.path)
        }
        cache[key] = image
        return image
    }
}
