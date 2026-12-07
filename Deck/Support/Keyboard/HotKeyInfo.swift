// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct HotKeyInfo: Codable, Identifiable, Equatable {
    let key: String
    let shortcut: KeyboardShortcut
    let isEnabled: Bool
    let isGlobal: Bool
    
    var id: String { key }
    
    init(key: String, shortcut: KeyboardShortcut, isEnabled: Bool = true, isGlobal: Bool = true) {
        self.key = key
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.isGlobal = isGlobal
    }
    
    var displayText: String { shortcut.displayString }
    var carbonModifierFlags: UInt32 { shortcut.modifiers.carbonModifierFlags }
}
