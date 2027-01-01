// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum SettingsMenuMetrics {
    static let cornerRadius: CGFloat = 20
    static let padding: CGFloat = 6
    static let rowRadius: CGFloat = cornerRadius - padding
    static let rowHeight: CGFloat = 30
    /// Of a menu at the pointer, which has more entries than one at a button.
    static let compactRowHeight: CGFloat = 26
    static let rowWithSubtitleHeight: CGFloat = 44
    static let headerHeight: CGFloat = 26
    static let separatorHeight: CGFloat = 11
    static let rowHorizontalPadding: CGFloat = 11
    static let iconSize: CGFloat = 16
    static let iconSpacing: CGFloat = 9
    static let checkWidth: CGFloat = 12
    static let checkSpacing: CGFloat = 12
    static let chevronWidth: CGFloat = 7
    /// Between a value and the sign that a submenu opens.
    static let valueSpacing: CGFloat = 6
    /// Between the title and the value at the end of the line.
    static let titleSpacing: CGFloat = 24
    /// What is searched for stands on a line of its own above the list.
    static let searchHeight: CGFloat = 38
    /// Room for the scroll bar beside the rows of a list that scrolls.
    static let scrollGutter: CGFloat = 8
    static let fontSize: CGFloat = 13
    static let subtitleFontSize: CGFloat = 11.5
    static let headerFontSize: CGFloat = 11.5
    static let noteFontSize: CGFloat = 12
    /// A note is broken into lines of this width, unless the menu is wider.
    static let noteWidth: CGFloat = 164
    /// A longer menu scrolls even where the window has room for more.
    static let maximumHeight: CGFloat = 480
    static let minimumWidth: CGFloat = 96
    /// What can only be found does not make a menu wider than this.
    static let foundWidth: CGFloat = 260
    /// Space between the button and the menu, and between the menu and the edge of its host.
    static let gap: CGFloat = 4
    static let margin: CGFloat = 8
    /// How long a finger rests on a button to open its menu and go on to an entry.
    static let holdDuration: TimeInterval = 0.2
    /// From the edge of a row to its text.
    static var textInset: CGFloat { padding + rowHorizontalPadding }

    /// The height of an entry in a menu `width` wide.
    static func height(of entry: SettingsMenuEntry, in width: CGFloat, rowHeight: CGFloat = rowHeight) -> CGFloat {
        switch entry.kind {
        case .item:
            return entry.subtitle == nil ? rowHeight : rowWithSubtitleHeight
        case .custom:
            return entry.content?({}).size.height ?? 0
        case .header:
            return headerHeight
        case .separator:
            return separatorHeight
        case .note:
            let column = NSSize(width: width - textInset * 2 - 4, height: .greatestFiniteMagnitude)
            let text = (entry.title as NSString).boundingRect(with: column, options: .usesLineFragmentOrigin, attributes: [.font: NSFont.systemFont(ofSize: noteFontSize)])
            return ceil(text.height) + 14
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
        for entry in model.entries where !entry.isBehind || model.searchable {
            switch entry.kind {
            case .item:
                var row = max(width(entry.title, titleFont), entry.subtitle.map { width($0, subtitleFont) } ?? 0)
                if model.hasIcons { row += iconSize + iconSpacing }
                if entry.submenu != nil {
                    row += titleSpacing + (entry.value.map { width($0, titleFont) + valueSpacing } ?? 0) + chevronWidth
                } else {
                    row += entry.value.map { titleSpacing + width($0, titleFont) } ?? 0
                    if model.showsChecks { row += checkSpacing + checkWidth }
                }
                row += rowHorizontalPadding * 2
                widest = max(widest, entry.isBehind ? min(row, foundWidth) : row)
            case .header:
                widest = max(widest, width(entry.title, headerFont) + rowHorizontalPadding * 2)
            case .note:
                widest = max(widest, noteWidth + rowHorizontalPadding * 2)
            case .custom:
                widest = max(widest, entry.content?({}).size.width ?? 0)
            case .separator:
                break
            }
        }
        if model.searchable {
            let caret: CGFloat = 4
            widest = max(widest, width(SettingsMenuModel.searchPlaceholder, titleFont) + caret + iconSize + iconSpacing + rowHorizontalPadding * 2)
        }
        // SwiftUI draws text a little wider than AppKit measures it.
        let fullWidth = max(widest + padding * 2 + 8, minimumWidth, extra)
        let listHeight = model.entries.reduce(CGFloat(0)) { $0 + ($1.isBehind ? 0 : height(of: $1, in: fullWidth, rowHeight: model.rowHeight)) } + padding * 2
        return CGSize(width: fullWidth, height: listHeight + (model.searchable ? searchHeight : 0))
    }
}
