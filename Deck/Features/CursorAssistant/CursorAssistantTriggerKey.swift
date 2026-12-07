// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum CursorAssistantTriggerKey: String, CaseIterable {
    case shift = "shift"
    case option = "option"
    case control = "control"
    case command = "command"

    var keyCodes: Set<CGKeyCode> {
        switch self {
        case .shift:
            return [56, 60]
        case .option:
            return [58, 61]
        case .control:
            return [59, 62]
        case .command:
            return [55, 54]
        }
    }

    var requiredFlag: CGEventFlags {
        switch self {
        case .shift:
            return .maskShift
        case .option:
            return .maskAlternate
        case .control:
            return .maskControl
        case .command:
            return .maskCommand
        }
    }

    var symbol: String {
        switch self {
        case .shift:
            return "⇧"
        case .option:
            return "⌥"
        case .control:
            return "⌃"
        case .command:
            return "⌘"
        }
    }

    var displayName: String {
        switch self {
        case .shift:
            return NSLocalizedString("Shift", comment: "Shift")
        case .option:
            return NSLocalizedString("Option", comment: "Option")
        case .control:
            return NSLocalizedString("Control", comment: "Control")
        case .command:
            return NSLocalizedString("Command", comment: "Command")
        }
    }
}
