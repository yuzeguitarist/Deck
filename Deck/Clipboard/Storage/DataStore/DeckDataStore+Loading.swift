// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        NotificationCenter.default.post(name: .historyStorageChanged, object: nil)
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

        let pageLimit = adaptiveInitialPresentationPageSize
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

        // The panel may still hold a search or a page from the middle of history.
        if !recentItemsCache.isEmpty {
            let filtered = types.isEmpty ? recentItemsCache : recentItemsCache.filter { types.contains($0.itemType) }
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

    func fetchItem(uniqueId: String, loadFullData: Bool = true) async -> ClipboardItem? {
        if let cached = items.first(where: { $0.uniqueId == uniqueId }) {
            if loadFullData {
                _ = await SecurityService.prepareKey()
                _ = cached.resolvedData()
            }
            return cached
        }

        guard let row = await sqlManager.fetchRow(uniqueId: uniqueId) else { return nil }
        return await sqlManager.items(from: [row], loadFullData: loadFullData)?.first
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
        hasMoreData = HistoryViewportPagingPolicy.cachedHasMoreData(
            totalCount: totalCount,
            cachedCount: recentItemsCache.count,
            expectedPageSize: adaptiveInitialPresentationPageSize
        )
        hasNewerDataBeforeCurrentWindow = false
        lastChangeType = .reset
        return true
    }

    func cacheRecentItems(_ source: [ClipboardItem], limit: Int? = nil) {
        let maxCacheLimit = max(Const.pageSize, adaptiveInitialPresentationPageSize)
        let requestedLimit = limit ?? maxCacheLimit
        let safeLimit = max(1, min(requestedLimit, maxCacheLimit))
        if source.count > safeLimit {
            recentItemsCache = Array(source.prefix(safeLimit))
        } else {
            recentItemsCache = source
        }
    }

    func updateRecentItemsCache(with item: ClipboardItem) {
        recentItemsCache = Array(merging([item], into: recentItemsCache, hasNewer: false,
                                        hasOlder: !recentItemsCache.isEmpty && totalCount > recentItemsCache.count)
            .prefix(Const.pageSize))
    }
}
