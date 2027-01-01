// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
@preconcurrency import SQLite

extension DeckDataStore {
    func resetSearchCache() {
        searchResultsCache = []
        searchResultOrder = []
        searchTitleOverrides = [:]
        searchTextOverrides = [:]
        isSearchCacheActive = false
        lastSearchContext = nil
        searchCacheCandidateLimit = 0
        searchCacheCanExpand = false
        searchCacheTask?.cancel()
        searchCacheTask = nil
    }

    var searchResultCount: Int {
        searchResultOrder.isEmpty ? searchResultsCache.count : searchResultOrder.count
    }

    var hasMoreSearchData: Bool {
        items.count < searchResultCount || searchCacheCanExpand
    }

    /// Remember hit order and keep only `visible` objects alive.
    func installSearchWindow(_ results: [ClipboardItem], visible: [ClipboardItem]) {
        if !results.isEmpty, results.allSatisfy({ $0.id != nil }) {
            searchResultOrder = results.compactMap(\.id)
            searchResultsCache = visible
        } else {
            searchResultOrder = []
            searchResultsCache = results
        }
    }

    private func applySearchOverrides(_ item: ClipboardItem) {
        guard let id = item.id else { return }
        if let title = searchTitleOverrides[id] {
            item.customTitle = title.value
        }
        if let text = searchTextOverrides[id], item.searchText != text {
            item.searchText = text
        }
    }

    #if DEBUG
    /// How many results the last search or list load logically has.
    func benchmarkLogicalCount() -> Int {
        isSearchCacheActive ? searchResultCount : items.count
    }

    /// One page of the logical result list, without appending it to `items`.
    func benchmarkMaterializeLogicalRange(_ range: Range<Int>) async -> [ClipboardItem] {
        if !searchResultOrder.isEmpty {
            let upper = min(range.upperBound, searchResultOrder.count)
            let lower = min(max(range.lowerBound, 0), upper)
            return await materializeSearchItems(Array(searchResultOrder[lower..<upper]))
        }
        let source = isSearchCacheActive ? searchResultsCache : items
        let upper = min(range.upperBound, source.count)
        let lower = min(max(range.lowerBound, 0), upper)
        return Array(source[lower..<upper])
    }

    #endif

    func materializeSearchItems(_ ids: [Int64]) async -> [ClipboardItem] {
        guard !ids.isEmpty else { return [] }
        var existingById: [Int64: ClipboardItem] = [:]
        existingById.reserveCapacity(items.count + searchResultsCache.count)
        // Populate searchResultsCache first so `items` wins on tie (matches previous lookup order).
        for item in searchResultsCache {
            if let id = item.id, existingById[id] == nil {
                existingById[id] = item
            }
        }
        for item in items {
            if let id = item.id {
                existingById[id] = item
            }
        }

        var ordered: [ClipboardItem] = []
        ordered.reserveCapacity(ids.count)
        var missing: [Int64] = []
        missing.reserveCapacity(ids.count)
        for id in ids {
            if let existing = existingById[id] {
                ordered.append(existing)
            } else {
                missing.append(id)
            }
        }
        if missing.isEmpty {
            return ordered
        }
        let rows = await sqlManager.fetchRowsByIdsUnordered(ids: missing)
        let fetched = await mapRowsToItems(rows)
        var byId: [Int64: ClipboardItem] = [:]
        byId.reserveCapacity(fetched.count)
        for item in fetched {
            if let id = item.id {
                applySearchOverrides(item)
                byId[id] = item
            }
        }
        ordered.removeAll(keepingCapacity: true)
        for id in ids {
            if let existing = existingById[id] ?? byId[id] {
                ordered.append(existing)
            }
        }
        return ordered
    }

    func scheduleSearchMemoryTrim(includesWriterMap: Bool, onlyWhileClosed: Bool = false) {
        if searchMemoryTrimTask == nil || !onlyWhileClosed {
            searchMemoryTrimIsCloseOnly = onlyWhileClosed
        }
        searchWriterMapNeedsTrim = searchWriterMapNeedsTrim || includesWriterMap
        searchMemoryTrimDeadline = .now + .seconds(1)
        guard searchMemoryTrimTask == nil else { return }
        // Keep one sleeper across queries and panel closes.
        searchMemoryTrimTask = Task(priority: .utility) { [weak self] in
            while let deadline = self?.searchMemoryTrimDeadline {
                do {
                    try await Task.sleep(until: deadline, tolerance: .milliseconds(100), clock: .continuous)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                guard self.searchMemoryTrimDeadline == deadline else { continue }
                if self.searchMemoryTrimIsCloseOnly && self.isPanelVisibleOrPresenting {
                    self.cancelCloseOnlySearchMemoryTrim()
                    return
                }
                if self.isLoading || self.isPanelPresenting {
                    self.searchMemoryTrimDeadline = .now + .seconds(1)
                    continue
                }
                self.searchMemoryTrimTask = nil
                self.searchMemoryTrimIsCloseOnly = false
                await self.trimSearchDatabaseMemory()
                return
            }
        }
    }

    func cancelCloseOnlySearchMemoryTrim() {
        guard searchMemoryTrimIsCloseOnly else { return }
        searchMemoryTrimTask?.cancel()
        searchMemoryTrimTask = nil
        searchMemoryTrimIsCloseOnly = false
    }

    func trimSearchDatabaseMemory() async {
        let trimWriter = searchWriterMapNeedsTrim
        searchWriterMapNeedsTrim = false
        await sqlManager.shrinkMemory()
        if trimWriter {
            await sqlManager.bounceWriterMap()
        }
    }

    /// If filtering removes the entire next page, there is no visible row to trigger
    /// another request. Grow the candidate window up to the normal paging limit.
    func searchKeywordWindow(
        _ context: SearchContext, initialLimit: Int, currentOffset: Int, projectFirstPage: Bool
    ) async -> (KeywordResults, Int)? {
        let isExplicitRegex = context.keyword.hasPrefix("/") && context.keyword.hasSuffix("/") && context.keyword.count > 2
        let searchPattern = isExplicitRegex ? String(context.keyword.dropFirst().dropLast()) : context.keyword
        let maxLimit = max(Const.pageSize * 200, 2000)
        let generation = sqlManager.currentStorageGeneration
        let scope = sqlManager.encryptedSearchScope
        var limit = initialLimit
        while !Task.isCancelled {
            guard var matches = await searchKeywordResults(
                keyword: context.keyword,
                searchPattern: searchPattern,
                isExplicitRegex: isExplicitRegex,
                typeFilter: context.typeFilter,
                tagId: context.tagId,
                ruleFilters: context.ruleFilters,
                mode: context.mode,
                candidateLimit: min(limit + 1, maxLimit),
                projectFirstPage: projectFirstPage
            ), isPanelActive, lastSearchContext == context, sqlManager.currentStorageGeneration == generation,
               sqlManager.isEncryptedSearchScopeCurrent(scope) else { return nil }

            if limit >= maxLimit { matches.isCut = false }
            if !matches.isCut || context.ruleFilters.isEmpty || matches.items.count > currentOffset {
                return (matches, limit)
            }
            limit = min(limit * 2, maxLimit)
        }
        return nil
    }

    /// Removing a row can change both the visible prefix and the page still being read.
    /// Read them again together before advancing the cursor or publishing any rows.
    func readSearchPage<Page>(
        _ read: @escaping (DeckDataStore) async -> Page,
        publish: @escaping (DeckDataStore, Page) -> Void
    ) -> Task<Void, Never> {
        let serial = searchSerial
        let storageGeneration = sqlManager.currentStorageGeneration
        let encryptedScope = sqlManager.encryptedSearchScope
        isLoading = true
        return Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.isLoading = false } }
            while !Task.isCancelled && self.isPanelActive {
                let revision = self.historyRemovalSerial
                let page = await read(self)
                #if DEBUG
                await self.benchmarkBeforeSearchPublication?(serial)
                #endif
                guard !Task.isCancelled, self.isPanelActive, self.searchSerial == serial,
                      self.sqlManager.currentStorageGeneration == storageGeneration,
                      self.sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return }
                guard self.historyRemovalSerial == revision else { continue }
                publish(self, page)
                return
            }
        }
    }

    func appendCachedSearchPage() {
        let nextItems = searchResultsCache.dropFirst(items.count).prefix(Const.pageSize)
        if !nextItems.isEmpty {
            currentPage += 1
            items.append(contentsOf: nextItems)
            lastChangeType = .loadMore
        }
        hasMoreData = hasMoreSearchData
    }

    func expandSearchCacheIfNeeded() {
        guard !isLoading else { return }
        guard let context = lastSearchContext else {
            hasMoreData = false
            return
        }

        if context.keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            expandFilteredListCacheIfNeeded(context: context)
            return
        }

        let currentLimit = max(searchCacheCandidateLimit, Const.pageSize * 2)
        let maxLimit = max(Const.pageSize * 200, 2000)
        let nextLimit = min(max(currentLimit * 2, currentLimit + Const.pageSize * 2), maxLimit)

        guard nextLimit > currentLimit else {
            hasMoreData = false
            return
        }

        searchCacheTask?.cancel()
        searchCacheTask = readSearchPage { store in
            await store.searchKeywordWindow(
                context, initialLimit: nextLimit, currentOffset: store.items.count, projectFirstPage: false
            )
        } publish: { store, window in
            guard let (matches, scannedLimit) = window else {
                store.hasMoreData = false
                return
            }

            let results = matches.items.prefix(scannedLimit)
            guard results.count >= store.searchResultCount, results.count > store.items.count else {
                store.hasMoreData = false
                return
            }

            let visibleIDs = Set(store.items.map(\.uniqueId))
            let newResults = results.filter { !visibleIDs.contains($0.uniqueId) }
            let nextItems = Array(newResults.prefix(Const.pageSize))
            store.searchCacheCandidateLimit = scannedLimit
            store.searchCacheCanExpand = matches.isCut
            store.items.append(contentsOf: nextItems)
            store.installSearchWindow(store.items + newResults.dropFirst(nextItems.count), visible: store.items)
            store.hasMoreData = !nextItems.isEmpty && store.hasMoreSearchData
            if !nextItems.isEmpty {
                store.currentPage += 1
            }
            store.lastChangeType = .loadMore
        }
    }

    private func expandFilteredListCacheIfNeeded(context: SearchContext) {
        guard let cursor = paginationCursor else {
            hasMoreData = false
            return
        }

        let scanLimit = max(searchCacheCandidateLimit, max(Const.pageSize * 200, 2000))
        searchCacheTask?.cancel()
        searchCacheTask = readSearchPage { store in
            let rows = await store.sqlManager.fetchListPage(
                filter: store.currentFilter,
                limit: scanLimit,
                cursor: cursor
            )
            let nextCursor = store.sqlManager.cursor(from: rows.last)
            let candidates = await store.mapRowsToItems(rows)
            await store.prepareLanguageRuleCacheIfNeeded(context.ruleFilters, for: candidates)
            return (context.ruleFilters.apply(to: candidates), nextCursor, rows.count == scanLimit)
        } publish: { store, page in
            let (matches, cursor, full) = page
            store.paginationCursor = cursor
            store.searchCacheCanExpand = cursor != nil && full
            store.searchResultsCache.append(contentsOf: matches)
            store.appendCachedSearchPage()
        }
    }

    func mapRowsToItems(_ rows: [Row]) async -> [ClipboardItem] {
        guard !rows.isEmpty else { return [] }
        guard !Task.isCancelled else { return [] }
        return await sqlManager.mapRowsToClipboardItems(rows, loadFullData: false)
    }

    func prepareLanguageRuleCacheIfNeeded(
        _ ruleFilters: SearchRuleFilters,
        for items: [ClipboardItem]
    ) async {
        guard ruleFilters.hasLanguageFilters else { return }
        let candidates = ruleFilters.languageDetectionCandidates(from: items)
        guard !candidates.isEmpty else { return }
        await SearchRuleFilters.prepareLanguageCache(items: candidates, limit: candidates.count)
    }

    func orderedUniqueIdsFromSearchSnapshots(
        query: SearchQuery,
        snapshots: [SearchSnapshot],
        mode: SearchMode
    ) async -> [String] {
        guard !snapshots.isEmpty else { return [] }
        guard !Task.isCancelled else { return [] }
        let lexicalMode: SearchMode = (mode == .semantic) ? .mixed : mode
        let task = Task.detached(priority: .userInitiated) { [snapshots, query, lexicalMode] () -> [String] in
            if Task.isCancelled { return [] }
            return SearchService.shared.searchUniqueIds(query: query, within: snapshots, mode: lexicalMode)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func orderedClipboardItemsForSearch(uniqueIds: [String], rows: [Row]) async -> [ClipboardItem] {
        guard !uniqueIds.isEmpty else { return [] }
        guard !Task.isCancelled else { return [] }
        var rowByUnique: [String: Row] = [:]
        rowByUnique.reserveCapacity(rows.count)
        for row in rows {
            rowByUnique[row[Col.uniqueId]] = row
        }
        let orderedRows = uniqueIds.compactMap { rowByUnique[$0] }
        return await mapRowsToItems(orderedRows)
    }

    func runInMemorySearchRows(
        query: SearchQuery,
        rows: [Row],
        mode: SearchMode
    ) async -> [ClipboardItem] {
        guard !rows.isEmpty else { return [] }
        guard !Task.isCancelled else { return [] }
        let snapshots = await sqlManager.searchSnapshots(from: rows)
        let orderedIds = await orderedUniqueIdsFromSearchSnapshots(
            query: query,
            snapshots: snapshots,
            mode: mode
        )
        return await orderedClipboardItemsForSearch(uniqueIds: orderedIds, rows: rows)
    }
}
