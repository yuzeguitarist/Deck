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
    var symbols: String {
        var s = ""
        if contains(.command) { s += "⌘" }
        if contains(.option) { s += "⌥" }
        if contains(.control) { s += "⌃" }
        if contains(.shift) { s += "⇧" }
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
