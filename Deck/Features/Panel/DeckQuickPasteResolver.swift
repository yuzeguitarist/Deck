// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Shared quick-paste index resolution for HistoryListView and CLI Bridge.

import AppKit
import Foundation

/// Resolves the same 1–9 quick-paste targets as ``HistoryListView`` (⌘1–9, etc.).
@MainActor
enum DeckQuickPasteResolver {
    private static let numbers = 1...9

    /// The numbers count from where the history begins, behind the Important clips of the panel.
    struct List {
        var items: [ClipboardItem]
        var historyStart = 0
    }

    /// Only a visible panel owns the quick-paste list. Hidden cards can outlive their history snapshot.
    static func resolvingHistory(dataStore: DeckDataStore) async -> List {
        var list: List
        if dataStore.isPanelVisibleOrPresenting {
            list = List(items: dataStore.items, historyStart: dataStore.listWindow.historyStart)
            // Many Important clips can keep the history out of what is loaded.
            if dataStore.listOrder == .importantFirst, dataStore.hasMoreData, list.items.count - list.historyStart < numbers.count {
                list.items = list.items.prefix(list.historyStart) + (await dataStore.fetchHistoryStart(limit: numbers.count))
            }
        } else {
            list = List(items: await dataStore.fetchRecentItems(limit: Const.pageSize, types: []))
        }
        if PasteQueueService.shared.isQueueMode {
            return list
        }
        guard DeckUserDefaults.contextAwareEnabled else {
            return list
        }

        let preApp = MainWindowController.shared.preApp
        let snapshot: ContextAwareService.RankingSnapshot?
        if let preApp, preApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            snapshot = ContextAwareService.shared.primedSnapshot(for: preApp)
                ?? ContextAwareService.shared.makeRankingSnapshot(for: preApp)
        } else {
            snapshot = ContextAwareService.shared.makeRankingSnapshot()
        }

        guard let snapshot else {
            return list
        }
        list.items = ContextAwareService.shared.reorderItems(list.items, from: list.historyStart, snapshot: snapshot)
        return list
    }

    /// Anchor index for ⌘1–9 when queue mode uses "start from the focused card".
    private static func quickPasteAnchorIndex(in list: List, selectedItemId: ClipboardItem.ID?) -> Int {
        guard PasteQueueService.shared.isQueueMode,
              DeckUserDefaults.queueQuickSelectAnchor == .focused else {
            return list.historyStart
        }
        return selectedItemId.flatMap { id in
            list.items.firstIndex { $0.id == id }
        } ?? list.historyStart
    }

    /// `number` is 1-based (same as overlay badges).
    static func itemForQuickPasteNumber(_ number: Int, in list: List, selectedItemId: ClipboardItem.ID?) -> ClipboardItem? {
        guard numbers.contains(number) else { return nil }
        return list.items[safe: quickPasteAnchorIndex(in: list, selectedItemId: selectedItemId) + number - 1]
    }

    /// Badge numbers shown in the history list when holding the quick-paste modifier.
    static func quickPasteNumbers(in list: List, selectedItemId: ClipboardItem.ID?) -> [ClipboardItem.ID: Int] {
        let anchor = quickPasteAnchorIndex(in: list, selectedItemId: selectedItemId)
        var result: [ClipboardItem.ID: Int] = [:]
        for (number, item) in zip(numbers, list.items.dropFirst(anchor)) {
            result[item.id] = number
        }
        return result
    }
}
