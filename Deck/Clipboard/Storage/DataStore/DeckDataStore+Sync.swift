// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckDataStore {
    /// Shows clips that another device added, changed or deleted, each at its place in time. The
    /// selection stays where it is.
    func showSynced(_ result: DeckSQLManager.SyncResult) async {
        guard !result.saved.isEmpty || !result.deleted.isEmpty else { return }
        let saved = await fetchItems(ids: result.saved)
        applyHistoryCount(await readHistoryCount())
        // A page that is loading now was read before the change.
        for _ in 0..<50 where isLoading { try? await Task.sleep(for: .milliseconds(20)) }

        removeSynced(Set(result.deleted))
        let shown = update(with: saved)
        recentItemsCache = Array(merging(shown, into: recentItemsCache, hasNewer: false, hasOlder: totalCount > recentItemsCache.count)
            .prefix(Const.pageSize))
        guard isPanelVisibleOrPresenting else { return }

        if !isBrowsingFilteredHistory {
            let merged = merging(shown, into: items, hasNewer: hasNewerDataBeforeCurrentWindow, hasOlder: hasMoreData)
            if merged != items {
                markSynced(listWasEmpty: items.isEmpty)
                items = merged
            }
        }
        if isPanelPresenting || isPreparingInitialPresentation || preparedSnapshot != nil { retryPreparedPresentation() }
    }

    private func markSynced(listWasEmpty: Bool) {
        switch lastChangeType {
        case _ where listWasEmpty: lastChangeType = .reset
        case .listTail, .loadPrevious: lastChangeType = .loadPrevious
        default: lastChangeType = .synced
        }
    }

    private func removeSynced(_ ids: Set<Int64>) {
        func isRemoved(_ item: ClipboardItem) -> Bool { item.id.map(ids.contains) ?? false }
        recentItemsCache.removeAll(where: isRemoved)
        presentationLiveInserts.removeAll(where: isRemoved)
        searchResultsCache.removeAll(where: isRemoved)
        searchResultOrder.removeAll(where: ids.contains)
        guard items.contains(where: isRemoved) else { return }
        markSynced(listWasEmpty: false)
        items.removeAll(where: isRemoved)
    }

    /// Gives the items that lists already show their new values, and returns those instead of the
    /// ones just read.
    private func update(with saved: [ClipboardItem]) -> [ClipboardItem] {
        let fresh = Dictionary(saved.map { ($0.uniqueId, $0) }) { first, _ in first }
        var shown = fresh
        for item in recentItemsCache + searchResultsCache + presentationLiveInserts + items {
            guard let new = fresh[item.uniqueId] else { continue }
            if item.customTitle != new.customTitle { item.customTitle = new.customTitle }
            if item.tagId != new.tagId { item.updateTag(new.tagId) }
            if item.timestamp != new.timestamp { item.updateTimestamp(to: new.timestamp) }
            if item.itemType == .image, item.searchText != new.searchText { item.searchText = new.searchText }
            if new.hasRepresentationData, !item.hasRepresentationData, item.id != nil {
                item.storageBinding = sqlManager.currentItemStorageBinding()
                item.mainFlags.insert(.hasDeferredRepresentations)
            }
            SearchService.shared.invalidatePreparedTextCache(for: item.uniqueId)
            if let id = item.id {
                searchTitleOverrides[id] = nil
                searchTextOverrides[id] = nil
            }
            shown[item.uniqueId] = item
        }
        return saved.compactMap { shown[$0.uniqueId] }
    }

    private func merging(_ changed: [ClipboardItem], into list: [ClipboardItem], hasNewer: Bool, hasOlder: Bool) -> [ClipboardItem] {
        var window = HistoryWindow(items: list, hasNewer: hasNewer, hasOlder: hasOlder) { item in
            .init(timestamp: item.timestamp, id: item.id ?? 0)
        }
        changed.forEach { window.put($0) }
        return window.items
    }
}
