// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Shared quick-paste index resolution for HistoryListView and CLI Bridge.

import AppKit
import Foundation

/// Resolves the same 1–9 quick-paste targets as ``HistoryListView`` (⌘1–9, etc.).
@MainActor
enum DeckQuickPasteResolver {

    /// Only a visible panel owns the quick-paste list. Hidden cards can outlive their history snapshot.
    static func displayItemsForQuickPasteResolvingHistory(dataStore: DeckDataStore) async -> [ClipboardItem] {
        let items = if dataStore.isPanelVisibleOrPresenting {
            dataStore.items
        } else {
            await dataStore.fetchRecentItems(limit: Const.pageSize, types: [])
        }
        if PasteQueueService.shared.isQueueMode {
            return items
        }
        guard DeckUserDefaults.contextAwareEnabled else {
            return items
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
            return items
        }
        return ContextAwareService.shared.reorderItems(items, snapshot: snapshot)
    }

    /// Anchor index for ⌘1–9 when queue mode uses "start from the focused card".
    static func quickPasteAnchorIndex(in items: [ClipboardItem], selectedItemId: ClipboardItem.ID?) -> Int {
        guard PasteQueueService.shared.isQueueMode,
              DeckUserDefaults.queueQuickSelectAnchor == .focused else {
            return 0
        }
        return selectedItemId.flatMap { id in
            items.firstIndex { $0.id == id }
        } ?? 0
    }

    /// `number` is 1-based (same as overlay badges).
    static func itemForQuickPasteNumber(
        _ number: Int,
        displayItems: [ClipboardItem],
        selectedItemId: ClipboardItem.ID?
    ) -> ClipboardItem? {
        guard (1...9).contains(number) else { return nil }
        let offset = number - 1
        let anchor = quickPasteAnchorIndex(in: displayItems, selectedItemId: selectedItemId)
        let targetIndex = anchor + offset
        guard displayItems.indices.contains(targetIndex) else { return nil }
        return displayItems[targetIndex]
    }

    /// Badge numbers shown in the history list when holding the quick-paste modifier.
    static func quickPasteNumbers(in items: [ClipboardItem], selectedItemId: ClipboardItem.ID?) -> [ClipboardItem.ID: Int] {
        let anchorIndex = quickPasteAnchorIndex(in: items, selectedItemId: selectedItemId)
        guard items.indices.contains(anchorIndex) else {
            return [:]
        }

        let upperBound = min(anchorIndex + 9, items.count)
        var result: [ClipboardItem.ID: Int] = [:]
        for index in anchorIndex..<upperBound {
            result[items[index].id] = index - anchorIndex + 1
        }
        return result
    }
}
