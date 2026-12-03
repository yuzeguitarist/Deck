// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum TriggerModifier: String, CaseIterable, Identifiable {
    case option
    case command
    case control
    case shift
    case disabled

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .option:
            return "⌥"
        case .command:
            return "⌘"
        case .control:
            return "⌃"
        case .shift:
            return "⇧"
        case .disabled:
            return "—"
        }
    }

    var localizedName: String {
        switch self {
        case .option:
            return NSLocalizedString("modifier.option", comment: "")
        case .command:
            return NSLocalizedString("modifier.command", comment: "")
        case .control:
            return NSLocalizedString("modifier.control", comment: "")
        case .shift:
            return NSLocalizedString("modifier.shift", comment: "")
        case .disabled:
            return NSLocalizedString("modifier.disabled", comment: "")
        }
    }

    var cgFlag: CGEventFlags {
        switch self {
        case .option:
            return .maskAlternate
        case .command:
            return .maskCommand
        case .control:
            return .maskControl
        case .shift:
            return .maskShift
        case .disabled:
            return []
        }
    }

    func isPressed(in flags: CGEventFlags) -> Bool {
        switch self {
        case .disabled:
            return false
        default:
            return flags.contains(cgFlag)
        }
    }

    func otherModifiersPressed(in flags: CGEventFlags) -> Bool {
        if self == .disabled {
            return false
        }
        let isShift = flags.contains(.maskShift)
        let isControl = flags.contains(.maskControl)
        let isOption = flags.contains(.maskAlternate)
        let isCommand = flags.contains(.maskCommand)

        switch self {
        case .option:
            return isShift || isControl || isCommand
        case .command:
            return isShift || isControl || isOption
        case .control:
            return isShift || isOption || isCommand
        case .shift:
            return isControl || isOption || isCommand
        case .disabled:
            return false
        }
    }
}
