// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
@preconcurrency import SQLite

extension DeckDataStore {
    func loadNextPage() {
        guard !isLoading else { return }
        guard isPanelActive else { return }

        if isSearchCacheActive {
            guard items.count < searchResultCount else {
                expandSearchCacheIfNeeded()
                return
            }

            if searchResultOrder.isEmpty {
                isLoading = true
                defer { isLoading = false }

                appendCachedSearchPage()
                return
            }

            paginationTask?.cancel()
            paginationTask = readSearchPage { store in
                let ids = Array(store.searchResultOrder.dropFirst(store.items.count).prefix(Const.pageSize))
                return (ids, await store.materializeSearchItems(ids))
            } publish: { store, page in
                let (ids, nextItems) = page
                let loadedIDs = Set(nextItems.compactMap(\.id))
                let missingIDs = Set(ids).subtracting(loadedIDs)
                store.searchResultOrder.removeAll { missingIDs.contains($0) }
                store.searchResultsCache.append(contentsOf: nextItems)
                store.appendCachedSearchPage()
            }
            return
        }

        guard hasMoreData else { return }
        paginationTask?.cancel()
        isLoading = true
        paginationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.isLoading = false
                    #if DEBUG
                    self.historyLoadGeneration &+= 1
                    #endif
                }
            }

            while !Task.isCancelled && isPanelActive {
                let (revision, cursor) = (historyRevision, nextListCursor)
                guard let page = await listPage(in: listOrder, scanning: .older, after: cursor) else { return }
                // The page may hold a clip that has another place now, or belong to a list that ended elsewhere.
                guard historyRevision == revision, nextListCursor == cursor else { continue }
                hasMoreData = page.hasMore
                guard !page.items.isEmpty else { return }
                currentPage += 1
                paginationCursor = page.items.last.map(listOrder.place)
                items.append(contentsOf: withoutShown(page.items))
                if items.count > Const.pageSize * 2 {
                    let keepStart = items.count - Const.pageSize * 2
                    evictOffWindowPayloads(keeping: keepStart..<items.count, padding: 0)
                }
                lastChangeType = .loadMore
                return
            }
        }
    }

    private var nextListCursor: HistoryPlace? {
        isFiltered ? paginationCursor : items.last.map(place(of:))
    }

    /// A page can have a clip that the list shows elsewhere: one that is held there, or whose change the list has not
    /// heard of yet.
    private func withoutShown(_ page: [ClipboardItem]) -> [ClipboardItem] {
        let shown = Set(items.compactMap(\.id))
        return page.filter { !($0.id.map(shown.contains) ?? false) }
    }

    /// Keep the database order across page boundaries. One further match proves the next page exists,
    /// even when the rules reject entire batches of rows.
    private func listPage(
        in order: HistoryOrder, scanning direction: HistoryOrder.Direction, after cursor: HistoryPlace? = nil
    ) async -> (items: [ClipboardItem], hasMore: Bool)? {
        let serial = searchSerial
        let generation = sqlManager.currentStorageGeneration
        let scope = sqlManager.encryptedSearchScope
        let filter = isFiltered ? currentFilter : nil
        let rules = currentRuleFilters
        let limit = Const.pageSize + 1
        var position = cursor
        var matches: [ClipboardItem] = []
        while matches.count < limit {
            let rows = await sqlManager.fetchListPage(in: order, filter: filter, limit: limit, cursor: position, direction: direction)
            guard !Task.isCancelled, isPanelActive, searchSerial == serial else { return nil }
            let candidates = await mapRowsToItems(rows)
            await prepareLanguageRuleCacheIfNeeded(rules, for: candidates)
            guard !Task.isCancelled, isPanelActive, searchSerial == serial,
                  sqlManager.currentStorageGeneration == generation,
                  sqlManager.isEncryptedSearchScopeCurrent(scope) else { return nil }
            matches += rules.isEmpty ? candidates : candidates.filter { rules.matches($0) }
            guard rows.count == limit, let next = rows.last.flatMap(order.place) else { break }
            position = next
        }
        #if DEBUG
        await benchmarkBeforeSearchPublication?(serial)
        #endif
        return (Array(matches.prefix(Const.pageSize)), matches.count > Const.pageSize)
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

        isLoading = true
        defer { if searchSerial == pageSearchSerial { isLoading = false } }

        while true {
            let (revision, cursor) = (historyRevision, items.first.map(place(of:)))
            guard let page = await listPage(in: listOrder, scanning: .newer, after: cursor) else { return false }
            guard items.first.map(place(of:)) == cursor else { return false }
            guard historyRevision == revision else { continue }
            hasNewerDataBeforeCurrentWindow = page.hasMore
            guard !page.items.isEmpty else { return false }
            items.insert(contentsOf: withoutShown(page.items.reversed()), at: 0)
            lastChangeType = .loadPrevious
            return true
        }
    }

    /// A rule-only search is chronological. After a jump the database cursor owns its continuation,
    /// since the original candidate cache need not include this end of the list.
    private func jumpToListEnd(scanning direction: HistoryOrder.Direction) async -> Bool {
        if direction == .older, !isFiltered {
            let serial = searchSerial
            guard let opening = await readOpeningWindow(limit: Const.pageSize), isPanelActive, searchSerial == serial else { return false }
            openingWindow = opening
            showHistory(opening, as: .listHead)
            return true
        }
        let order: HistoryOrder = isFiltered ? .newestFirst : .importantFirst
        var revision: UInt64
        var page: (items: [ClipboardItem], hasMore: Bool)
        repeat {
            revision = historyRevision
            guard let read = await listPage(in: order, scanning: direction) else { return false }
            page = read
        } while historyRevision != revision
        resetSearchCache()
        beginList(in: order, atOldest: direction == .newer)
        switch direction {
        case .newer:
            items = Array(page.items.reversed())
            hasMoreData = false
            hasNewerDataBeforeCurrentWindow = page.hasMore
            lastChangeType = .listTail
        case .older:
            items = page.items
            hasMoreData = page.hasMore
            hasNewerDataBeforeCurrentWindow = false
            lastChangeType = .listHead
        }
        paginationCursor = items.last.map(listOrder.place)
        currentPage = 0
        return true
    }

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

            beginList(in: .newestFirst, atOldest: true)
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

        return await jumpToListEnd(scanning: .newer)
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

            beginList(in: .newestFirst)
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

        return await jumpToListEnd(scanning: .older)
    }
}
