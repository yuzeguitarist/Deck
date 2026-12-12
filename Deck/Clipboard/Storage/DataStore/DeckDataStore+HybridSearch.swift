// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit
@preconcurrency import SQLite

extension DeckDataStore {
    func semanticSearchResults(
        keyword: String,
        searchQuery: SearchQuery,
        typeFilter: [String]?,
        tagId: Int,
        ruleFilters: SearchRuleFilters = SearchRuleFilters(),
        ruleFilterClause: DeckSQLManager.SQLFilterClause? = nil,
        ruleFilterExpr: Expression<Bool>? = nil,
        limit: Int,
        projectFirstPage: Bool,
        encryptedScope: UInt64?
    ) async -> KeywordResults {
        let semantic = SemanticSearchService.shared
        let normalizedQuery = SemanticSearchService.normalizedSemanticText(keyword)
        let tag = tagId == -1 ? nil : tagId
        let securityMode = encryptedScope != nil
        let encryptedAppFilter = securityMode ? ruleFilters.appFilter : nil
        let storageGeneration = sqlManager.currentStorageGeneration
        let isCurrent: @Sendable () -> Bool = { [sqlManager] in
            sqlManager.currentStorageGeneration == storageGeneration &&
                DeckUserDefaults.securityModeEnabled == securityMode &&
                sqlManager.isEncryptedSearchScopeCurrent(encryptedScope)
        }

        var filter: Expression<Bool>?
        if let types = typeFilter, !types.isEmpty {
            filter = types.contains(Col.itemType)
        }
        if let tag {
            let tagCondition = Col.tagId == tag
            filter = filter.map { $0 && tagCondition } ?? tagCondition
        }
        if let ruleFilterExpr {
            filter = filter.map { $0 && ruleFilterExpr } ?? ruleFilterExpr
        }

        let effectiveLimit = max(limit, Const.pageSize)
        let literalLimit = max(Const.pageSize * 2, effectiveLimit)
        let scoringQuery: SearchQuery? = searchQuery.isEmpty ? nil : searchQuery

        func fetchLiteralIDs() async -> [Int64] {
            if !securityMode {
                if searchQuery.usesFacetedSearch {
                    return await sqlManager.searchFacetedLiteralIds(
                        query: searchQuery,
                        typeFilter: typeFilter,
                        tagId: tag,
                        extraFilter: ruleFilterClause,
                        limit: literalLimit
                    )
                }
                return await sqlManager.searchWithSQLLikeIds(
                    keyword: keyword,
                    typeFilter: typeFilter,
                    tagId: tag,
                    extraFilter: ruleFilterClause,
                    limit: literalLimit
                )
            }
            if searchQuery.usesFacetedSearch || encryptedAppFilter != nil {
                return await sqlManager.searchFacetedLiteralIds(
                    query: searchQuery,
                    typeFilter: typeFilter,
                    tagId: tag,
                    extraFilter: ruleFilterClause,
                    encryptedAppFilter: encryptedAppFilter,
                    limit: literalLimit
                )
            }
            return await sqlManager.searchFTS(
                keyword: keyword,
                typeFilter: typeFilter,
                tagId: tag,
                extraFilter: ruleFilterClause,
                limit: literalLimit
            )
        }

        func finishOrderedIDs(
            _ orderedIDs: [Int64],
            rankKeyword: String?,
            inferredFacetTerms: [SearchQueryTerm],
            prepared: [Int64: Row] = [:]
        ) async -> KeywordResults {
            if !securityMode, prepared.isEmpty, projectFirstPage, orderedIDs.count > Const.pageSize,
               let window = await projectHybridWindow(
                   orderedIDs,
                   keyword: keyword,
                   searchQuery: rankKeyword == nil ? nil : scoringQuery,
                   inferredFacetTerms: inferredFacetTerms,
                   filter: filter,
                   limit: effectiveLimit
               ),
               isCurrent() {
                return window
            }
            return await hydrateHybridResults(
                orderedIDs,
                filter: filter,
                keyword: rankKeyword,
                searchQuery: rankKeyword == nil ? nil : scoringQuery,
                inferredFacetTerms: inferredFacetTerms,
                titleKeyword: projectFirstPage ? keyword : nil,
                limit: effectiveLimit,
                securityMode: securityMode,
                isCurrent: isCurrent,
                prepared: prepared
            )
        }

        // Keep the stem and extension on the same file, even when another word
        // could turn the query into a vector search. The literal IDs are already scored.
        if searchQuery.filenameConstraint != nil {
            let ids = await fetchLiteralIDs()
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
            return await finishOrderedIDs(ids, rankKeyword: nil, inferredFacetTerms: [])
        }

        let facetPlan = await buildSemanticFacetPlan(
            searchQuery: searchQuery,
            typeFilter: typeFilter,
            tagId: tagId,
            ruleFilters: ruleFilters,
            ruleFilterClause: ruleFilterClause,
            securityMode: securityMode
        )
        guard !Task.isCancelled, isCurrent() else {
            return KeywordResults(items: [])
        }

        // Branch 1: Pure facet/metadata/short-filename query with no >= 2-char semantic residual
        // (e.g. "image finder a png", "图片 访达 png", "image today"). Serve exact faceted hits without
        // injecting unrelated vec0 prose neighbors. Allow pure semantic fallback only when a single
        // content-bearing type/app word (e.g. "photos", "music") yields 0 literal/facet results.
        var prefetchedLiteralIDs: [Int64]? = nil
        if facetPlan.isPureFacetOrShortQuery {
            let literalIDs = await fetchLiteralIDs()
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
            if !literalIDs.isEmpty {
                return await finishOrderedIDs(
                    literalIDs,
                    rankKeyword: keyword,
                    inferredFacetTerms: facetPlan.inferredFacetTerms
                )
            }
            guard facetPlan.allowsSingleTermZeroHitSemanticFallback else {
                return KeywordResults(items: [])
            }
            prefetchedLiteralIDs = literalIDs
        }

        // Branch 2: Mixed facet + semantic query (e.g. "image finder sunset", "图片 sunset", "微信 发票").
        // Strip recognized facet/app terms before embedding (avoiding vector pollution and 300D/512D
        // language-space hijack) and pre-filter vec0 by the inferred facets. Automatically falls back
        // to full-query hybrid search if neither vector nor literal hits satisfy the inferred facets.
        if facetPlan.isMixedFacetSemantic {
            let strippedNormalized = SemanticSearchService.normalizedSemanticText(facetPlan.semanticResidualQuery)
            let strippedVector = await semantic.queryVector(for: strippedNormalized)
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }

            if !securityMode {
                if let strippedVector {
                    let candidateLimit = semantic.vectorCandidateLimit(for: effectiveLimit, query: strippedNormalized)
                    async let facetNeighbors = sqlManager.searchVecCandidates(
                        queryVector: strippedVector,
                        limit: candidateLimit,
                        typeFilter: typeFilter,
                        tagId: tag,
                        extraFilter: facetPlan.combinedVecFilter
                    )
                    async let literals = fetchLiteralIDs()
                    let (facetCandidates, matches) = await (facetNeighbors, literals)
                    prefetchedLiteralIDs = matches
                    guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }

                    let maxDistance = min(
                        semantic.maxDistance(for: strippedNormalized),
                        SemanticSearchService.inferredFacetMaxDistance
                    )
                    let facetVectorIDs = facetCandidates
                        .filter { $0.distance <= maxDistance }
                        .map(\.id)

                    if !facetVectorIDs.isEmpty {
                        let orderedIDs = fuseSemanticCandidates(vectorIDs: facetVectorIDs, literalIDs: matches)
                        return await finishOrderedIDs(
                            orderedIDs,
                            rankKeyword: keyword,
                            inferredFacetTerms: facetPlan.inferredFacetTerms
                        )
                    }

                    if !matches.isEmpty,
                       let inferredFilter = facetPlan.inferredSQLFilter,
                       await sqlManager.anyRowMatchesFilter(ids: matches, filter: inferredFilter) {
                        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
                        return await finishOrderedIDs(
                            matches,
                            rankKeyword: keyword,
                            inferredFacetTerms: facetPlan.inferredFacetTerms
                        )
                    }
                } else {
                    let matches = await fetchLiteralIDs()
                    prefetchedLiteralIDs = matches
                    guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
                    if !matches.isEmpty,
                       let inferredFilter = facetPlan.inferredSQLFilter,
                       await sqlManager.anyRowMatchesFilter(ids: matches, filter: inferredFilter) {
                        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
                        return await finishOrderedIDs(
                            matches,
                            rankKeyword: keyword,
                            inferredFacetTerms: facetPlan.inferredFacetTerms
                        )
                    }
                }
            } else {
                let matches = await fetchLiteralIDs()
                prefetchedLiteralIDs = matches
                guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }

                if let strippedVector {
                    let scopedFilter: Expression<Bool>?
                    if let inferredExpr = facetPlan.inferredSecurityFilterExpr {
                        scopedFilter = filter.map { $0 && inferredExpr } ?? inferredExpr
                    } else {
                        scopedFilter = filter
                    }
                    let scopedRows = await sqlManager.fetchListPage(
                        filter: scopedFilter,
                        limit: effectiveLimit,
                        cursor: nil
                    )
                    let scopedCandidates = await sqlManager.prepareSemanticCandidates(
                        in: scopedRows,
                        securityMode: true,
                        inferredFacets: facetPlan.inferredFacetTerms,
                        isCurrent: isCurrent
                    )
                    let facetVectorIDs = await semantic.rank(
                        normalizedQuery: strippedNormalized,
                        queryVector: strippedVector,
                        candidates: scopedCandidates,
                        limit: effectiveLimit,
                        minScoreOverride: SemanticSearchService.inferredFacetMinScore,
                        loadEmbeddings: { [sqlManager] expectedHashes in
                            await sqlManager.fetchSemanticEmbeddings(
                                expectedHashes: expectedHashes,
                                securityMode: true,
                                isCurrent: isCurrent
                            )
                        },
                        isCurrent: isCurrent,
                        storeEmbedding: { [sqlManager] id, textHash, vector in
                            sqlManager.scheduleSemanticEmbeddingStore(
                                id: id,
                                textHash: textHash,
                                vector: vector,
                                isCurrent: isCurrent
                            )
                        }
                    )
                    guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }

                    if !facetVectorIDs.isEmpty {
                        let orderedIDs = fuseSemanticCandidates(vectorIDs: facetVectorIDs, literalIDs: matches)
                        let prepared = Dictionary(uniqueKeysWithValues: scopedRows.compactMap { row -> (Int64, Row)? in
                            (try? row.get(Col.id)).map { ($0, row) }
                        })
                        return await finishOrderedIDs(
                            orderedIDs,
                            rankKeyword: keyword,
                            inferredFacetTerms: facetPlan.inferredFacetTerms,
                            prepared: prepared
                        )
                    }

                    if !matches.isEmpty,
                       let inferredFilter = facetPlan.inferredSQLFilter,
                       await sqlManager.anyRowMatchesFilter(ids: matches, filter: inferredFilter) {
                        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
                        return await finishOrderedIDs(
                            matches,
                            rankKeyword: keyword,
                            inferredFacetTerms: facetPlan.inferredFacetTerms
                        )
                    }
                } else if !matches.isEmpty,
                          let inferredFilter = facetPlan.inferredSQLFilter,
                          await sqlManager.anyRowMatchesFilter(ids: matches, filter: inferredFilter) {
                    guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
                    return await finishOrderedIDs(
                        matches,
                        rankKeyword: keyword,
                        inferredFacetTerms: facetPlan.inferredFacetTerms
                    )
                }
            }
        }

        // Branch 3: Full-query hybrid search (standard queries without inferred facets, plus automatic
        // fallback when facet-filtered semantic + literal search yields zero facet-satisfying hits).
        // Pass empty `inferredFacetTerms` here so a failed facet hypothesis (e.g. "finder crash log")
        // never boosts unrelated low-cosine rows from the failed facet ahead of genuine semantic hits.
        let queryVector = await semantic.queryVector(for: normalizedQuery)
        guard !Task.isCancelled, isCurrent() else {
            return KeywordResults(items: [])
        }
        guard let queryVector else {
            // Short queries still need the caller's full result window.
            let ids: [Int64]
            if let prefetchedLiteralIDs {
                ids = prefetchedLiteralIDs
            } else {
                ids = await fetchLiteralIDs()
            }
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
            return await finishOrderedIDs(ids, rankKeyword: nil, inferredFacetTerms: [])
        }

        let literalIDs: [Int64]
        if !securityMode {
            let candidateLimit = semantic.vectorCandidateLimit(for: effectiveLimit, query: normalizedQuery)
            let candidates: [(id: Int64, distance: Double)]
            if let existingLiterals = prefetchedLiteralIDs {
                candidates = await sqlManager.searchVecCandidates(
                    queryVector: queryVector,
                    limit: candidateLimit,
                    typeFilter: typeFilter,
                    tagId: tag,
                    extraFilter: ruleFilterClause
                )
                literalIDs = existingLiterals
            } else {
                // The vector and text reads use independent database readers.
                async let neighbors = sqlManager.searchVecCandidates(
                    queryVector: queryVector,
                    limit: candidateLimit,
                    typeFilter: typeFilter,
                    tagId: tag,
                    extraFilter: ruleFilterClause
                )
                async let literals = fetchLiteralIDs()
                let (fetchedCandidates, matches) = await (neighbors, literals)
                candidates = fetchedCandidates
                literalIDs = matches
            }
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
            if !candidates.isEmpty {
                let maxDistance = semantic.maxDistance(for: normalizedQuery)
                let vectorIDs = candidates.filter { $0.distance <= maxDistance }.map(\.id)
                let orderedIDs = fuseSemanticCandidates(vectorIDs: vectorIDs, literalIDs: literalIDs, interleave: searchQuery.isSingleTypeHint)
                return await finishOrderedIDs(
                    orderedIDs,
                    rankKeyword: keyword,
                    inferredFacetTerms: []
                )
            }
        } else {
            if let existingLiterals = prefetchedLiteralIDs {
                literalIDs = existingLiterals
            } else {
                literalIDs = await fetchLiteralIDs()
            }
        }

        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
        let rows = await sqlManager.fetchListPage(filter: filter, limit: effectiveLimit, cursor: nil)
        let candidates = await sqlManager.prepareSemanticCandidates(
            in: rows, securityMode: securityMode, isCurrent: isCurrent
        )
        let vectorIDs = await semantic.rank(
            normalizedQuery: normalizedQuery, queryVector: queryVector, candidates: candidates,
            limit: effectiveLimit,
            loadEmbeddings: { [sqlManager] expectedHashes in
                await sqlManager.fetchSemanticEmbeddings(
                    expectedHashes: expectedHashes, securityMode: securityMode, isCurrent: isCurrent
                )
            },
            isCurrent: isCurrent,
            storeEmbedding: { [sqlManager] id, textHash, vector in
                sqlManager.scheduleSemanticEmbeddingStore(id: id, textHash: textHash, vector: vector, isCurrent: isCurrent)
            }
        )
        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
        let orderedIDs = fuseSemanticCandidates(vectorIDs: vectorIDs, literalIDs: literalIDs, interleave: searchQuery.isSingleTypeHint)
        let prepared = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (Int64, Row)? in
            (try? row.get(Col.id)).map { ($0, row) }
        })
        let rankKeyword = !literalIDs.isEmpty ? keyword : nil
        return await hydrateHybridResults(
            orderedIDs,
            filter: filter,
            keyword: rankKeyword,
            searchQuery: rankKeyword == nil ? nil : scoringQuery,
            inferredFacetTerms: [],
            titleKeyword: projectFirstPage ? keyword : nil,
            limit: effectiveLimit,
            securityMode: securityMode,
            isCurrent: isCurrent,
            prepared: prepared
        )
    }

    private func projectHybridWindow(
        _ ids: [Int64],
        keyword: String,
        searchQuery: SearchQuery?,
        inferredFacetTerms: [SearchQueryTerm] = [],
        filter: Expression<Bool>?,
        limit: Int
    ) async -> KeywordResults? {
        guard let projection = await sqlManager.projectHybridSearch(ids: ids, filter: filter) else { return nil }
        let orderedIDs = await Self.rankProjectedHybridIDs(
            ids,
            entries: projection.entries,
            keyword: keyword,
            searchQuery: searchQuery,
            inferredFacetTerms: inferredFacetTerms,
            limit: limit
        )
        guard !Task.isCancelled else { return nil }
        let pageIDs = Array(orderedIDs.prefix(Const.pageSize))
        guard let rows = await sqlManager.hydrateHybridSearch(ids: pageIDs, filter: filter, projection: projection) else { return nil }
        let items = await mapRowsToItems(rows)
        let byID = Dictionary(items.compactMap { item in item.id.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })
        let orderedItems = pageIDs.compactMap { byID[$0] }
        guard orderedItems.count == pageIDs.count else { return nil }
        return KeywordResults(items: orderedItems, orderedIDs: orderedIDs)
    }

    private nonisolated static func hybridLexicalScore(
        semantic: SemanticSearchService,
        queryKey: String,
        rawQuery: String,
        preparedQuery: SearchQueryMatcher.PreparedQuery?,
        preparedInferredFacets: [SearchQueryMatcher.PreparedTerm],
        candidate: SearchCandidate
    ) -> (strength: Int, subScore: Int) {
        let effectiveRaw: String
        let effectiveKey: String
        if let preparedQuery, preparedQuery.query.isSingleQuotedPhrase {
            effectiveRaw = preparedQuery.phrase
            effectiveKey = semantic.lexicalMatchKey(for: effectiveRaw)
        } else {
            effectiveRaw = rawQuery
            effectiveKey = queryKey
        }
        let base = semantic.lexicalMatchStrength(
            queryKey: effectiveKey,
            rawQuery: effectiveRaw,
            text: candidate.text,
            title: candidate.title.isEmpty ? nil : candidate.title,
            appName: candidate.appName
        )
        if base >= 2 {
            return (base, preparedQuery != nil ? Int.max : 0)
        }
        if base == 1 {
            if preparedQuery?.query.isMultiTerm == true {
                return (2, Int.max - 1)
            }
            return (1, preparedQuery != nil ? Int.max : 0)
        }
        if let preparedQuery,
           let match = SearchQueryMatcher.evaluateLiteral(preparedQuery, against: candidate) {
            if preparedQuery.query.isMultiTerm {
                if match.tier >= 3 {
                    return (2, Int.max - 1)
                }
                return (2, match.totalScore)
            }
            if match.tier >= 3 {
                return (1, Int.max)
            }
            // For a type noun alone, keep rank fusion. Otherwise the entire history
            // of screenshots can displace a close neighbor such as "photographs".
            if preparedQuery.query.isSingleTypeHint {
                return (0, 0)
            }
            return (1, match.totalScore)
        }
        if !preparedInferredFacets.isEmpty,
           SearchQueryMatcher.satisfiesAllInferredFacets(preparedInferredFacets, against: candidate) {
            return (1, 0)
        }
        return (0, 0)
    }

    @concurrent
    private nonisolated static func rankProjectedHybridIDs(
        _ ids: [Int64],
        entries: [DeckSQLManager.HybridSearchEntry],
        keyword: String,
        searchQuery: SearchQuery?,
        inferredFacetTerms: [SearchQueryTerm] = [],
        limit: Int
    ) async -> [Int64] {
        guard !Task.isCancelled else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let candidates = ids.compactMap { byID[$0] }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let semantic = SemanticSearchService.shared
        let queryKey = searchQuery == nil || trimmed.isEmpty || candidates.count < 2 ? "" : semantic.lexicalMatchKey(for: trimmed)
        let preparedQuery = searchQuery.map(SearchQueryMatcher.PreparedQuery.init)
        let preparedInferredFacets = inferredFacetTerms.map(SearchQueryMatcher.PreparedTerm.init)

        let rankedEntries: [DeckSQLManager.HybridSearchEntry]
        if queryKey.isEmpty {
            rankedEntries = candidates
        } else {
            let scored = candidates.enumerated().map { offset, entry -> (offset: Int, strength: Int, subScore: Int, entry: DeckSQLManager.HybridSearchEntry) in
                let candidate = SearchCandidate(
                    title: entry.title ?? "",
                    text: entry.text,
                    appName: entry.appName,
                    appPath: entry.appPath,
                    itemType: entry.itemType,
                    pasteboardType: entry.pasteboardType,
                    tagId: entry.tagId,
                    receivedFromLAN: entry.receivedFromLAN,
                    timestamp: entry.timestamp
                )
                let score = hybridLexicalScore(
                    semantic: semantic,
                    queryKey: queryKey,
                    rawQuery: trimmed,
                    preparedQuery: preparedQuery,
                    preparedInferredFacets: preparedInferredFacets,
                    candidate: candidate
                )
                return (offset, score.strength, score.subScore, entry)
            }
            if scored.contains(where: { $0.strength > 0 }) {
                rankedEntries = scored.sorted { lhs, rhs in
                    if lhs.strength != rhs.strength { return lhs.strength > rhs.strength }
                    if lhs.subScore != rhs.subScore { return lhs.subScore > rhs.subScore }
                    return lhs.offset < rhs.offset
                }.map(\.entry)
            } else {
                rankedEntries = candidates
            }
        }
        let effectiveTitleKeyword = (searchQuery?.isSingleQuotedPhrase == true)
            ? searchQuery!.contiguousPhrase
            : keyword
        return prioritizeTitleMatches(Array(rankedEntries.prefix(limit)), keyword: effectiveTitleKeyword, useRegex: false) { $0.title }.map(\.id)
    }

    @concurrent
    nonisolated static func rankHybridRows(
        _ rows: [Row],
        keyword: String?,
        searchQuery: SearchQuery? = nil,
        inferredFacetTerms: [SearchQueryTerm] = [],
        titleKeyword: String?,
        limit: Int,
        securityMode: Bool,
        isCurrent: @Sendable () -> Bool,
        loadKey: @Sendable () async -> SymmetricKey? = SecurityService.loadSearchKey
    ) async -> [(id: Int64, row: Row)]? {
        let semantic = SemanticSearchService.shared
        let rawQuery = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let queryKey = rawQuery.isEmpty || rows.count < 2 ? "" : semantic.lexicalMatchKey(for: rawQuery)
        let ranksBody = !queryKey.isEmpty
        let preparedQuery = ranksBody ? searchQuery.map(SearchQueryMatcher.PreparedQuery.init) : nil
        let preparedInferredFacets = ranksBody ? inferredFacetTerms.map(SearchQueryMatcher.PreparedTerm.init) : []
        typealias RankedRow = (offset: Int, id: Int64, row: Row, title: String?, subScore: Int)
        var matches = [[RankedRow]](repeating: [], count: 5)
        var key: SymmetricKey?

        func ciphertext(_ text: String?) -> Data? {
            guard let text, text.utf8.count >= 38,
                  let data = Data(base64Encoded: text), data.count >= 28 else { return nil }
            return data
        }

        func decrypt(_ raw: String, _ encrypted: Data?) -> String {
            guard let key, let encrypted, let data = SecurityService.decryptWithKeySilently(encrypted, using: key),
                  let decoded = String(data: data, encoding: .utf8) else { return raw }
            return decoded
        }

        for (offset, row) in rows.enumerated() {
            guard !Task.isCancelled, isCurrent() else { return nil }
            guard let fields = try? DeckSQLManager.ClipboardRowFields(row) else { continue }
            var title = (ranksBody || titleKeyword != nil) ? (try? row.get(Col.customTitle)) ?? nil : nil
            var text = fields.searchText
            var appName = fields.appName
            if securityMode || (try? row.get(Col.isEncrypted)) == true {
                let encryptedTitle = ciphertext(title)
                let encryptedText = ranksBody ? ciphertext(text) : nil
                let encryptedApp = ranksBody ? ciphertext(appName) : nil
                if key == nil, encryptedTitle != nil || encryptedText != nil || encryptedApp != nil {
                    key = await loadKey()
                    guard !Task.isCancelled, isCurrent(), key != nil else { return nil }
                }
                title = title.map { decrypt($0, encryptedTitle) }
                text = decrypt(text, encryptedText)
                appName = decrypt(appName, encryptedApp)
            }
            title = ClipboardItem.normalizedCustomTitle(title)
            let score: (strength: Int, subScore: Int)
            if ranksBody {
                let candidate = SearchCandidate(
                    title: title ?? "",
                    text: text,
                    appName: appName,
                    appPath: fields.appPath,
                    itemType: fields.itemType,
                    pasteboardType: fields.type,
                    tagId: fields.tagId,
                    receivedFromLAN: (try? row.get(Col.receivedFromLan)) ?? false,
                    timestamp: fields.timestamp
                )
                score = hybridLexicalScore(
                    semantic: semantic,
                    queryKey: queryKey,
                    rawQuery: rawQuery,
                    preparedQuery: preparedQuery,
                    preparedInferredFacets: preparedInferredFacets,
                    candidate: candidate
                )
            } else {
                score = (0, 0)
            }
            matches[score.strength].append((offset, fields.id, row, titleKeyword == nil ? nil : title, score.subScore))
        }
        guard !Task.isCancelled, isCurrent() else { return nil }
        // Scores are integers from 0 to 4. Within a bucket, faceted subScore ranks ahead of ties,
        // and equal scores preserve fusion order.
        var ordered: [RankedRow] = []
        ordered.reserveCapacity(min(rows.count, limit))
        for bucketIndex in stride(from: matches.count - 1, through: 0, by: -1) {
            var bucket = matches[bucketIndex]
            if bucket.count > 1, bucket.contains(where: { $0.subScore > 0 }) {
                bucket.sort { lhs, rhs in
                    if lhs.subScore != rhs.subScore { return lhs.subScore > rhs.subScore }
                    return lhs.offset < rhs.offset
                }
            }
            for item in bucket {
                ordered.append(item)
                if ordered.count >= limit { break }
            }
            if ordered.count >= limit { break }
        }
        var ranked = ordered
        if let titleKeyword {
            let effectiveTitleKeyword = (searchQuery?.isSingleQuotedPhrase == true)
                ? searchQuery!.contiguousPhrase
                : titleKeyword
            ranked = prioritizeTitleMatches(ranked, keyword: effectiveTitleKeyword, useRegex: false) { $0.title }
        }
        return ranked.map { ($0.id, $0.row) }
    }

    private func hydrateHybridResults(
        _ orderedIDs: [Int64],
        filter: Expression<Bool>?,
        keyword: String?,
        searchQuery: SearchQuery?,
        inferredFacetTerms: [SearchQueryTerm] = [],
        titleKeyword: String?,
        limit: Int,
        securityMode: Bool,
        isCurrent: @Sendable () -> Bool,
        prepared: [Int64: Row] = [:]
    ) async -> KeywordResults {
        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
        let missing = orderedIDs.filter { prepared[$0] == nil }
        let rows = await sqlManager.fetchRowsByIdsUnordered(ids: missing, filter: filter)
        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
        var rowsByID = prepared
        for row in rows {
            if let id = try? row.get(Col.id) { rowsByID[id] = row }
        }
        let orderedRows = orderedIDs.compactMap { rowsByID[$0] }
        if keyword != nil || titleKeyword != nil,
           let ranked = await Self.rankHybridRows(
               orderedRows,
               keyword: keyword,
               searchQuery: searchQuery,
               inferredFacetTerms: inferredFacetTerms,
               titleKeyword: titleKeyword,
               limit: limit,
               securityMode: securityMode,
               isCurrent: isCurrent
           ) {
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
            let projectsWindow = titleKeyword != nil && ranked.count > Const.pageSize
            let visible = projectsWindow ? ranked.prefix(Const.pageSize) : ranked[...]
            let items = await mapRowsToItems(visible.map(\.row))
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
            if items.count == visible.count {
                return KeywordResults(items: items, orderedIDs: projectsWindow ? ranked.map(\.id) : nil)
            }
        }

        // If a read-only key lookup failed, keep the mapper's existing key behavior.
        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
        let ordered = await mapRowsToItems(orderedRows)
        guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
        guard let keyword else { return KeywordResults(items: Array(ordered.prefix(limit))) }
        let ranked = SemanticSearchService.shared.rerankByLexicalMatch(ordered, keyword: keyword) {
            ($0.searchText, $0.displayTitle, $0.appName)
        }
        return KeywordResults(items: Array(ranked.prefix(limit)))
    }

    private func fuseSemanticCandidates(vectorIDs: [Int64], literalIDs: [Int64], interleave: Bool = false) -> [Int64] {
        guard !literalIDs.isEmpty else { return vectorIDs }
        guard !vectorIDs.isEmpty else { return literalIDs }

        // Type alone is weak evidence. Adding both ranks would let even distant
        // images crowd out close text neighbors. Direct lexical hits still rank first.
        if interleave {
            var seen = Set<Int64>()
            var ids: [Int64] = []
            ids.reserveCapacity(vectorIDs.count + literalIDs.count)
            for i in 0..<max(vectorIDs.count, literalIDs.count) {
                if i < vectorIDs.count, seen.insert(vectorIDs[i]).inserted { ids.append(vectorIDs[i]) }
                if i < literalIDs.count, seen.insert(literalIDs[i]).inserted { ids.append(literalIDs[i]) }
            }
            return ids
        }

        // Combine ranks because vector distance and literal recency have different scales.
        var scores: [Int64: Double] = [:]
        scores.reserveCapacity(vectorIDs.count + literalIDs.count)
        for ids in [literalIDs, vectorIDs] {
            for (offset, id) in ids.enumerated() {
                scores[id, default: 0] += 1 / Double(61 + offset)
            }
        }
        return scores.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key > rhs.key
        }.map(\.key)
    }
}
