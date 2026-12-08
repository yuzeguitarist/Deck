// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The window of System Settings, seen from outside. The frames of windows are public; no permission is needed for them.
@MainActor
enum SystemSettingsWindow {
    static let bundleIdentifier = "com.apple.systempreferences"

    /// Its frame on the screen, with the origin at the bottom left. Nil while it is closed, minimized or on another space.
    static func frame() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first, !app.isHidden,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let mainScreen = NSScreen.screens.first else { return nil }
        let frames = windows.compactMap { window -> CGRect? in
            guard window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 400, frame.height > 300 else { return nil }
            return frame
        }
        guard let frame = frames.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        return CGRect(x: frame.minX, y: mainScreen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    static var isInFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleIdentifier }

    /// Beside another app's window a guide would only be in the way.
    static var isOrDeckIsInFront: Bool {
        isInFront || NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }
}
