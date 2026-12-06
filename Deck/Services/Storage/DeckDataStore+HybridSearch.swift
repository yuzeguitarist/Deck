// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit
import Dispatch
import Observation
@preconcurrency import SQLite

extension DeckDataStore {
    func semanticSearchResults(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int,
        limit: Int,
        projectFirstPage: Bool,
        encryptedScope: UInt64?
    ) async -> KeywordResults {
        let semantic = SemanticSearchService.shared
        let normalizedQuery = SemanticSearchService.normalizedSemanticText(keyword)
        let tag = tagId == -1 ? nil : tagId
        let securityMode = encryptedScope != nil
        let storageGeneration = sqlManager.currentStorageGeneration
        let isCurrent: @Sendable () -> Bool = { [sqlManager] in
            sqlManager.currentStorageGeneration == storageGeneration &&
                DeckUserDefaults.securityModeEnabled == securityMode &&
                sqlManager.isEncryptedSearchScopeCurrent(encryptedScope)
        }
        let queryVector = await semantic.queryVector(for: normalizedQuery)
        guard !Task.isCancelled, isCurrent() else {
            return KeywordResults(items: [])
        }
        guard let queryVector else {
            let rows = await sqlManager.searchWithFTS(
                keyword: keyword, typeFilter: typeFilter, tagId: tag, limit: Const.pageSize * 2
            )
            guard isCurrent() else { return KeywordResults(items: []) }
            return KeywordResults(items: await mapRowsToItems(rows))
        }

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
        if !securityMode {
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
            guard !Task.isCancelled, isCurrent() else { return KeywordResults(items: []) }
            if !candidates.isEmpty {
                let maxDistance = semantic.maxDistance(for: normalizedQuery)
                let vectorIDs = candidates.filter { $0.distance <= maxDistance }.map(\.id)
                let orderedIDs = fuseSemanticCandidates(vectorIDs: vectorIDs, literalIDs: literalIDs)
                if projectFirstPage, orderedIDs.count > Const.pageSize,
                   let window = await projectHybridWindow(orderedIDs, keyword: keyword, filter: filter, limit: effectiveLimit),
                   isCurrent() {
                    return window
                }
                return await hydrateHybridResults(
                    orderedIDs, filter: filter, keyword: keyword, titleKeyword: projectFirstPage ? keyword : nil,
                    limit: effectiveLimit, securityMode: securityMode, isCurrent: isCurrent
                )
            }
        } else {
            literalIDs = await sqlManager.searchFTS(
                keyword: keyword, typeFilter: typeFilter, tagId: tag, limit: Const.pageSize * 2
            )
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
        let orderedIDs = fuseSemanticCandidates(vectorIDs: vectorIDs, literalIDs: literalIDs)
        let prepared = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (Int64, Row)? in
            (try? row.get(Col.id)).map { ($0, row) }
        })
        return await hydrateHybridResults(
            orderedIDs, filter: filter, keyword: literalIDs.isEmpty ? nil : keyword,
            titleKeyword: projectFirstPage ? keyword : nil, limit: effectiveLimit,
            securityMode: securityMode, isCurrent: isCurrent, prepared: prepared
        )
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

    @concurrent
    nonisolated static func rankHybridRows(
        _ rows: [Row], keyword: String?, titleKeyword: String?, limit: Int, securityMode: Bool,
        isCurrent: @Sendable () -> Bool,
        loadKey: @Sendable () async -> SymmetricKey? = SecurityService.loadSearchKey
    ) async -> [(id: Int64, row: Row)]? {
        let semantic = SemanticSearchService.shared
        let rawQuery = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let queryKey = rawQuery.isEmpty || rows.count < 2 ? "" : semantic.lexicalMatchKey(for: rawQuery)
        let ranksBody = !queryKey.isEmpty
        typealias RankedRow = (id: Int64, row: Row, title: String?)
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

        for row in rows {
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
            let strength = ranksBody
                ? semantic.lexicalMatchStrength(queryKey: queryKey, rawQuery: rawQuery, text: text,
                                                title: title, appName: appName)
                : 0
            matches[strength].append((fields.id, row, titleKeyword == nil ? nil : title))
        }
        guard !Task.isCancelled, isCurrent() else { return nil }
        // Scores are integers from 0 to 4. Each bucket preserves fusion order for ties.
        var ranked = Array(matches.reversed().joined().prefix(limit))
        if let titleKeyword {
            ranked = prioritizeTitleMatches(ranked, keyword: titleKeyword, useRegex: false) { $0.title }
        }
        return ranked.map { ($0.id, $0.row) }
    }

    private func hydrateHybridResults(
        _ orderedIDs: [Int64], filter: Expression<Bool>?, keyword: String?, titleKeyword: String?,
        limit: Int, securityMode: Bool, isCurrent: @Sendable () -> Bool, prepared: [Int64: Row] = [:]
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
               orderedRows, keyword: keyword, titleKeyword: titleKeyword, limit: limit,
               securityMode: securityMode, isCurrent: isCurrent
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
