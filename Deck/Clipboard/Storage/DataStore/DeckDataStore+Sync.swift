// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckDataStore {
    /// The source fields are immutable. Replace only the rows already on screen or cached.
    func refreshSyncedSources(_ ids: [Int64]) async {
        guard !ids.isEmpty else { return }
        if preparedSnapshot != nil || (preparedTask != nil && !preparedCommittedDuringPresentation) {
            preparedSourceRepairIDs.formUnion(ids)
            retryPreparedPresentation()
        }
        let cached = Dictionary((items + recentItemsCache + searchResultsCache + presentationLiveInserts).compactMap { item in
            item.id.map { ($0, item) }
        }) { first, _ in first }
        let saved = await fetchItems(ids: ids.filter { cached[$0] != nil })
        // This repair changes only the source. Keep edits made while the database read was in flight.
        for new in saved {
            guard let id = new.id, let live = cached[id], live.uniqueId == new.uniqueId else { continue }
            new.customTitle = live.customTitle
            new.updateTag(live.tagId)
            new.updateTimestamp(to: live.timestamp)
        }
        replaceSnapshots(saved)
    }

    /// Sources and original data are immutable on an item. Every loaded copy needs the new snapshot.
    private func replaceSnapshots(_ saved: [ClipboardItem], originals: Set<Int64> = []) {
        guard !saved.isEmpty else { return }
        let fresh = Dictionary(saved.map { ($0.uniqueId, $0) }) { first, _ in first }
        func refresh(_ list: inout [ClipboardItem]) {
            for index in list.indices {
                let item = list[index]
                guard let id = item.id, let new = fresh[item.uniqueId], new.id == id else { continue }
                let sourceChanged = (new.appName != item.appName || new.appPath != item.appPath)
                    && SyncSource(name: item.appName, path: item.appPath).canReplace
                if originals.contains(id) || sourceChanged {
                    list[index] = new
                }
            }
        }
        lastChangeType = .update
        refresh(&items)
        refresh(&recentItemsCache)
        refresh(&searchResultsCache)
        refresh(&presentationLiveInserts)
        for id in fresh.keys { SearchService.shared.invalidatePreparedTextCache(for: id) }
    }

    /// Shows clips that another device added, changed or deleted, each at its place in time. The
    /// selection stays where it is.
    func showSynced(_ result: DeckSQLManager.SyncResult, sourcesChanged: Bool) async {
        guard !result.saved.isEmpty || !result.deleted.isEmpty else { return }
        let saved = await fetchItems(ids: result.saved)
        applyHistoryCount(await readHistoryCount())
        // A page that is loading now was read before the change.
        for _ in 0..<50 where isLoading { try? await Task.sleep(for: .milliseconds(20)) }

        if result.deleted.isEmpty {
            if isPanelPresenting || isPreparingInitialPresentation || preparedSnapshot != nil {
                retryPreparedPresentation()
            }
        } else {
            removeFromHistory(Set(result.deleted))
        }
        if sourcesChanged || !result.replaced.isEmpty { replaceSnapshots(saved, originals: result.replaced) }
        for item in saved where item.id.map(result.replaced.contains) == true {
            await SmartContentCache.shared.invalidate(id: item.uniqueId)
        }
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
    }

    private func markSynced(listWasEmpty: Bool) {
        switch lastChangeType {
        case _ where listWasEmpty: lastChangeType = .reset
        case .listTail, .loadPrevious: lastChangeType = .loadPrevious
        default: lastChangeType = .synced
        }
    }

    func removeFromHistory(_ ids: Set<Int64>, localChange: ChangeType? = nil) {
        guard !ids.isEmpty else { return }
        historyRemovalSerial &+= 1
        func isRemoved(_ item: ClipboardItem) -> Bool { item.id.map(ids.contains) ?? false }
        recentItemsCache.removeAll(where: isRemoved)
        presentationLiveInserts.removeAll(where: isRemoved)
        searchResultsCache.removeAll(where: isRemoved)
        searchResultOrder.removeAll(where: ids.contains)
        for id in ids {
            searchTitleOverrides[id] = nil
            searchTextOverrides[id] = nil
        }
        if preparedSnapshot != nil || (preparedTask != nil && !preparedCommittedDuringPresentation) {
            retryPreparedPresentation()
        }
        guard items.contains(where: isRemoved) else { return }
        if let localChange { lastChangeType = localChange }
        else { markSynced(listWasEmpty: false) }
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

    func merging(_ changed: [ClipboardItem], into list: [ClipboardItem], hasNewer: Bool, hasOlder: Bool) -> [ClipboardItem] {
        var window = HistoryWindow(items: list, hasNewer: hasNewer, hasOlder: hasOlder) { item in
            .init(timestamp: item.timestamp, id: item.id ?? 0)
        }
        changed.forEach { window.put($0) }
        return window.items
    }
}
