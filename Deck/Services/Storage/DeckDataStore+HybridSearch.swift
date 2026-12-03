// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

extension DeckDataStore {
    func semanticSearchResults(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int,
        limit: Int,
        projectFirstPage: Bool
    ) async -> KeywordResults {
        let semantic = SemanticSearchService.shared
        let normalizedQuery = SemanticSearchService.normalizedSemanticText(keyword)
        let tag = tagId == -1 ? nil : tagId
        guard let queryVector = await semantic.queryVector(for: normalizedQuery) else {
            guard !Task.isCancelled else { return KeywordResults(items: []) }
            let rows = await sqlManager.searchWithFTS(
                keyword: keyword, typeFilter: typeFilter, tagId: tag, limit: Const.pageSize * 2
            )
            return KeywordResults(items: await mapRowsToItems(rows))
        }
        guard !Task.isCancelled else { return KeywordResults(items: []) }

        var filter: Expression<Bool>?
        if let types = typeFilter, !types.isEmpty {
            filter = types.contains(Col.itemType)
        }
        if let tag {
            let tagCondition = Col.tagId == tag
            filter = filter.map { $0 && tagCondition } ?? tagCondition
        }

        let effectiveLimit = max(limit, Const.pageSize)
        let literalIDs: [Int64]
        if !DeckUserDefaults.securityModeEnabled {
            let candidateLimit = semantic.vectorCandidateLimit(for: effectiveLimit, query: normalizedQuery)
            // The vector and text reads use independent database readers.
            async let neighbors = sqlManager.searchVecCandidates(
                queryVector: queryVector, limit: candidateLimit, typeFilter: typeFilter, tagId: tag
            )
            async let literals = sqlManager.searchWithSQLLikeIds(
                keyword: normalizedQuery, typeFilter: typeFilter, tagId: tag, limit: Const.pageSize * 2
            )
            let (candidates, matches) = await (neighbors, literals)
            literalIDs = matches
            guard !Task.isCancelled else { return KeywordResults(items: []) }
            if !candidates.isEmpty {
                let maxDistance = semantic.maxDistance(for: normalizedQuery)
                let vectorIDs = candidates.filter { $0.distance <= maxDistance }.map(\.id)
                let orderedIDs = fuseSemanticCandidates(vectorIDs: vectorIDs, literalIDs: literalIDs)
                if projectFirstPage, orderedIDs.count > Const.pageSize,
                   let window = await projectHybridWindow(orderedIDs, keyword: keyword, filter: filter, limit: effectiveLimit) {
                    return window
                }
                let items = await hydrateHybridResults(orderedIDs, filter: filter, keyword: keyword, limit: effectiveLimit)
                return KeywordResults(items: items)
            }
        } else {
            literalIDs = await sqlManager.searchFTS(
                keyword: keyword, typeFilter: typeFilter, tagId: tag, limit: Const.pageSize * 2
            )
        }

        let rows = await sqlManager.fetchListPage(filter: filter, limit: effectiveLimit, cursor: nil)
        let candidates = await mapRowsToItems(rows)
        let embeddingMap = await sqlManager.fetchSemanticEmbeddings(for: candidates)
        let ranked = await semantic.rank(
            query: keyword,
            items: candidates,
            limit: effectiveLimit,
            precomputedEmbeddings: embeddingMap
        ) { [weak sqlManager] id, textHash, vector in
            sqlManager?.scheduleSemanticEmbeddingStore(id: id, textHash: textHash, vector: vector)
        }
        guard !literalIDs.isEmpty else { return KeywordResults(items: ranked) }
        let orderedIDs = fuseSemanticCandidates(vectorIDs: ranked.compactMap(\.id), literalIDs: literalIDs)
        let items = await hydrateHybridResults(
            orderedIDs, filter: filter, keyword: keyword, limit: effectiveLimit, prepared: ranked
        )
        return KeywordResults(items: items)
    }

    private func projectHybridWindow(
        _ ids: [Int64], keyword: String, filter: Expression<Bool>?, limit: Int
    ) async -> KeywordResults? {
        guard let projection = await sqlManager.projectHybridSearch(ids: ids, filter: filter) else { return nil }
        let orderedIDs = await Self.rankProjectedHybridIDs(ids, entries: projection.entries, keyword: keyword, limit: limit)
        guard !Task.isCancelled else { return nil }
        let pageIDs = Array(orderedIDs.prefix(Const.pageSize))
        guard let rows = await sqlManager.hydrateHybridSearch(ids: pageIDs, filter: filter, projection: projection) else { return nil }
        let items = await mapRowsToItems(rows)
        let byID = Dictionary(items.compactMap { item in item.id.map { ($0, item) } }, uniquingKeysWith: { first, _ in first })
        let orderedItems = pageIDs.compactMap { byID[$0] }
        guard orderedItems.count == pageIDs.count else { return nil }
        return KeywordResults(items: orderedItems, orderedIDs: orderedIDs)
    }

    @concurrent
    private nonisolated static func rankProjectedHybridIDs(
        _ ids: [Int64], entries: [DeckSQLManager.HybridSearchEntry], keyword: String, limit: Int
    ) async -> [Int64] {
        guard !Task.isCancelled else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let candidates = ids.compactMap { byID[$0] }
        let ranked = SemanticSearchService.shared.rerankByLexicalMatch(candidates, keyword: keyword) {
            ($0.text, $0.title, $0.appName)
        }
        return prioritizeTitleMatches(Array(ranked.prefix(limit)), keyword: keyword, useRegex: false) { $0.title }.map(\.id)
    }

    private func hydrateHybridResults(
        _ orderedIDs: [Int64], filter: Expression<Bool>?,
        keyword: String, limit: Int, prepared: [ClipboardItem] = []
    ) async -> [ClipboardItem] {
        guard !Task.isCancelled else { return [] }
        var itemsByID: [Int64: ClipboardItem] = [:]
        itemsByID.reserveCapacity(orderedIDs.count)
        for item in prepared {
            if let id = item.id { itemsByID[id] = item }
        }
        let missingIDs = orderedIDs.filter { itemsByID[$0] == nil }
        let rows = await sqlManager.fetchRowsByIdsUnordered(ids: missingIDs, filter: filter)
        for item in await mapRowsToItems(rows) {
            if let id = item.id { itemsByID[id] = item }
        }
        guard !Task.isCancelled else { return [] }
        let ordered = orderedIDs.compactMap { itemsByID[$0] }
        let ranked = SemanticSearchService.shared.rerankByLexicalMatch(ordered, keyword: keyword) {
            ($0.searchText, $0.displayTitle, $0.appName)
        }
        return Array(ranked.prefix(limit))
    }

    private func fuseSemanticCandidates(vectorIDs: [Int64], literalIDs: [Int64]) -> [Int64] {
        guard !literalIDs.isEmpty else { return vectorIDs }
        guard !vectorIDs.isEmpty else { return literalIDs }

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

    func mergeRows(
        primary: [Row],
        secondary: [Row],
        limit: Int
    ) -> [Row] {
        var merged: [Row] = []
        merged.reserveCapacity(min(primary.count + secondary.count, limit))
        var seen = Set<Int64>()
        seen.reserveCapacity(min(primary.count + secondary.count, limit))

        func append(_ row: Row) -> Bool {
            guard let id = try? row.get(Col.id) else { return merged.count >= limit }
            guard seen.insert(id).inserted else { return merged.count >= limit }
            merged.append(row)
            return merged.count >= limit
        }

        for row in primary where !Task.isCancelled {
            if append(row) { return merged }
        }

        for row in secondary where !Task.isCancelled {
            if append(row) { break }
        }
        return merged
    }
}
