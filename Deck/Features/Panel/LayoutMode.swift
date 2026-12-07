// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum LayoutMode: Int, CaseIterable, Identifiable {
    case horizontal = 0   // Bottom, horizontal (default)
    case vertical  = 1    // Side, vertical

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .horizontal: return NSLocalizedString("横版模式", comment: "Layout mode: Horizontal")
        case .vertical:   return NSLocalizedString("竖版模式", comment: "Layout mode: Vertical")
        }
    }
}

enum VerticalPanelSide: Int, CaseIterable, Identifiable {
    case right = 0
    case left = 1

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .left: return NSLocalizedString("靠左", comment: "Vertical panel side: Left")
        case .right: return NSLocalizedString("靠右", comment: "Vertical panel side: Right")
        }
    }
}
