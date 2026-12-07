// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.cursorAssistantEnabled.rawValue, defaultValue: false)
    static var cursorAssistantEnabled: Bool

    /// Trigger key: shift / option / control / command (default shift)
    @UserDefault(key: PrefKey.cursorAssistantTriggerKey.rawValue, defaultValue: "shift")
    static var cursorAssistantTriggerKey: String

    /// Custom trigger shortcut (e.g. Cmd+K); empty means unset
    static var cursorAssistantCustomShortcut: KeyboardShortcut {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.cursorAssistantCustomShortcut.rawValue),
                  let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data) else {
                return .empty
            }
            return shortcut
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: PrefKey.cursorAssistantCustomShortcut.rawValue)
                return
            }
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.cursorAssistantCustomShortcut.rawValue)
            }
        }
    }

    /// Custom trigger word map: [trigger word: [type rawValue]]
    static var cursorAssistantTriggers: [String: [String]] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.cursorAssistantTriggers.rawValue),
                  let triggers = try? JSONDecoder().decode([String: [String]].self, from: data) else {
                return [:]
            }
            return triggers
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.cursorAssistantTriggers.rawValue)
            }
        }
    }

    /// Trigger word to template library binding: [trigger word: library UUID string]
    static var cursorAssistantTemplateBindings: [String: String] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.cursorAssistantTemplateBindings.rawValue),
                  let bindings = try? JSONDecoder().decode([String: String].self, from: data) else {
                return [:]
            }
            return bindings
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.cursorAssistantTemplateBindings.rawValue)
            }
        }
    }
}
