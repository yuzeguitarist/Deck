// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

            let needsInMemoryRuleFiltering = ruleFilters.requiresInMemoryFiltering ||
                (DeckUserDefaults.securityModeEnabled && (!ruleFilters.appNames.isEmpty || !ruleFilters.appNamesExclude.isEmpty))
            let scanLimit = needsInMemoryRuleFiltering
                ? max(Const.pageSize * 200, safeLimit * 80)
                : max(Const.pageSize, min(safeLimit * 2, safeLimit + 100))

            let rows = await sqlManager.fetchListPage(filter: filter, limit: scanLimit, cursor: cursor)
            var results = await mapRowsToItems(rows)
            await prepareLanguageRuleCacheIfNeeded(ruleFilters, for: results)
            if !ruleFilters.isEmpty {
                results = ruleFilters.apply(to: results)
            }

            let usedMode = preferredMode ?? .exact
            return AIClipboardSearchResult(
                items: Array(results.prefix(safeLimit)),
                usedMode: usedMode,
                hasMore: results.count > safeLimit || rows.count >= scanLimit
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
            let candidateLimit = max(defaultCandidateLimit(mode: mode, isExplicitRegex: isExplicitRegex), wanted)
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
            let firstPageLimit = usesPresentationPage ? initialPresentationPageSize : Const.pageSize
            let needsInMemoryRuleFiltering = ruleFilters.requiresInMemoryFiltering ||
                (DeckUserDefaults.securityModeEnabled && (!ruleFilters.appNames.isEmpty || !ruleFilters.appNamesExclude.isEmpty))
            let inMemoryRuleScanLimit = max(Const.pageSize * 200, 2000)

            isFiltered = isKeywordSearch || typeFilter != nil || tagId != -1 || hasRuleFilters
            searchResultsCache = []
            searchResultOrder = []
            isSearchCacheActive = isKeywordSearch || needsInMemoryRuleFiltering
            if !isKeywordSearch && !needsInMemoryRuleFiltering {
                lastSearchContext = nil
                searchCacheCandidateLimit = 0
            }

            let mode = searchMode ?? DeckUserDefaults.searchMode

            // Check if explicitly using regex syntax (pattern: /regex/)
            let isExplicitRegex = keyword.hasPrefix("/") && keyword.hasSuffix("/") && keyword.count > 2
            let searchPattern = isExplicitRegex ? String(keyword.dropFirst().dropLast()) : keyword

            var results: [ClipboardItem]
            var orderedSearchIDs: [Int64]?
            var nextCursor: DeckSQLManager.RowCursor? = nil
            var fetchedListRowCount = 0
            var canExpandFilteredListCache = false
            if isKeywordSearch {
                let candidateLimit = defaultCandidateLimit(mode: mode, isExplicitRegex: isExplicitRegex)
                lastSearchContext = SearchContext(
                    keyword: keyword,
                    typeFilter: typeFilter,
                    tagId: tagId,
                    ruleFilters: ruleFilters,
                    mode: mode
                )
                searchCacheCandidateLimit = candidateLimit

                guard let keywordResults = await searchKeywordResults(
                    keyword: keyword,
                    searchPattern: searchPattern,
                    isExplicitRegex: isExplicitRegex,
                    typeFilter: typeFilter,
                    tagId: tagId,
                    ruleFilters: ruleFilters,
                    mode: mode,
                    candidateLimit: candidateLimit,
                    projectFirstPage: !hasRuleFilters
                ) else {
                    try Task.checkCancellation()
                    guard isPanelActive, self.searchSerial == searchSerial,
                          sqlManager.currentStorageGeneration == storageGeneration,
                          sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return }
                    published = true
                    isLoading = false
                    lastSearchContext = nil
                    searchCacheCandidateLimit = 0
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
                results = keywordResults.items
                orderedSearchIDs = keywordResults.orderedIDs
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
                    canExpandFilteredListCache = needsInMemoryRuleFiltering &&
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
            published = true
            isLoading = false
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
                let totalHits = searchResultCount
                hasMoreData = totalHits > finalResults.count ||
                    (!isKeywordSearch && canExpandFilteredListCache && results.count == finalResults.count)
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
        let useFuzzy = mode == .fuzzy || mode == .mixed
        var results: [ClipboardItem]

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
                tagId: tagId != -1 ? tagId : nil,
                limit: candidateLimit
            )
            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
            results = await mapRowsToItems(rows)
        } else if mode == .semantic {
            let matches = await semanticSearchResults(
                keyword: keyword,
                typeFilter: typeFilter,
                tagId: tagId,
                limit: candidateLimit,
                projectFirstPage: projectFirstPage,
                encryptedScope: encryptedScope
            )
            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
            if matches.orderedIDs != nil { return matches }
            results = matches.items
        } else if mode == .exact {
            // Exact mode is a literal containment filter. Do not let FTS/BM25
            // relevance reorder equal substring hits; users expect newest
            // clipboard entries first when each result contains the query.
            let exactKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            let rows: [Row]
            if DeckUserDefaults.securityModeEnabled {
                // Security mode cannot SQL-LIKE encrypted fields; `searchWithFTS`
                // falls back to the decrypted in-memory exact search, ordered by
                // timestamp DESC / id DESC.
                rows = await sqlManager.searchWithFTS(
                    keyword: exactKeyword,
                    typeFilter: typeFilter,
                    tagId: tagId != -1 ? tagId : nil,
                    limit: candidateLimit
                )
            } else {
                rows = await sqlManager.searchWithSQLLikeRows(
                    keyword: exactKeyword,
                    typeFilter: typeFilter,
                    tagId: tagId != -1 ? tagId : nil,
                    limit: candidateLimit
                )
            }
            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
            results = await mapRowsToItems(rows)
        } else {
            // Fetch lightweight rows first. In fuzzy/mixed mode we rank snapshots and only
            // materialize ClipboardItem objects for the ordered hits; this avoids allocating
            // full ClipboardItem graphs for candidates that will be discarded by fuzzy scoring.
            var candidateRows = await sqlManager.searchWithFTS(
                keyword: keyword,
                typeFilter: typeFilter,
                tagId: tagId != -1 ? tagId : nil,
                limit: candidateLimit
            )
            guard !Task.isCancelled else { return KeywordResults(items: []) }
            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }

            if useFuzzy {
                let exactIds: [String]
                if DeckUserDefaults.securityModeEnabled, mode == .mixed, !candidateRows.isEmpty {
                    // In security mode `searchWithFTS` already falls back to an exact,
                    // decrypted in-memory match. Re-running exact ranking over decrypted
                    // snapshots duplicates the hottest work in encrypted mixed search.
                    exactIds = candidateRows.compactMap { row in
                        try? row.get(Col.uniqueId)
                    }
                } else if mode == .mixed, !candidateRows.isEmpty {
                    exactIds = await orderedUniqueIdsFromSearchSnapshots(
                        query: keyword,
                        snapshots: mapRowsToSearchSnapshots(candidateRows),
                        mode: .exact
                    )
                } else {
                    exactIds = []
                }

                // If we already have exact hits in mixed mode, skip expensive fuzzy fallback.
                if mode == .mixed, !exactIds.isEmpty {
                    results = await orderedClipboardItemsForSearch(uniqueIds: exactIds, rows: candidateRows)
                } else {
                    guard !Task.isCancelled else { return KeywordResults(items: []) }

                    // If FTS returns very few candidates, try a limited LIKE search to broaden cheaply.
                    if candidateRows.count < 10, !DeckUserDefaults.securityModeEnabled {
                        let likeRows = await sqlManager.searchWithSQLLikeRows(
                            keyword: keyword,
                            typeFilter: typeFilter,
                            tagId: tagId != -1 ? tagId : nil,
                            limit: candidateLimit
                        )
                        candidateRows = mergeRows(primary: candidateRows, secondary: likeRows, limit: candidateLimit)
                    }

                    // If fuzzy/mixed mode and we still didn't find enough results, fetch more and filter in memory.
                    if candidateRows.count < 10 {
                        var allFilter: Expression<Bool>?

                        if let types = typeFilter, !types.isEmpty {
                            allFilter = types.contains(Col.itemType)
                        }

                        if tagId != -1 {
                            let tagCondition = Col.tagId == tagId
                            if let existingFilter = allFilter {
                                allFilter = existingFilter && tagCondition
                            } else {
                                allFilter = tagCondition
                            }
                        }

                        // Hard cap to avoid multi-second scans that spike CPU / energy.
                        let scanLimit = min(Const.pageSize * 100, 2000)
                        let effectiveHydrateLimit: Int? = ruleFilters.isEmpty
                            ? (projectFirstPage ? Const.pageSize : hydrateLimit)
                            : nil
                        let rankedFallback = await sqlManager.fetchRankedSearchFallback(
                            query: keyword, mode: mode, filter: allFilter, scanLimit: scanLimit,
                            hydrateLimit: effectiveHydrateLimit,
                            prioritizeTitleMatches: effectiveHydrateLimit != nil
                        )
                        guard !Task.isCancelled else { return KeywordResults(items: []) }
                        guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
                        if let rankedFallback {
                            let mapped = await mapRowsToItems(rankedFallback.rows)
                            guard !Task.isCancelled else { return KeywordResults(items: []) }
                            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
                            if effectiveHydrateLimit != nil, mapped.count == rankedFallback.rows.count {
                                if projectFirstPage {
                                    return KeywordResults(items: mapped, orderedIDs: rankedFallback.orderedIDs)
                                }
                                let isCut = rankedFallback.orderedIDs.count > mapped.count ||
                                    rankedFallback.orderedIDs.count >= candidateLimit
                                return KeywordResults(items: mapped, isCut: isCut)
                            }
                            results = mapped
                        } else {
                            let batchSize = Const.pageSize * 2
                            var cursor: DeckSQLManager.RowCursor? = nil
                            var allRows: [Row] = []
                            allRows.reserveCapacity(min(scanLimit, batchSize))

                            while allRows.count < scanLimit {
                                guard !Task.isCancelled else { return KeywordResults(items: []) }
                                guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }

                                let remaining = scanLimit - allRows.count
                                let limit = min(batchSize, remaining)
                                let batchRows = await sqlManager.fetchListPage(
                                    filter: allFilter,
                                    limit: limit,
                                    cursor: cursor
                                )

                                guard !batchRows.isEmpty else { break }
                                allRows.append(contentsOf: batchRows)

                                cursor = sqlManager.cursor(from: batchRows.last)
                                if batchRows.count < limit || cursor == nil { break }
                                await Task.yield()
                            }

                            guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
                            results = await runInMemorySearchRows(query: keyword, rows: allRows, mode: mode)
                        }
                    } else if !candidateRows.isEmpty {
                        // Re-rank using SearchService for better fuzzy matching.
                        results = await runInMemorySearchRows(query: keyword, rows: candidateRows, mode: mode)
                    } else {
                        results = []
                    }
                }
            } else {
                results = await mapRowsToItems(candidateRows)
            }
        }

        guard !Task.isCancelled else { return KeywordResults(items: []) }
        guard sqlManager.isEncryptedSearchScopeCurrent(encryptedScope) else { return nil }
        if mode != .exact {
            results = Self.prioritizeTitleMatches(results, keyword: searchPattern, useRegex: useRegex) { $0.displayTitle }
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
