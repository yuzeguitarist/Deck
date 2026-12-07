// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum SettingsMenuIcon {
    case symbol(String)
    case image(NSImage)
    case asset(String)
}

struct SettingsMenuEntry {
    enum Kind {
        case item
        case header
        case separator
    }

    var kind: Kind
    var title: String
    var subtitle: String?
    var icon: SettingsMenuIcon?
    var isChecked = false
    var isEnabled = true
    var isDestructive = false
    /// Choosing the entry leaves the menu open, for menus that switch several options.
    var keepsMenuOpen = false
    var action: () -> Void = {}

    static func item(
        _ title: String,
        subtitle: String? = nil,
        icon: SettingsMenuIcon? = nil,
        isChecked: Bool = false,
        isEnabled: Bool = true,
        keepsMenuOpen: Bool = false,
        action: @escaping () -> Void
    ) -> SettingsMenuEntry {
        SettingsMenuEntry(
            kind: .item,
            title: title,
            subtitle: subtitle,
            icon: icon,
            isChecked: isChecked,
            isEnabled: isEnabled,
            keepsMenuOpen: keepsMenuOpen,
            action: action
        )
    }

    static func destructive(_ title: String, icon: SettingsMenuIcon? = nil, action: @escaping () -> Void) -> SettingsMenuEntry {
        SettingsMenuEntry(kind: .item, title: title, icon: icon, isDestructive: true, action: action)
    }

    static func header(_ title: String) -> SettingsMenuEntry {
        SettingsMenuEntry(kind: .header, title: title)
    }

    static var separator: SettingsMenuEntry {
        SettingsMenuEntry(kind: .separator, title: "")
    }

    var isSelectable: Bool {
        kind == .item && isEnabled
    }
}
