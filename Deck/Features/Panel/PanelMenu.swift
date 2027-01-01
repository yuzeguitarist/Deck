// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Collects the entries of a menu of the panel.
final class PanelMenuList {
    private var collected: [SettingsMenuEntry] = []

    /// Without lines at the ends or two in a row, which are left where a group has no entries.
    var entries: [SettingsMenuEntry] {
        var result: [SettingsMenuEntry] = []
        for entry in collected where entry.kind != .separator || (result.last.map { $0.kind != .separator } ?? false) {
            result.append(entry)
        }
        if result.last?.kind == .separator { result.removeLast() }
        return result
    }

    func add(
        _ title: String, symbol: String? = nil, icon: SettingsMenuIcon? = nil, isEnabled: Bool = true, isDestructive: Bool = false,
        action: @escaping () -> Void
    ) {
        var entry = SettingsMenuEntry.item(title, icon: icon ?? symbol.map(SettingsMenuIcon.symbol), isEnabled: isEnabled, action: action)
        entry.isDestructive = isDestructive
        collected.append(entry)
    }

    func add(_ entry: SettingsMenuEntry) {
        collected.append(entry)
    }

    func addSeparator() {
        collected.append(.separator)
    }

    func addSubmenu(_ title: String, symbol: String, _ list: PanelMenuList) {
        let entries = list.entries
        collected.append(.submenu(title, icon: .symbol(symbol), .entries { entries }))
    }

    /// A submenu whose entries take a while to find, and are looked for when it opens.
    func addSubmenu(_ title: String, symbol: String, _ fill: @escaping (PanelMenuList) -> Void) {
        collected.append(.submenu(title, icon: .symbol(symbol), .entries {
            let list = PanelMenuList()
            fill(list)
            return list.entries
        }))
    }
}

/// Opens the menus of the panel in the look of the app's other menus, at the pointer.
final class PanelMenu {
    static let shared = PanelMenu()
    private static let keysHandler = "panelMenu"
    private let menu = AIChatMenu()
    private var fingers: TouchMonitor?

    private init() {
        menu.onClose = {
            EventDispatcher.shared.unregisterHandler(PanelMenu.keysHandler)
            MainWindowController.existing?.endContextMenuOverlay()
        }
    }

    var isOpen: Bool { menu.isOpen }

    /// Lets a finger that opened a menu in this view go on to an entry.
    func followFingers(on view: NSView) {
        fingers = TouchMonitor.follow(on: view) { [menu, weak view] phase, place in
            if let window = view?.window { menu.follow(phase, at: window.convertPoint(toScreen: place)) }
        }
    }

    func open(_ entries: [SettingsMenuEntry], for event: NSEvent) {
        guard let window = event.window else { return }
        open(entries, at: event.locationInWindow, in: window)
    }

    func open(_ entries: [SettingsMenuEntry], at point: NSPoint, in window: NSWindow) {
        guard !entries.isEmpty else { return }
        menu.close()
        menu.open(entries, at: window.convertPoint(toScreen: point), in: window)
        guard menu.isOpen else { return }
        MainWindowController.existing?.beginContextMenuOverlay()
        // Before the panel's own keys, which would move the selection behind the menu.
        EventDispatcher.shared.registerHandler(matching: .keyDown, key: Self.keysHandler, priority: 10_000) { [menu] event in
            guard menu.isOpen else { return event }
            let before = menu.highlightedTitle
            guard menu.handle(event) else { return event }
            if menu.highlightedTitle != before { Self.announceHighlight(of: menu) }
            return nil
        }
        if NSWorkspace.shared.isVoiceOverEnabled {
            menu.highlightFirst()
            Self.announceHighlight(of: menu)
        }
    }

    /// The menu never has the keyboard, so VoiceOver does not find the entry by itself.
    private static func announceHighlight(of menu: AIChatMenu) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let title = menu.highlightedTitle else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: title, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    func close() {
        menu.close()
    }
}
