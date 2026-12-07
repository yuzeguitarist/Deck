// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum QuickPasteNumberModifier: String, CaseIterable, Identifiable {
    case command = "command"
    case option = "option"
    case control = "control"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .command: return "⌘"
        case .option: return "⌥"
        case .control: return "⌃"
        }
    }

    var displayName: String {
        switch self {
        case .command:
            return NSLocalizedString("Command ⌘", comment: "Quick paste number modifier: Command")
        case .option:
            return NSLocalizedString("Option ⌥", comment: "Quick paste number modifier: Option")
        case .control:
            return NSLocalizedString("Control ⌃", comment: "Quick paste number modifier: Control")
        }
    }
}

enum QueueQuickSelectAnchor: String, CaseIterable, Identifiable {
    case leftmost = "leftmost"
    case focused = "focused"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .leftmost:
            return NSLocalizedString("最左侧卡片", comment: "Queue quick select anchor: leftmost card")
        case .focused:
            return NSLocalizedString("当前聚焦卡片", comment: "Queue quick select anchor: focused card")
        }
    }
}
