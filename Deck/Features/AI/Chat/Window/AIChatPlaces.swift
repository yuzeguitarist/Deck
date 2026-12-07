// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Remembers where the window was left: for every arrangement of displays, and every display in it.
enum AIChatPlaces {
    private static let key = "aiChatWindowPlaces"

    static func placement(on screen: NSScreen) -> AIChatPlacement {
        read()[name(of: screen)] ?? AIChatPlacement(in: screen.visibleFrame)
    }

    static func save(_ placement: AIChatPlacement, on screen: NSScreen) {
        var places = read()
        guard places[name(of: screen)] != placement else { return }
        places[name(of: screen)] = placement
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: key)
    }

    private static func read() -> [String: AIChatPlacement] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: AIChatPlacement].self, from: $0) } ?? [:]
    }

    private static func name(of screen: NSScreen) -> String {
        let arrangement = NSScreen.screens.map { NSStringFromRect($0.frame) }.sorted().joined()
        return NSStringFromRect(screen.frame) + " in " + arrangement
    }
}
