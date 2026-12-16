// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.typingPasteEnabled.rawValue, defaultValue: true)
    static var typingPasteEnabled: Bool

    static var typingPasteShortcut: KeyboardShortcut {
        get {
            guard let data = storage.data(forKey: PrefKey.typingPasteShortcut.rawValue),
                  let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data),
                  !shortcut.isEmpty else {
                return .defaultTypingPaste
            }
            return shortcut
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                storage.set(data, forKey: PrefKey.typingPasteShortcut.rawValue)
            }
        }
    }

    static var hasQueuePasteShortcutPreference: Bool {
        storage.object(forKey: PrefKey.queuePasteShortcut.rawValue) != nil
    }

    /// Shortcut for queue "paste in sequence" / link-card paste. Defaults to Cmd+Shift+V when unset; empty disables it.
    static var queuePasteShortcut: KeyboardShortcut {
        get {
            guard let data = storage.data(forKey: PrefKey.queuePasteShortcut.rawValue) else {
                return .defaultQueuePaste
            }
            return (try? JSONDecoder().decode(KeyboardShortcut.self, from: data)) ?? .defaultQueuePaste
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                storage.set(data, forKey: PrefKey.queuePasteShortcut.rawValue)
            }
        }
    }

    /// Whether Cmd+V (and Option+Shift+Cmd+V for plain text) pastes from an active non-empty Paste Stack.
    @UserDefault(key: PrefKey.pasteStackInterceptsCommandV.rawValue, defaultValue: true)
    static var pasteStackInterceptsCommandV: Bool

    /// Persisted Paste Stack ordering (`oldestFirst` FIFO by default, or `newestFirst` LIFO).
    static var pasteStackOrder: PasteStackOrder {
        get {
            guard let raw = storage.string(forKey: PrefKey.pasteStackOrder.rawValue),
                  let order = PasteStackOrder(rawValue: raw) else {
                return .oldestFirst
            }
            return order
        }
        set {
            storage.set(newValue.rawValue, forKey: PrefKey.pasteStackOrder.rawValue)
        }
    }

    /// Where the capsule was put, or nil. Left of the main screen and below it the numbers are negative.
    static var pasteQueueHUDPosition: CGPoint? {
        get {
            guard let x = storage.object(forKey: PrefKey.pasteQueueHUDPositionX.rawValue) as? Double,
                  let y = storage.object(forKey: PrefKey.pasteQueueHUDPositionY.rawValue) as? Double else {
                return nil
            }
            return CGPoint(x: x, y: y)
        }
        set {
            storage.set(newValue.map { Double($0.x) }, forKey: PrefKey.pasteQueueHUDPositionX.rawValue)
            storage.set(newValue.map { Double($0.y) }, forKey: PrefKey.pasteQueueHUDPositionY.rawValue)
        }
    }
}
