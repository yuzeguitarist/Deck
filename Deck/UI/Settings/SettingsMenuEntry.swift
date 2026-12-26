// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

enum SettingsMenuIcon {
    case symbol(String)
    case image(NSImage)
    case asset(String)
    case dot(Color)
}

struct SettingsMenuEntry {
    enum Kind {
        case item
        case header
        case separator
        /// A sentence about the entries below it.
        case note
        /// Something to choose from that is no line of text.
        case custom
    }

    struct Content {
        let view: AnyView
        let size: CGSize
    }

    /// What opens beside an entry. Menus inside the settings window have none.
    enum Submenu {
        case entries(() -> [SettingsMenuEntry])
        /// Something to look at.
        case card(() -> AnyView)
    }

    var kind: Kind
    var title: String
    var subtitle: String?
    /// What is chosen in the submenu, or what the entry is behind, at the end of the line.
    var value: String?
    var icon: SettingsMenuIcon?
    var isChecked = false
    var isEnabled = true
    var isDestructive = false
    /// Choosing the entry leaves the menu open, for menus that switch several options.
    var keepsMenuOpen = false
    var submenu: Submenu?
    /// What the entries of a submenu are found under that has those of the menu as well.
    var searchName: String?
    /// Whether the entry is behind another one and shows up only when it is searched for.
    var isBehind = false
    var action: () -> Void = {}
    /// What a custom entry shows. It is told how to close the menu.
    var content: ((_ close: @escaping () -> Void) -> Content)?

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

    static func submenu(
        _ title: String, value: String? = nil, icon: SettingsMenuIcon? = nil, searchName: String? = nil, _ submenu: Submenu
    ) -> SettingsMenuEntry {
        SettingsMenuEntry(kind: .item, title: title, value: value, icon: icon, submenu: submenu, searchName: searchName)
    }

    static func custom(_ content: @escaping (_ close: @escaping () -> Void) -> Content) -> SettingsMenuEntry {
        SettingsMenuEntry(kind: .custom, title: "", content: content)
    }

    static func note(_ text: String) -> SettingsMenuEntry {
        SettingsMenuEntry(kind: .note, title: text)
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
