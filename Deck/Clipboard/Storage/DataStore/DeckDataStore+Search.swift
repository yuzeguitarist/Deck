// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
@preconcurrency import SQLite

extension DeckDataStore {
    /// Read-only search entry for AI tools. `cursor` is where to go on without a keyword.
    /// Does not modify UI state (items/currentPage/isFiltered, etc.); it only reuses the existing search pipeline to return results.
    func searchItemsForAI(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int,
        ruleFilters: SearchRuleFilters,
        preferredMode: SearchMode?,
        useAutoMode: Bool,
        limit: Int,
        cursor: DeckSQLManager.RowCursor? = nil
    ) async -> AIClipboardSearchResult? {
        let normalizedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTypeFilter = (typeFilter?.isEmpty == false) ? typeFilter : nil
        let normalizedTagId = tagId
        let safeLimit = max(1, min(1_000, limit))

        if normalizedKeyword.isEmpty {
            var filter: Expression<Bool>?
            if let types = normalizedTypeFilter, !types.isEmpty {
                filter = types.contains(Col.itemType)
            }

            if normalizedTagId != -1 {
                let tagCondition = Col.tagId == normalizedTagId
                if let existingFilter = filter {
                    filter = existingFilter && tagCondition
                } else {
                    filter = tagCondition
                }
            }

            if let ruleExpr = buildRuleFilterExpression(ruleFilters) {
                if let existingFilter = filter {
                    filter = existingFilter && ruleExpr
                } else {
                    filter = ruleExpr
                }
            }

            let scope = sqlManager.encryptedSearchScope
            let appFilter = scope == nil ? nil : ruleFilters.appFilter
            let scanLimit = ruleFilters.requiresInMemoryFiltering
                ? max(Const.pageSize * 200, safeLimit * 80)
                : max(Const.pageSize, min(safeLimit * 2, safeLimit + 100))

            var nextCursor = cursor
            var results: [ClipboardItem] = []
            var hasMore = false
            repeat {
                guard !Task.isCancelled, scope == sqlManager.encryptedSearchScope else { return nil }
                let page = await sqlManager.fetchListPage(filter: filter, limit: scanLimit, cursor: nextCursor)
                nextCursor = sqlManager.cursor(from: page.last)
                hasMore = page.count == scanLimit && nextCursor != nil
                let rows = if let appFilter { await EncryptedSearchCache.filterByApp(page, matching: appFilter) } else { page }
                let items = await mapRowsToItems(rows)
                await prepareLanguageRuleCacheIfNeeded(ruleFilters, for: items)
                guard !Task.isCancelled, scope == sqlManager.encryptedSearchScope else { return nil }
                results += ruleFilters.isEmpty ? items : ruleFilters.apply(to: items)
            } while appFilter != nil && results.count < safeLimit && hasMore

            let usedMode = preferredMode ?? .exact
            return AIClipboardSearchResult(
                items: Array(results.prefix(safeLimit)),
                usedMode: usedMode,
                hasMore: results.count > safeLimit || hasMore
            )
        }

        let isExplicitRegex = normalizedKeyword.hasPrefix("/") &&
            normalizedKeyword.hasSuffix("/") &&
            normalizedKeyword.count > 2
        let searchPattern = isExplicitRegex
            ? String(normalizedKeyword.dropFirst().dropLast())
            : normalizedKeyword

        let modeChain: [SearchMode]
        if isExplicitRegex {
            modeChain = [.regex]
        } else if useAutoMode {
            // Semantic search returns only the best matches.
            modeChain = safeLimit > Const.pageSize ? [.exact, .mixed, .semantic] : [.semantic, .mixed, .exact]
        } else if let preferredMode {
            modeChain = [preferredMode]
        } else {
            modeChain = [DeckUserDefaults.searchMode]
        }

        var lastMode = modeChain.last ?? .exact
        for mode in modeChain {
            // Filters run on the candidates, so more are fetched than requested.
            let wanted = ruleFilters.isEmpty ? safeLimit + 1 : max(safeLimit + 1, 2_000)
            // Match the panel's extra paging candidate. A different input window
            // can reorder the first page when vectors are ranked in memory.
            let candidateLimit = max(defaultCandidateLimit(mode: mode, isExplicitRegex: isExplicitRegex) + 1, wanted)
            guard let matches = await searchKeywordResults(
                keyword: normalizedKeyword,
                searchPattern: searchPattern,
                isExplicitRegex: isExplicitRegex,
                typeFilter: normalizedTypeFilter,
                tagId: normalizedTagId,
                ruleFilters: ruleFilters,
                mode: mode,
                candidateLimit: candidateLimit,
                hydrateLimit: ruleFilters.isEmpty ? (safeLimit + 1) : nil
            ) else {
                return nil
            }
            lastMode = mode
            let results = matches.items
            if !results.isEmpty {
                return AIClipboardSearchResult(
                    items: Array(results.prefix(safeLimit)),
                    usedMode: mode,
                    hasMore: results.count > safeLimit || matches.isCut
                )
            }
        }

        return AIClipboardSearchResult(items: [], usedMode: lastMode)
    }
    
    func search(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int,
        ruleFilters: SearchRuleFilters,
        searchMode: SearchMode? = nil
    ) {
        guard isPanelVisibleOrPresenting else { return }
        cancelSupersededSearch()
        if isPanelActive, preparedTask != nil {
            cancelPreparedSnapshot()
        }
        if searchMemoryTrimTask != nil {
            searchMemoryTrimDeadline = .now + .seconds(1)
        }
        let searchSerial = self.searchSerial
        let storageGeneration = sqlManager.currentStorageGeneration
        let encryptedScope = keyword.isEmpty ? nil : sqlManager.encryptedSearchScope
        isLoading = true
        #if DEBUG
        benchmarkHybridProjectionCount = 0
        benchmarkSearchEvent?(.started(keyword: keyword), searchSerial)
        #endif
        searchTask = Task(priority: .userInitiated) {
            var published = false
            defer {
                if !Task.isCancelled, self.searchSerial == searchSerial {
                    if !published, lastSearchContext?.keyword == keyword,
                       sqlManager.currentStorageGeneration != storageGeneration ||
                           !sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) {
                        resetSearchCache()
                        hasMoreData = false
                        hasNewerDataBeforeCurrentWindow = false
                    }
                    self.searchTask = nil
                    #if DEBUG
                    self.appliedSearchSerial = searchSerial
                    #endif
                    if !published { self.isLoading = false }
                }
                #if DEBUG
                self.benchmarkSearchEvent?(.finished, searchSerial)
                #endif
            }
            try Task.checkCancellation()
            guard sqlManager.currentStorageGeneration == storageGeneration,
                  sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return }
            currentPage = 0
            paginationCursor = nil
            currentFilter = nil
            currentRuleFilters = ruleFilters

            let isKeywordSearch = !keyword.isEmpty
            let hasRuleFilters = !ruleFilters.isEmpty
            // Context-aware ordering scores the first page, so keep its candidate window.
            let usesPresentationPage = !isKeywordSearch && !hasRuleFilters &&
                (typeFilter?.isEmpty == false || tagId != -1) && !DeckUserDefaults.contextAwareEnabled
            let firstPageLimit = usesPresentationPage ? adaptiveInitialPresentationPageSize : Const.pageSize
            let needsInMemoryRuleFiltering = ruleFilters.requiresInMemoryFiltering ||
                (DeckUserDefaults.securityModeEnabled && (!ruleFilters.appNames.isEmpty || !ruleFilters.appNamesExclude.isEmpty))
            let inMemoryRuleScanLimit = max(Const.pageSize * 200, 2000)

            isFiltered = isKeywordSearch || typeFilter != nil || tagId != -1 || hasRuleFilters
            searchResultsCache = []
            searchResultOrder = []
            searchCacheCanExpand = false
            isSearchCacheActive = isKeywordSearch || needsInMemoryRuleFiltering
            if !isKeywordSearch && !needsInMemoryRuleFiltering {
                lastSearchContext = nil
                searchCacheCandidateLimit = 0
            }

            let mode = searchMode ?? DeckUserDefaults.searchMode

            // Check if explicitly using regex syntax (pattern: /regex/)
            let isExplicitRegex = keyword.hasPrefix("/") && keyword.hasSuffix("/") && keyword.count > 2
            let operation: DiagnosticsReport.Operation = switch isExplicitRegex ? .regex : mode {
            case .exact: .searchExact
            case .fuzzy: .searchFuzzy
            case .mixed: .searchMixed
            case .regex: .searchRegex
            case .semantic: .searchSemantic
            }
            let search = isKeywordSearch ? Diagnostics.begin(operation) : nil

            var results: [ClipboardItem]
            var orderedSearchIDs: [Int64]?
            var nextCursor: DeckSQLManager.RowCursor? = nil
            var fetchedListRowCount = 0
            var canExpandSearchCache = false
            if isKeywordSearch {
                let baseLimit = defaultCandidateLimit(mode: mode, isExplicitRegex: isExplicitRegex)
                let initialLimit = needsInMemoryRuleFiltering
                    ? max(baseLimit, min(Const.pageSize * 40, 1000))
                    : baseLimit
                let context = SearchContext(
                    keyword: keyword,
                    typeFilter: typeFilter,
                    tagId: tagId,
                    ruleFilters: ruleFilters,
                    mode: mode
                )
                lastSearchContext = context
                guard let (keywordResults, candidateLimit) = await searchKeywordWindow(
                    context, initialLimit: initialLimit, currentOffset: 0, projectFirstPage: !hasRuleFilters
                ) else {
                    try Task.checkCancellation()
                    guard isPanelActive, self.searchSerial == searchSerial,
                          sqlManager.currentStorageGeneration == storageGeneration,
                          sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return }
                    search?.finish(.failed)
                    published = true
                    isLoading = false
                    lastSearchContext = nil
                    searchCacheCandidateLimit = 0
                    beginList(in: .newestFirst)
                    items = []
                    hasMoreData = false
                    hasNewerDataBeforeCurrentWindow = false
                    lastChangeType = .search
                    searchPublicationSerial = searchSerial
                    searchTask = nil
                    #if DEBUG
                    benchmarkSearchEvent?(.published, searchSerial)
                    #endif
                    return
                }
                searchCacheCandidateLimit = candidateLimit
                canExpandSearchCache = keywordResults.isCut || (keywordResults.orderedIDs?.count ?? 0) > candidateLimit
                results = Array(keywordResults.items.prefix(candidateLimit))
                orderedSearchIDs = keywordResults.orderedIDs.map { Array($0.prefix(candidateLimit)) }
            } else {
                if needsInMemoryRuleFiltering {
                    lastSearchContext = SearchContext(
                        keyword: "",
                        typeFilter: typeFilter,
                        tagId: tagId,
                        ruleFilters: ruleFilters,
                        mode: mode
                    )
                    searchCacheCandidateLimit = inMemoryRuleScanLimit
                }

                // No keyword, just filter by type/tag
                var filter: Expression<Bool>?

                if let types = typeFilter, !types.isEmpty {
                    filter = types.contains(Col.itemType)
                }

                if tagId != -1 {
                    let tagCondition = Col.tagId == tagId
                    if let existingFilter = filter {
                        filter = existingFilter && tagCondition
                    } else {
                        filter = tagCondition
                    }
                }

                if let ruleExpr = buildRuleFilterExpression(ruleFilters) {
                    if let existingFilter = filter {
                        filter = existingFilter && ruleExpr
                    } else {
                        filter = ruleExpr
                    }
                }

                currentFilter = filter
                let scanLimit = needsInMemoryRuleFiltering ? inMemoryRuleScanLimit : firstPageLimit
                while true {
                    try Task.checkCancellation()
                    guard self.searchSerial == searchSerial,
                          sqlManager.currentStorageGeneration == storageGeneration else { return }
                    let rows: [Row]
                    if !hasRuleFilters, tagId == -1, let types = typeFilter, types.count > 1 {
                        rows = await sqlManager.fetchFirstListPage(forTypes: types, limit: scanLimit)
                    } else {
                        rows = await sqlManager.fetchListPage(filter: filter, limit: scanLimit, cursor: nil)
                    }
                    fetchedListRowCount = rows.count
                    nextCursor = sqlManager.cursor(from: rows.last)
                    canExpandSearchCache = needsInMemoryRuleFiltering &&
                        rows.count == scanLimit &&
                        nextCursor != nil
                    if hasRuleFilters {
                        results = await mapRowsToItems(rows)
                        await prepareLanguageRuleCacheIfNeeded(ruleFilters, for: results)
                        results = ruleFilters.apply(to: results)
                        break
                    }
                    if let prepared = await sqlManager.preparePresentationItems(rows) {
                        results = prepared
                        break
                    }
                }
            }

            let finalResults = Array(results.prefix(firstPageLimit))

            #if DEBUG
            await benchmarkBeforeSearchPublication?(searchSerial)
            #endif
            try Task.checkCancellation()

            guard isPanelActive, self.searchSerial == searchSerial,
                  sqlManager.currentStorageGeneration == storageGeneration,
                  sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return }
            search?.finish(finalResults.isEmpty ? .empty : .success)
            published = true
            isLoading = false
            beginList(in: .newestFirst)
            items = finalResults
            hasNewerDataBeforeCurrentWindow = false
            if isSearchCacheActive {
                if let orderedSearchIDs {
                    searchResultOrder = orderedSearchIDs
                    searchResultsCache = finalResults
                    #if DEBUG
                    benchmarkHybridProjectionCount = orderedSearchIDs.count
                    #endif
                } else if isKeywordSearch {
                    installSearchWindow(results, visible: finalResults)
                } else {
                    searchResultsCache = results
                }
                paginationCursor = isKeywordSearch ? nil : nextCursor
                searchCacheCanExpand = canExpandSearchCache
                hasMoreData = hasMoreSearchData
            } else {
                hasMoreData = usesPresentationPage
                    ? fetchedListRowCount == firstPageLimit
                    : results.count == Const.pageSize
                paginationCursor = nextCursor
            }
            results.removeAll(keepingCapacity: false)
            lastChangeType = .search
            searchPublicationSerial = searchSerial
            searchTask = nil
            #if DEBUG
            benchmarkSearchEvent?(.published, searchSerial)
            #endif
            if isKeywordSearch || hasRuleFilters {
                scheduleSearchMemoryTrim(includesWriterMap: isKeywordSearch && mode == .semantic && !isExplicitRegex)
            }
            if isKeywordSearch, log.isEnabled(.debug), !Task.isCancelled {
                let preview = finalResults.prefix(10).compactMap { $0.id }.map(String.init).joined(separator: ", ")
                if !preview.isEmpty {
                    await log.debug("Search results (top10 ids): [\(preview)]")
                }
            }
        }
    }

    private func defaultCandidateLimit(mode: SearchMode, isExplicitRegex: Bool) -> Int {
        if isExplicitRegex || mode == .regex {
            return Const.pageSize * 2
        }
        if mode == .semantic {
            return Const.semanticCandidateLimit
        }
        let useFuzzy = mode == .fuzzy || mode == .mixed
        return useFuzzy ? Const.pageSize * 4 : Const.pageSize * 2
    }

    func searchKeywordResults(
        keyword: String,
        searchPattern: String,
        isExplicitRegex: Bool,
        typeFilter: [String]?,
        tagId: Int,
        ruleFilters: SearchRuleFilters,
        mode: SearchMode,
        candidateLimit: Int,
        projectFirstPage: Bool = false,
        hydrateLimit: Int? = nil
    ) async -> KeywordResults? {
        guard !keyword.isEmpty else { return KeywordResults(items: []) }
        let encryptedScope = sqlManager.encryptedSearchScope
        let useRegex = isExplicitRegex || mode == .regex
        let queryTags = useRegex ? [] : currentSearchQueryTags()
        let fileTypeSelected = ruleFilters.includeTypes.contains(.file) || ruleFilters.includeTypes.contains(.image)
            || (typeFilter?.isEmpty == false && typeFilter?.allSatisfy { $0 == "file" || $0 == "image" } == true)
        let parsedSearchQuery = SearchQuery(useRegex ? "" : keyword, tags: queryTags, fileTypeSelected: fileTypeSelected)
        let ruleFilterClause = buildRuleFilterSQLClause(ruleFilters)
        let encryptedAppFilter = encryptedScope == nil ? nil : ruleFilters.appFilter
        let ruleFilterExpr = buildRuleFilterExpression(ruleFilters)
        let tagFilter: Int? = tagId != -1 ? tagId : nil

        var results: [ClipboardItem]

        func combinedFilterExpression() -> Expression<Bool>? {
            var allFilter: Expression<Bool>?
            if let types = typeFilter, !types.isEmpty {
                allFilter = types.contains(Col.itemType)
            }
            if tagId != -1 {
                let tagCondition = Col.tagId == tagId
                allFilter = allFilter.map { $0 && tagCondition } ?? tagCondition
            }
            if let ruleFilterExpr {
                allFilter = allFilter.map { $0 && ruleFilterExpr } ?? ruleFilterExpr
            }
            return allFilter
        }

        func fallbackInMemorySearch(mode: SearchMode, canProject: Bool) async -> KeywordResults? {
            let allFilter = combinedFilterExpression()
            // Hard cap to avoid multi-second scans that spike CPU / energy.
            let scanLimit = min(Const.pageSize * 100, 2000)
            let cap = canProject && ruleFilters.isEmpty ? (projectFirstPage ? Const.pageSize : hydrateLimit) : nil
            let ranked = await sqlManager.fetchRankedSearchFallback(
                query: parsedSearchQuery, mode: mode, filter: allFilter, scanLimit: scanLimit,
                hydrateLimit: cap, prioritizeTitleMatches: cap != nil
            )
            guard !Task.isCancelled, sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
            if let ranked {
                let items = await mapRowsToItems(ranked.rows)
                guard !Task.isCancelled, sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
                if cap != nil, items.count == ranked.rows.count {
                    if projectFirstPage { return KeywordResults(items: items, orderedIDs: ranked.orderedIDs) }
                    return KeywordResults(items: items, isCut: ranked.orderedIDs.count > items.count)
                }
                return KeywordResults(items: items)
            }

            let batchSize = Const.pageSize * 2
            var cursor: DeckSQLManager.RowCursor? = nil
            var allRows: [Row] = []
            allRows.reserveCapacity(min(scanLimit, batchSize))

            while allRows.count < scanLimit {
                guard !Task.isCancelled else { return nil }
                guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }

                let remaining = scanLimit - allRows.count
                let limit = encryptedAppFilter == nil ? min(batchSize, remaining) : batchSize
                let batchRows = await sqlManager.fetchListPage(
                    filter: allFilter,
                    limit: limit,
                    cursor: cursor
                )

                guard !batchRows.isEmpty else { break }
                if let encryptedAppFilter {
                    let matched = await EncryptedSearchCache.filterByApp(batchRows, matching: encryptedAppFilter)
                    allRows.append(contentsOf: matched.prefix(remaining))
                } else {
                    allRows.append(contentsOf: batchRows)
                }

                cursor = sqlManager.cursor(from: batchRows.last)
                if batchRows.count < limit || cursor == nil { break }
                await Task.yield()
            }

            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
            return KeywordResults(items: await runInMemorySearchRows(query: parsedSearchQuery, rows: allRows, mode: mode))
        }

        if useRegex && !searchPattern.isEmpty {
            // Regex search: filter at the database layer with a custom SQLite REGEXP function
            guard RegexCache.shared.regex(for: searchPattern) != nil else {
                return nil
            }

            // Warning: regex search can be slow on large datasets (full table scan)
            let currentCount = totalCount
            if currentCount > 5000 {
                await log.info("[PERF WARNING] Regex search on large dataset (\(currentCount) items) may be slow")
            }

            let rows = await sqlManager.searchWithRegex(
                pattern: searchPattern,
                typeFilter: typeFilter,
                tagId: tagFilter,
                extraFilter: ruleFilterClause,
                encryptedAppFilter: encryptedAppFilter,
                limit: candidateLimit
            )
            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
            results = await mapRowsToItems(rows)
        } else if mode == .semantic, !parsedSearchQuery.terms.contains(where: \.isQuoted) {
            let matches = await semanticSearchResults(
                keyword: keyword,
                searchQuery: parsedSearchQuery,
                typeFilter: typeFilter,
                tagId: tagId,
                ruleFilters: ruleFilters,
                ruleFilterClause: ruleFilterClause,
                ruleFilterExpr: ruleFilterExpr,
                limit: candidateLimit,
                projectFirstPage: projectFirstPage,
                encryptedScope: encryptedScope
            )
            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
            if matches.orderedIDs != nil { return matches }
            results = matches.items
        } else {
            // Use the same literal candidates in exact, mixed and fuzzy searches. Raw FTS
            // alone misses folded text and localized app names when other hits exist.
            let rows: [Row]
            if encryptedScope != nil, encryptedAppFilter == nil, !parsedSearchQuery.usesFacetedSearch {
                rows = await sqlManager.searchWithFTS(
                    keyword: keyword, typeFilter: typeFilter, tagId: tagFilter,
                    extraFilter: ruleFilterClause, limit: candidateLimit
                )
            } else {
                rows = await sqlManager.searchFacetedLiteralRows(
                    query: parsedSearchQuery, typeFilter: typeFilter, tagId: tagFilter,
                    extraFilter: ruleFilterClause, encryptedAppFilter: encryptedAppFilter, limit: candidateLimit
                )
            }
            guard !Task.isCancelled else { return KeywordResults(items: []) }
            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }

            if mode == .exact || mode == .semantic || parsedSearchQuery.isSingleQuotedPhrase ||
                (mode == .mixed && !rows.isEmpty) {
                results = await mapRowsToItems(rows)
            } else if mode == .fuzzy, !parsedSearchQuery.usesFacetedSearch, rows.count >= 10 {
                // Preserve the single-word fuzzy ranking and its existing broadening threshold.
                results = await runInMemorySearchRows(query: parsedSearchQuery, rows: rows, mode: mode)
            } else if mode == .fuzzy, rows.count >= candidateLimit {
                results = await mapRowsToItems(rows)
            } else {
                guard let ranked = await fallbackInMemorySearch(mode: mode, canProject: rows.isEmpty) else { return nil }
                if ranked.orderedIDs != nil || ranked.isCut { return ranked }
                let fallback = ranked.items
                if mode == .fuzzy, !rows.isEmpty {
                    let literalItems = await mapRowsToItems(rows)
                    let seen = Set(literalItems.map(\.uniqueId))
                    results = literalItems + fallback.filter { !seen.contains($0.uniqueId) }
                } else {
                    results = fallback
                }
            }
        }

        guard !Task.isCancelled else { return KeywordResults(items: []) }
        guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
        if mode != .exact {
            let titleKeyword = (!useRegex && parsedSearchQuery.isSingleQuotedPhrase)
                ? parsedSearchQuery.contiguousPhrase
                : searchPattern
            results = Self.prioritizeTitleMatches(results, keyword: titleKeyword, useRegex: useRegex) { $0.displayTitle }
        }
        await prepareLanguageRuleCacheIfNeeded(ruleFilters, for: results)
        guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
        let isCut = results.count >= candidateLimit
        if !ruleFilters.isEmpty {
            results = ruleFilters.apply(to: results)
        }
        return KeywordResults(items: results, isCut: isCut)
    }
}
