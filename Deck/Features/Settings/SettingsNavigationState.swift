// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Combine
import SwiftUI

struct SettingsAnchorRequest: Equatable {
    let tab: SettingsTab
    let anchor: String
    let token = UUID()
}

/// A page further in from a sidebar page, opened from a row of that page.
enum SettingsSubpage: Hashable {
    case smartRule(UUID?)
    case templateLibrary(UUID)
    case pluginGuide
    case statistics
    case clipboardMigration
}

struct SettingsLocation: Hashable {
    var tab: SettingsTab
    var subpage: SettingsSubpage?
}

enum SettingsSearchItem: Hashable {
    case page(SettingsTab)
    case entry(SettingsSearchEntry)

    var tab: SettingsTab {
        switch self {
        case .page(let tab): return tab
        case .entry(let entry): return entry.tab
        }
    }
}

final class SettingsNavigationState: ObservableObject {
    static let shared = SettingsNavigationState()

    @Published var selectedTab: SettingsTab = .general {
        didSet {
            guard oldValue != selectedTab, !isTraversingHistory else { return }
            backStack.append(SettingsLocation(tab: oldValue, subpage: subpage))
            forwardStack.removeAll()
            subpage = nil
            updateHistoryFlags()
        }
    }

    /// The page further in that is open on the selected tab, if any.
    @Published private(set) var subpage: SettingsSubpage?

    /// Anchor waiting to be consumed by the target page after a search jump
    @Published var pendingAnchor: SettingsAnchorRequest?

    @Published var searchQuery = "" {
        didSet {
            guard oldValue != searchQuery else { return }
            searchResults = SettingsSearchIndex.search(searchQuery)
            highlightedResultIndex = 0
        }
    }

    @Published private(set) var searchResults: [SettingsSearchGroup] = []
    /// Incrementing requests the search field to resign focus
    @Published private(set) var searchBlurRequest = 0
    @Published var highlightedResultIndex = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false

    private var backStack: [SettingsLocation] = []
    private var forwardStack: [SettingsLocation] = []
    private var isTraversingHistory = false

    var location: SettingsLocation {
        SettingsLocation(tab: selectedTab, subpage: subpage)
    }

    var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var flattenedSearchItems: [SettingsSearchItem] {
        searchResults.flatMap { group in
            [SettingsSearchItem.page(group.tab)] + group.entries.map { .entry($0) }
        }
    }

    func requestSearchBlur() {
        searchBlurRequest += 1
    }

    /// Config changes may alter visible search results even when the query is unchanged.
    func refreshSearchResults() {
        searchResults = SettingsSearchIndex.search(searchQuery)
        highlightedResultIndex = min(max(highlightedResultIndex, 0), max(flattenedSearchItems.count - 1, 0))
    }

    func open(_ tab: SettingsTab, anchor: String? = nil) {
        if tab == selectedTab, subpage != nil {
            push(nil)
        }
        selectedTab = tab
        pendingAnchor = anchor.map { SettingsAnchorRequest(tab: tab, anchor: $0) }
    }

    /// Opens a page further in from the selected tab; nil returns to the tab itself.
    func push(_ page: SettingsSubpage?) {
        guard page != subpage else { return }
        backStack.append(location)
        forwardStack.removeAll()
        subpage = page
        updateHistoryFlags()
    }

    func activate(_ item: SettingsSearchItem) {
        if let index = flattenedSearchItems.firstIndex(of: item) {
            highlightedResultIndex = index
        }
        switch item {
        case .page(let tab):
            open(tab)
        case .entry(let entry):
            open(entry.tab, anchor: entry.title)
        }
    }

    func moveSearchHighlight(by offset: Int) {
        let count = flattenedSearchItems.count
        guard count > 0 else { return }
        highlightedResultIndex = min(max(highlightedResultIndex + offset, 0), count - 1)
    }

    func activateHighlightedResult() {
        let items = flattenedSearchItems
        guard items.indices.contains(highlightedResultIndex) else { return }
        activate(items[highlightedResultIndex])
    }

    func goBack() {
        guard let target = backStack.popLast() else { return }
        forwardStack.append(location)
        traverse(to: target)
    }

    func goForward() {
        guard let target = forwardStack.popLast() else { return }
        backStack.append(location)
        traverse(to: target)
    }

    /// Tab, and the arrow keys as in any sidebar, go through the pages. While something is searched for the
    /// arrow keys go through what was found, and in any other field they belong to its text.
    func handleKey(_ event: NSEvent, in window: NSWindow) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty, SettingsMenuHostState.open == nil else { return false }
        if event.keyCode == KeyCode.tab {
            cycleTab(forward: !event.modifierFlags.contains(.shift))
            return true
        }
        let editor = window.firstResponder as? NSTextView
        let isFound = editor?.delegate is NSSearchField && isSearching
        guard editor == nil || isFound, !event.modifierFlags.contains(.shift) else { return false }
        switch event.keyCode {
        case KeyCode.downArrow, KeyCode.upArrow:
            let isDown = event.keyCode == KeyCode.downArrow
            if isFound { moveSearchHighlight(by: isDown ? 1 : -1) } else { cycleTab(forward: isDown) }
            return true
        case KeyCode.return, KeyCode.keypadEnter:
            if isFound { activateHighlightedResult() }
            return isFound
        default:
            return false
        }
    }

    func cycleTab(forward: Bool) {
        let tabs = SettingsTab.allCases
        guard let index = tabs.firstIndex(of: selectedTab) else { return }
        let step = forward ? 1 : -1
        open(tabs[(index + step + tabs.count) % tabs.count])
    }

    private func traverse(to target: SettingsLocation) {
        isTraversingHistory = true
        selectedTab = target.tab
        subpage = target.subpage
        isTraversingHistory = false
        updateHistoryFlags()
    }

    private func updateHistoryFlags() {
        canGoBack = !backStack.isEmpty
        canGoForward = !forwardStack.isEmpty
    }
}

private struct SettingsCurrentPageTabKey: EnvironmentKey {
    static let defaultValue: SettingsTab? = nil
}

extension EnvironmentValues {
    /// Tab that owns the current page, so a page only consumes its own search anchors
    var settingsCurrentPageTab: SettingsTab? {
        get { self[SettingsCurrentPageTabKey.self] }
        set { self[SettingsCurrentPageTabKey.self] = newValue }
    }
}
