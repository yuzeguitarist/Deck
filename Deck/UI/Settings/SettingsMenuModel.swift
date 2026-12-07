// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine

@MainActor
final class SettingsMenuModel: ObservableObject {
    static let searchPlaceholder = NSLocalizedString("搜索", comment: "Settings menu: search placeholder")

    @Published private(set) var entries: [SettingsMenuEntry]
    let searchable: Bool
    let showsChecks: Bool
    let hasIcons: Bool
    @Published var query = "" {
        didSet {
            highlighted = visibleIndices.first { entries[$0].isSelectable }
            scrollTarget = highlighted
        }
    }
    @Published var highlighted: Int?
    /// Set by keys only, so the list follows the keyboard and never the pointer.
    @Published var scrollTarget: Int?
    var dismiss: () -> Void = {}

    init(entries: [SettingsMenuEntry], searchable: Bool? = nil) {
        self.entries = entries
        let items = entries.filter { $0.kind == .item }
        self.searchable = searchable ?? (items.count > 8)
        self.showsChecks = items.contains { $0.isChecked || $0.keepsMenuOpen }
        self.hasIcons = items.contains { $0.icon != nil }
        let start = entries.firstIndex { $0.isChecked && $0.isSelectable } ?? entries.firstIndex { $0.isSelectable }
        self.highlighted = start
        self.scrollTarget = start
    }

    var visibleIndices: [Int] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return Array(entries.indices) }
        return entries.indices.filter { index in
            let entry = entries[index]
            guard entry.kind == .item else { return false }
            let text = (entry.title + " " + (entry.subtitle ?? "")).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    func choose(_ index: Int) {
        guard entries.indices.contains(index), entries[index].isSelectable else { return }
        let entry = entries[index]
        if entry.keepsMenuOpen {
            entries[index].isChecked.toggle()
            entry.action()
        } else {
            dismiss()
            entry.action()
        }
    }

    func move(_ delta: Int) {
        let selectable = visibleIndices.filter { entries[$0].isSelectable }
        guard !selectable.isEmpty else { return }
        let current = highlighted.flatMap { selectable.firstIndex(of: $0) } ?? (delta > 0 ? -1 : selectable.count)
        highlighted = selectable[min(max(current + delta, 0), selectable.count - 1)]
        scrollTarget = highlighted
    }

    /// Keys reach the menu through the host's monitor: the settings window keeps the keyboard.
    func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else {
            dismiss()
            return false
        }
        switch event.keyCode {
        case 125:
            move(1)
        case 126:
            move(-1)
        case 36, 76:
            if let highlighted { choose(highlighted) }
        case 49 where !searchable:
            if let highlighted { choose(highlighted) }
        case 53, 48:
            dismiss()
        case 51:
            if searchable, !query.isEmpty { query.removeLast() }
        default:
            guard let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else {
                return true
            }
            if searchable {
                query += characters
            } else {
                jump(to: characters)
            }
        }
        return true
    }

    private func jump(to prefix: String) {
        let lowered = prefix.lowercased()
        let order = entries.indices.filter { entries[$0].isSelectable }
        let start = (highlighted.flatMap { order.firstIndex(of: $0) } ?? -1) + 1
        let rotated = Array(order[min(start, order.count)...] + order[..<min(start, order.count)])
        if let next = rotated.first(where: { entries[$0].title.lowercased().hasPrefix(lowered) }) {
            highlighted = next
            scrollTarget = next
        }
    }
}
