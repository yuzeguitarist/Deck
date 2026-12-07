// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

extension DeckDataStore {
    func setPreparingInitialPresentation(_ isPreparing: Bool) {
        guard isPreparingInitialPresentation != isPreparing else { return }
        isPreparingInitialPresentation = isPreparing
    }
    
    func setup() {
        sqlManager.setup()
        Task {
            applyHistoryCount(await readHistoryCount())
            if isPanelActive {
                await loadInitialData()
            }
        }
    }
    
    func reinitializeStorage() {
        cancelInFlightTasksForReset()
        sqlManager.reinitialize()
        Task {
            await loadInitialData()
        }
    }
    
    func getStoragePath() -> String {
        sqlManager.getStorageDirectory()
    }
    
    // MARK: - Data Operations
    
    func loadInitialData(publishesSearchReset: Bool = false) async {
        let startingSearchSerial = searchSerial
        currentPage = 0
        paginationCursor = nil
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        resetSearchCache()

        let pageLimit = initialPresentationPageSize
        var rows: [Row]
        var loaded: [ClipboardItem]
        while true {
            let captureSerial = captureCountRequestSerial
            rows = await sqlManager.fetchListPage(limit: pageLimit, cursor: nil)
            let prepared = await sqlManager.preparePresentationItems(rows)
            guard !Task.isCancelled, searchSerial == startingSearchSerial else { return }
            // A capture or encryption change can invalidate this snapshot during preparation.
            if let prepared, captureCountRequestSerial == captureSerial {
                loaded = prepared
                break
            }
        }
        paginationCursor = sqlManager.cursor(from: rows.last)
        cacheRecentItems(loaded)
        guard isPanelActive else {
            if publishesSearchReset { isLoading = false }
            return
        }

        isLoading = false
        items = loaded
        hasMoreData = rows.count == pageLimit
        hasNewerDataBeforeCurrentWindow = false
        lastChangeType = .reset
        if publishesSearchReset {
            searchPublicationSerial = startingSearchSerial
        }

        let reading = await readHistoryCount(reusingUnchanged: publishesSearchReset)
        guard !Task.isCancelled, searchSerial == startingSearchSerial else { return }
        if applyHistoryCount(reading), isPanelActive, lastChangeType == .reset {
            hasMoreData = reading.count > items.count
        }
    }

    func fetchRecentItems(limit: Int, types: [ClipItemType]) async -> [ClipboardItem] {
        guard limit > 0 else { return [] }

        let source = !recentItemsCache.isEmpty ? recentItemsCache : items
        if !source.isEmpty {
            let filtered = types.isEmpty ? source : source.filter { types.contains($0.itemType) }
            return Array(filtered.prefix(limit))
        }

        var filter: Expression<Bool>?
        if !types.isEmpty {
            let rawTypes = types.map(\.rawValue)
            filter = rawTypes.contains(Col.itemType)
        }

        let rows = await sqlManager.fetchListPage(filter: filter, limit: limit, cursor: nil)
        return await mapRowsToItems(rows)
    }

    /// The most recent history item that iOS sync can pull as plain text (same rules as `IOSSyncService.firstPullableItem`).
    /// SQL filters only by pullable type; whether an item is pullable also depends on the decrypted `searchText`, so keyset pagination pulls batches until a hit or the history is exhausted, so a single `limit` cannot be mistaken for empty.
    func fetchLatestIOSSyncPullableItem() async -> ClipboardItem? {
        await Self.fetchLatestIOSSyncPullableItemFromSQL()
    }

    /// Background pull entry for iOS sync. DB reads still go through the `DeckSQLManager` serial queue; the Row -> ClipboardItem mapping reuses the existing main-actor logic to avoid passing SQLite.Row across actors.
    static func fetchLatestIOSSyncPullableItemFromSQL() async -> ClipboardItem? {
        let types: [ClipItemType] = [.text, .code, .url, .color, .richText]
        let rawTypes = types.map(\.rawValue)
        let filter = rawTypes.contains(Col.itemType)
        let batchSize = 500
        var cursor: DeckSQLManager.RowCursor?
        let sql = DeckSQLManager.shared

        while !Task.isCancelled {
            let rows = await sql.fetchListPage(filter: filter, limit: batchSize, cursor: cursor)
            if rows.isEmpty { break }

            for row in rows {
                guard !Task.isCancelled else { return nil }
                guard let item = sql.rowToClipboardItem(row, loadFullData: false) else { continue }
                if IOSSyncService.isPullableItem(item) {
                    return item
                }
            }

            if rows.count < batchSize { break }

            cursor = sql.cursor(from: rows.last)
            await Task.yield()
        }

        return nil
    }

    /// The most recent history item the unified iOS download entry can pull: text, a single image (restorable bytes), or a single file still on disk.
    static func fetchLatestIOSSyncUnifiedPullableItemFromSQL() async -> ClipboardItem? {
        let types: [ClipItemType] = [.text, .code, .url, .color, .richText, .image, .file]
        let rawTypes = types.map(\.rawValue)
        let filter = rawTypes.contains(Col.itemType)
        let batchSize = 500
        var cursor: DeckSQLManager.RowCursor?
        let sql = DeckSQLManager.shared

        while !Task.isCancelled {
            let rows = await sql.fetchListPage(filter: filter, limit: batchSize, cursor: cursor)
            if rows.isEmpty { break }

            for row in rows {
                guard !Task.isCancelled else { return nil }
                guard let item = sql.rowToClipboardItem(row, loadFullData: false) else { continue }
                if IOSSyncService.isUnifiedPullableItem(item) {
                    return item
                }
            }

            if rows.count < batchSize { break }

            cursor = sql.cursor(from: rows.last)
            await Task.yield()
        }

        return nil
    }

    /// iOS sync push: after the SQL insert finished off the main thread, refresh observable state (does not write to the pasteboard); branch semantics match `insertItem`.
    func applyIOSSyncInsertAfterSave(savedItem: ClipboardItem, shouldSyncToCloud: Bool) async {
        applyHistoryCount(await readHistoryCount())

        if DeckViewModel.shared.isSearching {
            updateRecentItemsCache(with: savedItem)
            recordPresentationLiveInsert(savedItem)
            return
        }

        if !isPanelVisibleOrPresenting {
            updateRecentItemsCache(with: savedItem)
            return
        }

        applyLiveInsert(savedItem)

        if DeckBuildFlags.isCloudSyncCompiledIn,
           DeckUserDefaults.iCloudSyncEnabled && shouldSyncToCloud,
           let itemId = savedItem.id, itemId > 0 {
            Task.detached(priority: .utility) {
                await CloudSyncService.shared.syncItem(id: itemId)
            }
        }
    }

    func fetchItem(uniqueId: String, loadFullData: Bool = true) async -> ClipboardItem? {
        if let cached = items.first(where: { $0.uniqueId == uniqueId }) {
            if loadFullData {
                _ = cached.resolvedData()
            }
            return cached
        }

        guard let row = await sqlManager.fetchRow(uniqueId: uniqueId) else { return nil }
        return sqlManager.rowToClipboardItem(row, loadFullData: loadFullData)
    }

    @discardableResult
    func applyRecentItemsCacheIfNeeded() -> Bool {
        guard !recentItemsCache.isEmpty else { return false }
        let cachedFirstId = recentItemsCache.first?.uniqueId
        let currentFirstId = items.first?.uniqueId
        if items.isEmpty || items.count != recentItemsCache.count || currentFirstId != cachedFirstId {
            items = recentItemsCache
        }
        currentPage = 0
        paginationCursor = sqlManager.cursor(from: recentItemsCache.last)
        hasMoreData = totalCount > recentItemsCache.count || recentItemsCache.count == Const.pageSize
        hasNewerDataBeforeCurrentWindow = false
        lastChangeType = .reset
        return true
    }

    func cacheRecentItems(_ source: [ClipboardItem], limit: Int? = nil) {
        let requestedLimit = limit ?? Const.pageSize
        let safeLimit = max(1, min(requestedLimit, Const.pageSize))
        if source.count > safeLimit {
            recentItemsCache = Array(source.prefix(safeLimit))
        } else {
            recentItemsCache = source
        }
    }

    func updateRecentItemsCache(with item: ClipboardItem) {
        recentItemsCache.removeAll { $0.uniqueId == item.uniqueId }
        recentItemsCache.insert(item, at: 0)
        if recentItemsCache.count > Const.pageSize {
            recentItemsCache = Array(recentItemsCache.prefix(Const.pageSize))
        }
    }
}
