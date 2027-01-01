// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckDataStore {
    /// The source fields are immutable. Replace only the rows already on screen or cached.
    func refreshSyncedSources(_ ids: [Int64]) async {
        guard !ids.isEmpty else { return }
        if preparedSnapshot != nil || (preparedTask != nil && !preparedCommittedDuringPresentation) {
            preparedSourceRepairIDs.formUnion(ids)
            retryPreparedPresentation()
        }
        let cached = Dictionary((items + (openingWindow?.items ?? []) + searchResultsCache).compactMap { item in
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
        refresh(&searchResultsCache)
        openingWindow?.update(refresh)
        for id in fresh.keys { SearchService.shared.invalidatePreparedTextCache(for: id) }
    }

    /// Shows clips that another device added, changed or deleted, each at its place in time. The
    /// selection stays where it is. Returns those that it added or changed.
    func showSynced(_ result: DeckSQLManager.SyncResult, sourcesChanged: Bool) async -> [ClipboardItem] {
        guard !result.saved.isEmpty || !result.deleted.isEmpty else { return [] }
        let saved = await fetchItems(ids: result.saved)
        applyHistoryCount(await readHistoryCount())
        removeFromHistory(Set(result.deleted))
        if sourcesChanged || !result.replaced.isEmpty { replaceSnapshots(saved, originals: result.replaced) }
        for item in saved where item.id.map(result.replaced.contains) == true {
            await SmartContentCache.shared.invalidate(id: item.uniqueId)
        }
        placeInHistory(update(with: saved), as: .synced)
        return saved
    }

    /// Gives the items that lists already show their new values, and returns those instead of the
    /// ones just read.
    private func update(with saved: [ClipboardItem]) -> [ClipboardItem] {
        let fresh = Dictionary(saved.map { ($0.uniqueId, $0) }) { first, _ in first }
        var shown = fresh
        for item in (openingWindow?.items ?? []) + searchResultsCache + items {
            guard let new = fresh[item.uniqueId] else { continue }
            if item.customTitle != new.customTitle { item.customTitle = new.customTitle }
            if item.tagId != new.tagId {
                item.updateTag(new.tagId)
                tagRevision &+= 1
            }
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
}
