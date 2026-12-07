// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

nonisolated enum SettingsMetrics {
    static let sidebarWidth: CGFloat = 180
    static let sidebarRowHeight: CGFloat = 26
    static let sidebarRowSpacing: CGFloat = 2
    static let sidebarRowRadius: CGFloat = 8
    static let sidebarIconSize: CGFloat = 20
    static let sidebarGroupGap: CGFloat = 14

    static let contentMaxWidth: CGFloat = 720
    static let contentHorizontalPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 24
    static let sectionTitleSpacing: CGFloat = 8
    static let footerSpacing: CGFloat = 7

    static let groupRadius: CGFloat = 12
    static let rowHorizontalPadding: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 10
    static let rowMinHeight: CGFloat = 44
    static let rowSpacing: CGFloat = 12

    static let titleFontSize: CGFloat = 13
    static let subtitleFontSize: CGFloat = 11.5
    static let sectionTitleFontSize: CGFloat = 13
    static let footerFontSize: CGFloat = 11.5

    static let controlHeight: CGFloat = 26
    static let controlRadius: CGFloat = 7
    static let fieldWidth: CGFloat = 220
    static let itemIconSize: CGFloat = 24
    static let headerIconSize: CGFloat = 60
}

/// Motion: short effects with no bounce; repositioning eases in and out.
enum SettingsMotion {
    static let hover = Animation.timingCurve(0.4, 1, 0.6, 1, duration: 0.10)
    static let select = Animation.timingCurve(0, 0.4, 0, 1, duration: 0.16)
    static let reposition = Animation.timingCurve(0.4, 0, 0, 1, duration: 0.34)
    static let flashIn = Animation.timingCurve(0, 0.4, 0, 1, duration: 0.16)
    static let flashOut = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.45)
}
