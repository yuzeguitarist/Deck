// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum SettingsMenuMetrics {
    static let cornerRadius: CGFloat = 12
    static let padding: CGFloat = 5
    static let rowRadius: CGFloat = cornerRadius - padding
    static let rowHeight: CGFloat = 28
    static let rowWithSubtitleHeight: CGFloat = 40
    static let headerHeight: CGFloat = 24
    static let separatorHeight: CGFloat = 9
    static let rowHorizontalPadding: CGFloat = 9
    static let iconSize: CGFloat = 16
    static let iconSpacing: CGFloat = 8
    static let checkWidth: CGFloat = 12
    static let checkSpacing: CGFloat = 10
    /// The search field floats over the top of the list, inset like the rows so its corners
    /// follow the menu's.
    static let searchFieldHeight: CGFloat = 30
    static var searchFieldRadius: CGFloat { cornerRadius - padding }
    /// Between the search field and the first row.
    static let searchGap: CGFloat = 4
    /// Room for the scroll bar beside the rows of a list that scrolls.
    static let scrollGutter: CGFloat = 10
    static let fontSize: CGFloat = 13
    static let subtitleFontSize: CGFloat = 11
    static let headerFontSize: CGFloat = 11
    /// A longer menu scrolls even where the window has room for more.
    static let maximumHeight: CGFloat = 480
    static let minimumWidth: CGFloat = 96
    /// Space between the button and the menu, and between the menu and the edge of its host.
    static let gap: CGFloat = 4
    static let margin: CGFloat = 8
    /// From the edge of a row to its text.
    static var textInset: CGFloat { padding + rowHorizontalPadding }

    static func height(of entry: SettingsMenuEntry) -> CGFloat {
        switch entry.kind {
        case .item:
            return entry.subtitle == nil ? rowHeight : rowWithSubtitleHeight
        case .header:
            return headerHeight
        case .separator:
            return separatorHeight
        }
    }

    /// The size the menu would take to show every entry.
    @MainActor
    static func size(for model: SettingsMenuModel, minimumWidth extra: CGFloat) -> CGSize {
        let titleFont = NSFont.systemFont(ofSize: fontSize)
        let subtitleFont = NSFont.systemFont(ofSize: subtitleFontSize)
        let headerFont = NSFont.systemFont(ofSize: headerFontSize, weight: .semibold)

        func width(_ text: String, _ font: NSFont) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }

        var widest: CGFloat = 0
        for entry in model.entries {
            switch entry.kind {
            case .item:
                var row = max(width(entry.title, titleFont), entry.subtitle.map { width($0, subtitleFont) } ?? 0)
                if model.hasIcons { row += iconSize + iconSpacing }
                // One gap before the check column, plus its own leading padding (see the row view).
                if model.showsChecks { row += checkSpacing + checkWidth }
                widest = max(widest, row + rowHorizontalPadding * 2)
            case .header:
                widest = max(widest, width(entry.title, headerFont) + rowHorizontalPadding * 2)
            case .separator:
                break
            }
        }
        if model.searchable {
            let caret: CGFloat = 4
            widest = max(widest, width(SettingsMenuModel.searchPlaceholder, titleFont) + caret + iconSize + iconSpacing + rowHorizontalPadding * 2)
        }
        // SwiftUI draws text a little wider than AppKit measures it.
        let contentWidth = widest + padding * 2 + 8
        let listHeight = model.entries.reduce(CGFloat(0)) { $0 + height(of: $1) } + padding * 2
        let searchHeight = model.searchable ? searchFieldHeight + searchGap : 0
        return CGSize(width: max(contentWidth, minimumWidth, extra), height: listHeight + searchHeight)
    }
}
