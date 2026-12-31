// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon

struct KeyboardShortcut: Codable, Equatable, Hashable {
    var modifiersRawValue: UInt = 0
    var keyCode: UInt16 = 0
    var displayKey: String = ""
    
    var modifiers: NSEvent.ModifierFlags {
        get { NSEvent.ModifierFlags(rawValue: modifiersRawValue) }
        set { modifiersRawValue = newValue.rawValue }
    }
    
    var isEmpty: Bool { displayKey.isEmpty && modifiersRawValue == 0 }
    
    var displayString: String {
        guard !isEmpty else { return "" }
        return modifiers.symbols + displayKey
    }

    /// Whether a key press is this shortcut. An empty one matches nothing, although its key code is that of the A key.
    func matches(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard !isEmpty else { return false }
        return self.keyCode == keyCode && self.modifiers == modifiers.intersection([.command, .option, .control, .shift])
    }
    
    /// Every recorder handles the same editing keys and accepts the same shortcut candidates.
    enum Recording: Equatable {
        case ignore, cancel, clear, shortcut(KeyboardShortcut)

        init(_ event: NSEvent) {
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if keyCode == kVK_Escape || (modifiers.isEmpty && (keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter)) {
                self = .cancel
                return
            }
            if modifiers.isEmpty, keyCode == kVK_Delete || keyCode == kVK_ForwardDelete {
                self = .clear
                return
            }
            guard !modifiers.isEmpty || functionKeyLabel(for: event) != nil,
                  let characters = event.charactersIgnoringModifiers, !characters.isEmpty else {
                self = .ignore
                return
            }
            self = .shortcut(KeyboardShortcut(
                modifiersRawValue: modifiers.rawValue,
                keyCode: keyCode,
                displayKey: specialKeyLabel(for: event) ?? characters.uppercased()
            ))
        }
    }

    /// AppKit numbers the function key characters consecutively from F1 through F35.
    private static func functionKeyLabel(for event: NSEvent) -> String? {
        let first = NSEvent.SpecialKey.f1.rawValue
        guard let key = event.specialKey, (first...NSEvent.SpecialKey.f35.rawValue).contains(key.rawValue) else { return nil }
        return "F\(key.rawValue - first + 1)"
    }

    static func specialKeyLabel(for event: NSEvent) -> String? {
        switch Int(event.keyCode) {
        case kVK_Delete: "⌫"
        case kVK_ForwardDelete: "⌦"
        case kVK_Return: "↩"
        case kVK_ANSI_KeypadEnter: "⌅"
        case kVK_Space: "Space"
        case kVK_Tab: "⇥"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_DownArrow: "↓"
        case kVK_UpArrow: "↑"
        default: functionKeyLabel(for: event)
        }
    }

    static var empty = KeyboardShortcut()
    
    static var defaultAppLaunch: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = .command
        shortcut.keyCode = UInt16(kVK_ANSI_P)
        shortcut.displayKey = "P"
        return shortcut
    }

    // New-install default: Command + Shift + V (matches Paste; see #186/#184/#169)
    static var defaultAppLaunchForNewInstall: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .shift]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }

    // Existing users keep: queue "paste in order" / link-card paste on Command + Shift + V
    static var defaultQueuePaste: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .shift]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }

    // New-install default: queue "paste in order" gives up Cmd+Shift+V and uses Control + Command + V
    static var defaultQueuePasteForNewInstall: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .control]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }

    static var defaultTypingPaste: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .option]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }
}

extension NSEvent.ModifierFlags {
    /// In the order of the system's menus: ⌃⌥⇧⌘.
    var symbols: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
    
    var carbonModifierFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.command) { flags |= UInt32(cmdKey) }
        if contains(.option) { flags |= UInt32(optionKey) }
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.shift) { flags |= UInt32(shiftKey) }
        return flags
    }

}
