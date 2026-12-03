// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

struct AppInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: NSImage
    let bundleURL: URL?
    let processIdentifier: pid_t

    var firstLetter: Character? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }

        let latinized = trimmedName.applyingTransform(.toLatin, reverse: false) ?? trimmedName
        let stripped = latinized.applyingTransform(.stripDiacritics, reverse: false) ?? latinized
        let letters = stripped.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard let firstLetter = letters.first else { return nil }
        return String(firstLetter).uppercased().first
    }

    /// Brings the app to the foreground; works in full-screen mode.
    func activate() -> Bool {
        // Approach 1: NSRunningApplication
        if let app = NSRunningApplication(processIdentifier: processIdentifier) {
            if app.isHidden {
                app.unhide()
            }

            let result: Bool
            if #available(macOS 14.0, *) {
                result = app.activate(options: [.activateAllWindows])
            } else {
                result = app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
            }

            if result {
                if WindowVisibilityChecker.hasVisibleWindow(processIdentifier: processIdentifier) {
                    print("AppInfo: Activated \(name) via NSRunningApplication")
                    return true
                }

                // With no visible window, try to make the app reopen one.
                if let url = bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    config.hidesOthers = false

                    NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
                        if let error = error {
                            print("AppInfo: Failed to reopen \(self.name): \(error)")
                        } else {
                            print("AppInfo: Reopened \(self.name) via NSWorkspace")
                        }
                    }
                    return true
                }

                print("AppInfo: Activated \(name) via NSRunningApplication")
                return true
            }
        }

        // Approach 2: open via NSWorkspace (works for full-screen and similar cases).
        if let url = bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.hidesOthers = false

            NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
                if let error = error {
                    print("AppInfo: Failed to open \(self.name): \(error)")
                } else {
                    print("AppInfo: Opened \(self.name) via NSWorkspace")
                }
            }
            return true
        }

        print("AppInfo: Failed to activate \(name)")
        return false
    }

    static func == (lhs: AppInfo, rhs: AppInfo) -> Bool {
        lhs.id == rhs.id
    }
}
