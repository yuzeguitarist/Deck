// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine

@MainActor
final class SettingsMenuModel: ObservableObject {
    static let searchPlaceholder = NSLocalizedString("搜索", comment: "Settings menu: search placeholder")

    @Published private(set) var entries: [SettingsMenuEntry]
    let searchable: Bool
    let showsChecks: Bool
    let hasIcons: Bool
    let rowHeight: CGFloat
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
    /// Takes the pointer's coming to an entry. Without it the entry is highlighted, whatever the pointer is on its way to.
    var onPointer: ((Int) -> Void)?
    /// Opens what an entry with a submenu leads to.
    var onSubmenu: ((Int) -> Void)?
    /// Lies behind the entries, from the first to the last.
    weak var rows: NSView?
    /// Takes what a finger on the entries does, for a menu that has others beside it. Places are on the screen.
    var onFinger: ((TouchDrag.Phase, CGPoint) -> Void)?
    private var touched: Int?
    /// Where the entries with submenus are.
    let anchors = NSMapTable<NSNumber, NSView>.strongToWeakObjects()

    init(entries shown: [SettingsMenuEntry], searchable: Bool? = nil, rowHeight: CGFloat = SettingsMenuMetrics.rowHeight) {
        let entries = searchable == false ? shown : shown + Self.entries(behind: shown)
        self.entries = entries
        self.rowHeight = rowHeight
        let items = entries.filter { $0.kind == .item }
        self.searchable = searchable ?? (items.filter { !$0.isBehind }.count > 8)
        self.showsChecks = items.contains { $0.isChecked || $0.keepsMenuOpen }
        self.hasIcons = items.contains { $0.icon != nil }
        let start = shown.firstIndex { $0.isChecked && $0.isSelectable } ?? shown.firstIndex { $0.isSelectable }
        self.highlighted = start
        self.scrollTarget = start
    }

    /// What the submenus hold, for the search, each entry with the name of what it is behind.
    private static func entries(behind shown: [SettingsMenuEntry]) -> [SettingsMenuEntry] {
        shown.flatMap { entry -> [SettingsMenuEntry] in
            guard case .entries(let make)? = entry.submenu else { return [] }
            let others = make().filter { item in
                item.kind == .item && (entry.searchName == nil || !shown.contains { $0.submenu == nil && $0.title == item.title })
            }
            return others.map { item in
                var item = item
                item.value = entry.searchName ?? entry.title
                item.isBehind = true
                return item
            }
        }
    }

    /// Every entry that shows, or those with all the words that are searched for. What leads to a
    /// submenu makes way for what is in it, and that comes first which is behind what was named.
    var visibleIndices: [Int] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return entries.indices.filter { !entries[$0].isBehind } }
        let found = entries.indices.filter { index in
            let entry = entries[index]
            if case .entries? = entry.submenu { return false }
            guard entry.kind == .item else { return false }
            let text = [entry.title, entry.subtitle, entry.value].compactMap { $0 }.joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        func rank(_ index: Int) -> Int {
            guard entries[index].isBehind else { return 0 }
            let value = entries[index].value?.lowercased() ?? ""
            return words.contains(where: value.contains) ? 1 : 2
        }
        return found.sorted { (rank($0), $0) < (rank($1), $1) }
    }

    func choose(_ index: Int) {
        guard entries.indices.contains(index), entries[index].isSelectable else { return }
        let entry = entries[index]
        if entry.submenu != nil {
            onSubmenu?(index)
        } else if entry.keepsMenuOpen {
            entries[index].isChecked.toggle()
            entry.action()
        } else {
            dismiss()
            entry.action()
        }
    }

    func pointerEntered(_ index: Int) {
        guard entries[index].isSelectable else { return }
        if let onPointer { onPointer(index) } else { highlighted = index }
    }

    // MARK: - Fingers

    /// The entry at a place in the window.
    func entry(at place: NSPoint) -> Int? {
        guard let rows, rows.shows(place) else { return nil }
        var depth = rows.convert(place, from: nil).y - SettingsMenuMetrics.padding
        for index in visibleIndices where depth >= 0 {
            let height = SettingsMenuMetrics.height(of: entries[index], in: rows.bounds.width, rowHeight: rowHeight)
            if depth < height { return entries[index].isSelectable ? index : nil }
            depth -= height
        }
        return nil
    }

    /// The entry under a finger is highlighted, and chosen when the finger leaves.
    func follow(_ phase: TouchDrag.Phase, at place: CGPoint) {
        if let onFinger { return onFinger(phase, place) }
        switch phase {
        case .began, .moved:
            let entry = rows?.window.flatMap { self.entry(at: $0.convertPoint(fromScreen: place)) }
            guard entry != touched else { return }
            touched = entry
            highlighted = entry
        case .ended:
            defer { touched = nil }
            if let touched { choose(touched) }
        case .cancelled:
            touched = nil
        }
    }

    // MARK: - Keys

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
        let order = visibleIndices.filter { entries[$0].isSelectable }
        let start = (highlighted.flatMap { order.firstIndex(of: $0) } ?? -1) + 1
        let rotated = Array(order[min(start, order.count)...] + order[..<min(start, order.count)])
        if let next = rotated.first(where: { entries[$0].title.lowercased().hasPrefix(lowered) }) {
            highlighted = next
            scrollTarget = next
        }
    }
}
