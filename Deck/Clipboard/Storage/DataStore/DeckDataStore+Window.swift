// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The list of the panel is a window of the history. Everything that opens it, reads on at its ends or changes
/// a clip comes through here, and the places of `listOrder` decide the rest.
extension DeckDataStore {
    var listWindow: HistoryWindow<ClipboardItem> {
        HistoryWindow(items: items, hasNewer: hasNewerDataBeforeCurrentWindow, hasOlder: hasMoreData, place: place(of:))
    }

    func place(of item: ClipboardItem) -> HistoryPlace {
        item.id.flatMap { heldPlaces[$0] } ?? listOrder.place(item)
    }

    private func historyWindow(_ items: [ClipboardItem], hasNewer: Bool, hasOlder: Bool) -> HistoryWindow<ClipboardItem> {
        HistoryWindow(items: items, hasNewer: hasNewer, hasOlder: hasOlder, place: HistoryOrder.importantFirst.place)
    }

    // MARK: - Opening

    var listSource: PreparedSnapshot.Source {
        .init(storageGeneration: sqlManager.currentStorageGeneration, encryptedScope: sqlManager.encryptedSearchScope, revision: historyRevision)
    }

    /// The history as the panel opens with it, read again until nothing changes meanwhile.
    func readOpeningWindow(limit: Int) async -> HistoryWindow<ClipboardItem>? {
        while !Task.isCancelled {
            let source = listSource
            let page = await sqlManager.fetchOpeningWindow(in: .importantFirst, limit: limit)
            let items = await sqlManager.preparePresentationItems(page.rows)
            guard !Task.isCancelled else { return nil }
            if let items, listSource == source {
                return historyWindow(items, hasNewer: page.hasNewer, hasOlder: page.hasOlder)
            }
        }
        return nil
    }

    /// The first clips behind the Important ones, whether or not the list reaches them.
    func fetchHistoryStart(limit: Int) async -> [ClipboardItem] {
        await mapRowsToItems(await sqlManager.fetchListPage(in: .importantFirst, limit: limit, cursor: HistoryPlace(timestamp: .max, id: .max)))
    }

    /// Replaces the list with a window of the whole history.
    func showHistory(_ window: HistoryWindow<ClipboardItem>?, as change: ChangeType = .reset) {
        beginList(in: .importantFirst)
        currentPage = 0
        paginationCursor = nil
        show(window ?? historyWindow([], hasNewer: false, hasOlder: false), as: change)
    }

    /// Call it when another list takes the place of the one that is shown.
    func beginList(in order: HistoryOrder, atOldest: Bool = false) {
        listOrder = order
        startsAtOldest = atOldest
        heldPlaces.removeAll()
    }

    private func show(_ window: HistoryWindow<ClipboardItem>, as change: ChangeType) {
        lastChangeType = change
        if !items.elementsEqual(window.items, by: ===) {
            // The same clips as new objects are equal. Without being told, the panel would take them for a change
            // only with the next key, and go back to where the list opens.
            withMutation(keyPath: \.items) { items = window.items }
        }
        hasNewerDataBeforeCurrentWindow = window.hasNewer
        hasMoreData = window.hasOlder
    }

    // MARK: - Changes

    /// Call it once the database has the change, so that whatever is read afterwards has it too.
    func historyDidChange() {
        historyRevision &+= 1
        if preparedSnapshot != nil { retryPreparedPresentation() }
    }

    /// Puts clips where they belong now, whether or not they were loaded.
    func placeInHistory(_ changed: [ClipboardItem], as change: ChangeType) {
        historyDidChange()
        changeOpeningWindow { window in changed.count { !window.put($0) } == 0 }
        guard isPanelVisibleOrPresenting, !isBrowsingFilteredHistory else { return }
        for id in changed.compactMap(\.id) { heldPlaces[id] = nil }
        var window = listWindow
        changed.forEach { window.put($0) }
        guard !items.elementsEqual(window.items, by: ===) else { return }
        show(window, as: items.isEmpty ? .reset : change)
    }

    /// Shows a clip that was just saved. Unless the list keeps its position, it opens anew at its newest clip.
    func insertIntoHistory(_ saved: ClipboardItem) {
        historyDidChange()
        changeOpeningWindow { $0.put(saved) }
        guard isPanelVisibleOrPresenting, !isBrowsingFilteredHistory else { return }
        if let id = saved.id { heldPlaces[id] = nil }
        var window = listWindow
        let opens = window.put(saved) && !keepsListPosition
        if opens {
            window.narrow(to: Const.pageSize)
            currentPage = 0
        }
        show(window, as: opens ? .reset : .update)
    }

    /// Brings deleted clips back, also beyond an end of the window that has grown over their place.
    func restoreToHistory(_ restored: [ClipboardItem], at edges: HistoryWindow<ClipboardItem>.Edges?) {
        historyDidChange()
        changeOpeningWindow { window in restored.count { !window.put($0) } == 0 }
        guard isPanelActive, !isBrowsingFilteredHistory else { return }
        var window = listWindow
        window.restore(restored, at: edges)
        show(window, as: .update)
    }

    /// A clip that was used is the newest now. In the list it stays where it is until the database knows that, while
    /// the list must not move, and when its new place is not loaded.
    func recordPaste(_ item: ClipboardItem) {
        guard let row = item.historyRowID, row.storageGeneration == sqlManager.currentStorageGeneration else { return }
        func isUsed(_ other: ClipboardItem) -> Bool { other.id == row.id && other.uniqueId == item.uniqueId }
        func setTime(_ timestamp: Int64) {
            if let shown = items.first(where: isUsed) { heldPlaces[row.id] = place(of: shown) }
            item.updateTimestamp(to: timestamp)
            forEachLoadedItem(id: row.id) { copy in
                if isUsed(copy) { copy.updateTimestamp(to: timestamp) }
            }
        }
        setTime(Int64(Date().timeIntervalSince1970))
        UnfinishedWork.begin()
        sqlManager.recordPasteTimestamp(row: row, uniqueId: item.uniqueId, timestamp: item.timestamp) { [self] stored in
            Task {
                defer { UnfinishedWork.end() }
                guard row.storageGeneration == sqlManager.currentStorageGeneration else { return }
                if let stored { setTime(stored) }
                guard let shown = items.first(where: isUsed) else {
                    heldPlaces[row.id] = nil
                    // A detached clip carries the old payload, not necessarily the row's current metadata.
                    var current = openingWindow?.items.filter(isUsed) ?? []
                    if current.isEmpty { current = await fetchItems(ids: [row.id]) }
                    return placeInHistory(current, as: .update)
                }
                historyDidChange()
                changeOpeningWindow { $0.put(shown) }
                let held = heldPlaces.removeValue(forKey: row.id)
                var window = listWindow
                if !keepsListPosition, window.put(shown) {
                    show(window, as: .reset)
                } else {
                    heldPlaces[row.id] = held
                }
            }
        }
    }

    func removeFromHistory(_ ids: Set<Int64>, localChange: ChangeType? = nil) {
        guard !ids.isEmpty else { return }
        historyRemovalSerial &+= 1
        historyDidChange()
        changeOpeningWindow { !$0.remove(ids) }
        searchResultsCache.removeAll { $0.id.map(ids.contains) ?? false }
        searchResultOrder.removeAll(where: ids.contains)
        for id in ids {
            searchTitleOverrides[id] = nil
            searchTextOverrides[id] = nil
        }
        var window = listWindow
        if window.remove(ids) { show(window, as: localChange ?? .synced) }
    }

    /// `change` returns whether the window still has all that it can know. Once a clip has left a window that does
    /// not reach the front, only the database knows whether an Important clip beyond it is the newest now.
    func changeOpeningWindow(_ change: (inout HistoryWindow<ClipboardItem>) -> Bool) {
        guard var window = openingWindow else { return }
        let isWhole = change(&window) || !window.hasNewer
        window.narrow(to: Const.pageSize)
        openingWindow = isWhole && !(window.items.isEmpty && window.hasOlder) ? window : nil
    }
}
