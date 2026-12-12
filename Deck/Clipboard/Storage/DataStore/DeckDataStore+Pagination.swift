// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
@preconcurrency import SQLite

extension DeckDataStore {
    func loadNextPage() {
        guard !isLoading else { return }
        guard isPanelActive else { return }

        if isSearchCacheActive {
            let currentOffset = items.count
            let total = searchResultCount
            guard currentOffset < total else {
                expandSearchCacheIfNeeded(currentOffset: currentOffset)
                return
            }

            if searchResultOrder.isEmpty {
                isLoading = true
                defer { isLoading = false }

                currentPage += 1

                let nextItems = Array(searchResultsCache.dropFirst(currentOffset).prefix(Const.pageSize))
                guard !nextItems.isEmpty else {
                    hasMoreData = false
                    return
                }

                items.append(contentsOf: nextItems)
                hasMoreData = hasMoreSearchData
                lastChangeType = .loadMore
                return
            }

            let end = min(currentOffset + Const.pageSize, searchResultOrder.count)
            let ids = Array(searchResultOrder[currentOffset..<end])
            let storageGeneration = sqlManager.currentStorageGeneration
            let encryptedScope = sqlManager.encryptedSearchScope
            isLoading = true
            paginationTask?.cancel()
            paginationTask = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { self.isLoading = false } }
                let nextItems = await self.materializeSearchItems(ids)
                guard !Task.isCancelled, self.isPanelActive,
                      self.sqlManager.currentStorageGeneration == storageGeneration,
                      self.sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return }
                let loadedIDs = Set(nextItems.compactMap(\.id))
                let missingIDs = Set(ids).subtracting(loadedIDs)
                self.searchResultOrder.removeAll { missingIDs.contains($0) }
                guard !nextItems.isEmpty else {
                    self.hasMoreData = self.hasMoreSearchData
                    return
                }
                self.currentPage += 1
                self.items.append(contentsOf: nextItems)
                self.searchResultsCache.append(contentsOf: nextItems)
                self.hasMoreData = self.hasMoreSearchData
                self.lastChangeType = .loadMore
            }
            return
        }

        guard hasMoreData else { return }
        
        let filter = isFiltered ? currentFilter : nil
        
        paginationTask?.cancel()
        isLoading = true
        paginationTask = Task { [weak self] in
            guard let self else { return }
            self.isLoading = true
            defer {
                if !Task.isCancelled {
                    self.isLoading = false
                    #if DEBUG
                    self.historyLoadGeneration &+= 1
                    #endif
                }
            }
            
            let nextPage = self.currentPage + 1
            self.currentPage = nextPage

            // Key optimization: keyset (cursor-based) pagination, avoiding the scan-and-discard cost of OFFSET on large tables
            let cursor = self.paginationCursor

            let rows: [Row]
            if let filter = filter {
                rows = await sqlManager.fetchListPage(
                    filter: filter,
                    limit: Const.pageSize,
                    cursor: cursor
                )
            } else {
                rows = await sqlManager.fetchListPage(
                    limit: Const.pageSize,
                    cursor: cursor
                )
            }

            // Advance the cursor from the DB rows (not from in-memory filtered results, which could repeat or loop forever)
            let nextCursor = sqlManager.cursor(from: rows.last)
            var newItems = await self.mapRowsToItems(rows)

            guard !Task.isCancelled else { return }
            guard isPanelActive else { return }
            guard !newItems.isEmpty else {
                hasMoreData = false
                return
            }

            paginationCursor = nextCursor
            let fetchedCount = rows.count
            if !currentRuleFilters.isEmpty {
                newItems = currentRuleFilters.apply(to: newItems)
            }

            items.append(contentsOf: newItems)
            if items.count > Const.pageSize * 2 {
                let keepStart = max(0, items.count - Const.pageSize * 2)
                evictOffWindowPayloads(keeping: keepStart..<items.count, padding: 0)
            }
            hasMoreData = fetchedCount == Const.pageSize
            lastChangeType = .loadMore
        }
    }

    /// `Ctrl+E` replaces the list window with the oldest page; when the user scrolls back, newer records
    /// must be restored page by page from in front of the current window, rather than letting the ScrollView first reveal the survey card to the left of the window.
    @discardableResult
    func loadNewerPageBeforeCurrentWindow() async -> Bool {
        guard !isLoading else { return false }
        guard isPanelActive else { return false }
        guard hasNewerDataBeforeCurrentWindow else { return false }
        let pageSearchSerial = searchSerial
        guard let firstItem = items.first else {
            hasNewerDataBeforeCurrentWindow = false
            return false
        }

        if isSearchCacheActive {
            let storageGeneration = sqlManager.currentStorageGeneration
            let encryptedScope = sqlManager.encryptedSearchScope
            let firstIndex: Int?
            if searchResultOrder.isEmpty {
                firstIndex = searchResultsCache.firstIndex(where: { $0.uniqueId == firstItem.uniqueId })
            } else if let firstId = firstItem.id {
                firstIndex = searchResultOrder.firstIndex(of: firstId)
            } else {
                firstIndex = nil
            }
            guard let firstIndex else {
                hasNewerDataBeforeCurrentWindow = false
                return false
            }
            guard firstIndex > 0 else {
                hasNewerDataBeforeCurrentWindow = false
                return false
            }

            isLoading = true
            defer { if searchSerial == pageSearchSerial { isLoading = false } }

            let startIndex = max(0, firstIndex - Const.pageSize)
            let nextWindow: [ClipboardItem]
            if searchResultOrder.isEmpty {
                nextWindow = Array(searchResultsCache[startIndex..<firstIndex])
            } else {
                let ids = Array(searchResultOrder[startIndex..<firstIndex])
                nextWindow = await materializeSearchItems(ids)
            }
            guard !Task.isCancelled, isPanelActive, searchSerial == pageSearchSerial,
                  sqlManager.currentStorageGeneration == storageGeneration,
                  sqlManager.isEncryptedSearchScopeCurrent(encryptedScope),
                  items.first?.uniqueId == firstItem.uniqueId else { return false }
            guard !nextWindow.isEmpty else {
                hasNewerDataBeforeCurrentWindow = false
                return false
            }

            items.insert(contentsOf: nextWindow, at: 0)
            if !searchResultOrder.isEmpty {
                searchResultsCache = items
            }
            hasNewerDataBeforeCurrentWindow = startIndex > 0
            lastChangeType = .loadPrevious
            return true
        }

        guard let cursor = sqlManager.cursor(from: firstItem) else {
            hasNewerDataBeforeCurrentWindow = false
            return false
        }

        isLoading = true
        defer { if searchSerial == pageSearchSerial { isLoading = false } }

        let filter = isFiltered ? currentFilter : nil
        let needsRulePass = !currentRuleFilters.isEmpty
        let scanLimit = needsRulePass ? min(Const.pageSize * 40, 2000) : Const.pageSize
        let rows = await sqlManager.fetchListNewerPage(filter: filter, limit: scanLimit, cursor: cursor)
        guard !Task.isCancelled, isPanelActive else { return false }

        var newItems = await mapRowsToItems(rows)
        if needsRulePass {
            await prepareLanguageRuleCacheIfNeeded(currentRuleFilters, for: newItems)
            newItems = currentRuleFilters.apply(to: newItems)
        }

        guard !Task.isCancelled, isPanelActive, searchSerial == pageSearchSerial,
              items.first?.uniqueId == firstItem.uniqueId else { return false }
        guard !newItems.isEmpty else {
            hasNewerDataBeforeCurrentWindow = false
            return false
        }

        let adjacentSlice: [ClipboardItem]
        if newItems.count > Const.pageSize {
            adjacentSlice = Array(newItems.prefix(Const.pageSize))
        } else {
            adjacentSlice = newItems
        }

        items.insert(contentsOf: adjacentSlice.reversed(), at: 0)
        hasNewerDataBeforeCurrentWindow = newItems.count > adjacentSlice.count || (!isFiltered
            ? (totalCount > 0 ? totalCount > items.count : rows.count == scanLimit)
            : (rows.count == scanLimit))
        lastChangeType = .loadPrevious
        return true
    }

    /// Jumps to the true last item: issues a single database/search fetch and replaces the current `items` with the last page, without loading intermediate pages.
    /// - Keyword search: fetches candidates once up to a cap, then keeps only the last `pageSize` results (cap aligned with `expandSearchCacheIfNeeded` and bounded, so a huge database is not scanned blindly).
    /// - Plain browsing: takes the oldest slice with `ORDER BY ts ASC`; with rules it fetches somewhat more rows in one pass, filters, and takes the oldest matching page, still capped.
    ///
    /// - Note: Does not use the `isLoading` mutex, so it cannot deadlock with `loadNextPage` or other load paths and leave Ctrl+E usable only once.
    @discardableResult
    func jumpToTrueListTail() async -> Bool {
        guard isPanelActive else { return false }
        let generation = searchSerial

        paginationTask?.cancel()
        paginationTask = nil
        searchCacheTask?.cancel()
        searchCacheTask = nil
        isLoading = false

        let page = Const.pageSize
        let searchMaxCap = min(max(Const.pageSize * 200, 2000), 10_000)

        if isSearchCacheActive,
           let ctx = lastSearchContext,
           !ctx.keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let storageGeneration = sqlManager.currentStorageGeneration
            let encryptedScope = sqlManager.encryptedSearchScope
            let isExplicitRegex = ctx.keyword.hasPrefix("/") && ctx.keyword.hasSuffix("/") && ctx.keyword.count > 2
            let searchPattern = isExplicitRegex ? String(ctx.keyword.dropFirst().dropLast()) : ctx.keyword

            let dbRows = await sqlManager.count()
            guard !Task.isCancelled, isPanelActive, searchSerial == generation,
                  sqlManager.currentStorageGeneration == storageGeneration,
                  sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return false }
            let cappedLimit: Int
            if dbRows > 80_000 {
                cappedLimit = min(searchMaxCap, max(Const.semanticCandidateLimit, Const.pageSize * 16))
            } else if dbRows > 20_000 {
                cappedLimit = min(searchMaxCap, 4000)
            } else {
                cappedLimit = searchMaxCap
            }

            guard let matches = await searchKeywordResults(
                keyword: ctx.keyword,
                searchPattern: searchPattern,
                isExplicitRegex: isExplicitRegex,
                typeFilter: ctx.typeFilter,
                tagId: ctx.tagId,
                ruleFilters: ctx.ruleFilters,
                mode: ctx.mode,
                candidateLimit: cappedLimit
            ) else {
                return false
            }

            guard !Task.isCancelled, isPanelActive, searchSerial == generation,
                  sqlManager.currentStorageGeneration == storageGeneration,
                  sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return false }

            let results = matches.items
            let tail: [ClipboardItem]
            if results.count > page {
                tail = Array(results.suffix(page))
            } else {
                tail = results
            }

            items = tail
            installSearchWindow(results, visible: tail)
            searchCacheCanExpand = false
            hasMoreData = false
            hasNewerDataBeforeCurrentWindow = results.count > tail.count
            paginationCursor = nil
            currentPage = 0
            lastChangeType = .listTail
            return true
        }

        let filter = isFiltered ? currentFilter : nil
        let needsRulePass = !currentRuleFilters.isEmpty
        let overscan = needsRulePass ? min(Const.pageSize * 40, 2000) : page

        let rows = await sqlManager.fetchListTailPage(filter: filter, limit: overscan)
        guard !Task.isCancelled, isPanelActive else { return false }

        var newItems = await mapRowsToItems(rows)
        if needsRulePass {
            await prepareLanguageRuleCacheIfNeeded(currentRuleFilters, for: newItems)
            newItems = currentRuleFilters.apply(to: newItems)
        }
        guard !Task.isCancelled, isPanelActive, searchSerial == generation else { return false }

        // The query returns the oldest rows first, even when rules require overscan.
        let slice = newItems.prefix(page)
        let display = Array(slice.reversed())
        items = display
        if isSearchCacheActive {
            searchResultOrder = []
            searchCacheCanExpand = false
            searchResultsCache = display
        }
        paginationCursor = slice.last.flatMap { sqlManager.cursor(from: $0) }
        hasMoreData = false
        hasNewerDataBeforeCurrentWindow = newItems.count > slice.count || (!isFiltered
            ? (totalCount > 0 ? totalCount > display.count : rows.count == overscan)
            : (rows.count == overscan))
        currentPage = 0
        // The last page holds the oldest records and must not go into the "recent items" cache, or the next panel open would treat old records as the newest page (#196).
        lastChangeType = .listTail
        return true
    }

    /// Jumps to the true newest page: mirrors `jumpToTrueListTail`; fetches the head page with `ts DESC` in one query and replaces `items`, restoring the newer history and left-scroll room lost after Ctrl+E.
    @discardableResult
    func jumpToTrueListHead() async -> Bool {
        guard isPanelActive else { return false }
        let generation = searchSerial

        paginationTask?.cancel()
        paginationTask = nil
        searchCacheTask?.cancel()
        searchCacheTask = nil
        isLoading = false

        let page = Const.pageSize
        let searchMaxCap = min(max(Const.pageSize * 200, 2000), 10_000)

        if isSearchCacheActive,
           let ctx = lastSearchContext,
           !ctx.keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let storageGeneration = sqlManager.currentStorageGeneration
            let encryptedScope = sqlManager.encryptedSearchScope
            let isExplicitRegex = ctx.keyword.hasPrefix("/") && ctx.keyword.hasSuffix("/") && ctx.keyword.count > 2
            let searchPattern = isExplicitRegex ? String(ctx.keyword.dropFirst().dropLast()) : ctx.keyword

            let dbRows = await sqlManager.count()
            guard !Task.isCancelled, isPanelActive, searchSerial == generation,
                  sqlManager.currentStorageGeneration == storageGeneration,
                  sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return false }
            let cappedLimit: Int
            if dbRows > 80_000 {
                cappedLimit = min(searchMaxCap, max(Const.semanticCandidateLimit, Const.pageSize * 16))
            } else if dbRows > 20_000 {
                cappedLimit = min(searchMaxCap, 4000)
            } else {
                cappedLimit = searchMaxCap
            }

            guard let matches = await searchKeywordResults(
                keyword: ctx.keyword,
                searchPattern: searchPattern,
                isExplicitRegex: isExplicitRegex,
                typeFilter: ctx.typeFilter,
                tagId: ctx.tagId,
                ruleFilters: ctx.ruleFilters,
                mode: ctx.mode,
                candidateLimit: min(cappedLimit + 1, searchMaxCap)
            ) else {
                return false
            }

            guard !Task.isCancelled, isPanelActive, searchSerial == generation,
                  sqlManager.currentStorageGeneration == storageGeneration,
                  sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return false }

            let results = Array(matches.items.prefix(cappedLimit))
            let head: [ClipboardItem]
            if results.count > page {
                head = Array(results.prefix(page))
            } else {
                head = results
            }

            items = head
            installSearchWindow(results, visible: head)
            searchCacheCandidateLimit = cappedLimit
            searchCacheCanExpand = matches.isCut && cappedLimit < searchMaxCap
            hasMoreData = hasMoreSearchData
            hasNewerDataBeforeCurrentWindow = false
            paginationCursor = nil
            currentPage = 0
            lastChangeType = .listHead
            return true
        }

        let filter = isFiltered ? currentFilter : nil
        let needsRulePass = !currentRuleFilters.isEmpty
        let overscan = needsRulePass ? min(Const.pageSize * 40, 2000) : page

        let fetchedCount: Int
        var newItems: [ClipboardItem]
        let rows = await sqlManager.fetchListPage(filter: filter, limit: overscan, cursor: nil)
        guard !Task.isCancelled, isPanelActive else { return false }
        fetchedCount = rows.count
        newItems = await mapRowsToItems(rows)
        if needsRulePass {
            await prepareLanguageRuleCacheIfNeeded(currentRuleFilters, for: newItems)
            newItems = currentRuleFilters.apply(to: newItems)
        }
        guard !Task.isCancelled, isPanelActive, searchSerial == generation else { return false }

        let slice: [ClipboardItem]
        if newItems.count > page {
            slice = Array(newItems.prefix(page))
        } else {
            slice = newItems
        }

        items = slice

        if isSearchCacheActive {
            searchResultOrder = []
            searchCacheCanExpand = false
            searchResultsCache = newItems
            hasMoreData = newItems.count > slice.count
            paginationCursor = nil
        } else {
            paginationCursor = slice.last.flatMap { sqlManager.cursor(from: $0) }
            if slice.count < page {
                hasMoreData = false
            } else {
                hasMoreData = (newItems.count > slice.count) || (fetchedCount == overscan)
            }
        }

        currentPage = 0
        // Only the head of the unfiltered default list represents "recent items" (#196).
        if !isFiltered, !isSearchCacheActive, currentRuleFilters.isEmpty {
            cacheRecentItems(slice)
        }
        hasNewerDataBeforeCurrentWindow = false
        lastChangeType = .listHead
        return true
    }
}
