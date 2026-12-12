// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

extension DeckSQLManager {
    nonisolated struct FacetedMatch: Sendable {
        let id: Int64
        let timestamp: Int64
        let score: SearchMatchScore

        static func ranksBefore(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.score.tier != rhs.score.tier { return lhs.score.tier > rhs.score.tier }
            if lhs.score.tier < 3 && lhs.score.totalScore != rhs.score.totalScore {
                return lhs.score.totalScore > rhs.score.totalScore
            }
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
            return lhs.id > rhs.id
        }
    }

    // MARK: - Public Faceted Search Entry Points

    func searchFacetedLiteralRows(
        query: SearchQuery,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        extraFilter: SQLFilterClause? = nil,
        encryptedAppFilter: SearchRuleFilters.AppFilter? = nil,
        limit: Int
    ) async -> [Row] {
        guard !Task.isCancelled, !query.isEmpty, limit > 0 else { return [] }
        let ids = await searchFacetedLiteralIds(
            query: query,
            typeFilter: typeFilter,
            tagId: tagId,
            extraFilter: extraFilter,
            encryptedAppFilter: encryptedAppFilter,
            limit: limit
        )
        guard !Task.isCancelled, !ids.isEmpty else { return [] }
        let rows = await fetchRowsForIds(ids, typeFilter: typeFilter, tagId: tagId, extraFilter: extraFilter)
        guard rows.count > 1 else { return rows }

        var rowsById: [Int64: Row] = [:]
        rowsById.reserveCapacity(rows.count)
        for row in rows {
            if let id = try? row.get(Col.id) {
                rowsById[id] = row
            }
        }
        return ids.compactMap { rowsById[$0] }
    }

    @concurrent
    nonisolated func searchFacetedLiteralIds(
        query: SearchQuery,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        extraFilter: SQLFilterClause? = nil,
        encryptedAppFilter: SearchRuleFilters.AppFilter? = nil,
        limit: Int
    ) async -> [Int64] {
        guard !Task.isCancelled, !query.isEmpty, limit > 0 else { return [] }
        let safeLimit = max(1, limit)

        // Security mode encrypts search_text, app_name, and custom_title at rest.
        if let scope = encryptedSearchScope {
            return await searchEncryptedFaceted(
                query: query,
                typeFilter: typeFilter,
                tagId: tagId,
                extraFilter: extraFilter,
                appFilter: encryptedAppFilter,
                limit: safeLimit,
                scope: scope
            )
        }

        guard !query.raw.utf8.contains(0),
              query.terms.allSatisfy({ !$0.raw.utf8.contains(0) }) else {
            return []
        }

        // Fast path: single plain term or single quoted phrase.
        if query.isSinglePlainTerm || query.isSingleQuotedPhrase {
            return await searchWithSQLLikeIds(
                keyword: query.contiguousPhrase,
                typeFilter: typeFilter,
                tagId: tagId,
                extraFilter: extraFilter,
                limit: safeLimit,
                allowCompactAppMatch: !query.isSingleQuotedPhrase
            )
        }

        // Single term with facet hints (e.g. "image", "text", "png", "jpeg", "today"):
        // fetch direct lexical matches first so high-cardinality types never bury literal hits.
        if query.terms.count == 1, let term = query.terms.first {
            let expandsAppAlias = SearchAppAliases.hasAlias(forQuery: term.raw)
            let directIDs = await searchWithSQLLikeIds(
                keyword: term.raw,
                typeFilter: typeFilter,
                tagId: tagId,
                extraFilter: extraFilter,
                limit: safeLimit,
                allowCompactAppMatch: !expandsAppAlias
            )
            guard !Task.isCancelled else { return [] }
            if directIDs.count >= safeLimit {
                return Array(directIDs.prefix(safeLimit))
            }

            let facetFetchLimit = safeLimit + directIDs.count
            // App aliases are hints too. A recent WeChat copy must not bury older "wx.request" code.
            var facetIDs: [Int64] = []
            if expandsAppAlias {
                facetIDs = await searchHiddenAppMatchIDs(
                    keyword: term.raw, typeFilter: typeFilter, tagId: tagId,
                    extraFilter: extraFilter, limit: facetFetchLimit
                )
            }
            facetIDs += await runSingleTermFacetOnlyIds(
                term: term,
                typeFilter: typeFilter,
                tagId: tagId,
                extraFilter: extraFilter,
                limit: facetFetchLimit
            )
            guard !Task.isCancelled else { return [] }
            guard !facetIDs.isEmpty else { return directIDs }

            var merged = directIDs
            merged.reserveCapacity(min(safeLimit, directIDs.count + facetIDs.count))
            var seen = Set(directIDs)
            for id in facetIDs {
                guard merged.count < safeLimit else { break }
                if seen.insert(id).inserted {
                    merged.append(id)
                }
            }
            return merged
        }

        // Multi-term faceted conjunctive search.
        let (ranked, truncated) = await runMultiTermSearch(
            query: query, typeFilter: typeFilter, tagId: tagId, extraFilter: extraFilter, resultLimit: safeLimit
        )
        guard !Task.isCancelled else { return [] }
        guard truncated else { return ranked }

        // A capped scan can miss older literal phrases. They always rank first in
        // recency order, so there is no need to hydrate and score their bodies twice.
        let phrases = await searchWithSQLLikeIds(
            keyword: query.contiguousPhrase, typeFilter: typeFilter, tagId: tagId,
            extraFilter: extraFilter, limit: safeLimit, allowCompactAppMatch: false
        )
        guard !Task.isCancelled else { return [] }
        let seen = Set(phrases)
        return Array((phrases + ranked.filter { !seen.contains($0) }).prefix(safeLimit))
    }

    // MARK: - SQLite Query Builders

    private nonisolated func runSingleTermFacetOnlyIds(
        term: SearchQueryTerm,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause?,
        limit: Int
    ) async -> [Int64] {
        guard !Task.isCancelled, limit > 0 else { return [] }
        let facetClause = Self.facetOnlySQL(for: term)
        guard !facetClause.predicates.isEmpty else { return [] }

        let itemTypes = typeFilter ?? []
        let tag = tagId == -1 ? nil : tagId
        let cancelFlag = SQLiteCancelFlag()
        let ids: [Int64] = await withTaskCancellationHandler {
            await withReadDBAsync { db, _ -> [Int64] in
                try self.withSQLiteCancelHandler(db: db, cancelFlag: cancelFlag) {
                    var filters: [String] = ["is_encrypted = 0"]
                    var bindings: [Binding?] = []

                    if !itemTypes.isEmpty {
                        let placeholders = Array(repeating: "?", count: itemTypes.count).joined(separator: ",")
                        filters.append("item_type IN (\(placeholders))")
                        for type in itemTypes { bindings.append(type) }
                    }
                    if let tag {
                        filters.append("tag_id = ?")
                        bindings.append(tag)
                    }
                    if let extraFilter, !extraFilter.isEmpty {
                        filters.append(contentsOf: extraFilter.predicates)
                        bindings.append(contentsOf: extraFilter.sqliteBindings)
                    }

                    filters.append("(\(facetClause.predicates.joined(separator: " OR ")))")
                    bindings.append(contentsOf: facetClause.sqliteBindings)
                    let verifyFormat = !term.facetHints.fileExtensions.isEmpty
                    let columns = verifyFormat ? "id, type, search_text, tag_id" : "id"
                    let sql = """
                        SELECT \(columns) FROM ClipboardHistory
                        WHERE \(filters.joined(separator: " AND "))
                        ORDER BY timestamp DESC, id DESC
                    """
                    let stmt = try db.prepare(sql).bind(bindings)
                    var result: [Int64] = []
                    result.reserveCapacity(limit)
                    let prepared = SearchQueryMatcher.PreparedTerm(term)
                    while result.count < limit, let row = try stmt.failableNext() {
                        if verifyFormat, let type = row[1] as? String, type == SearchQuery.fileURLPasteboardType {
                            // A LIKE hit can be OCR rather than the actual extension.
                            let candidate = SearchCandidate(title: "", text: row[2] as? String ?? "",
                                                            appName: "", pasteboardType: type,
                                                            tagId: Int(self.bindingToInt64(row[3]) ?? -1))
                            guard SearchQueryMatcher.satisfiesAllInferredFacets([prepared], against: candidate) else { continue }
                        }
                        if let id = self.bindingToInt64(row[0]) { result.append(id) }
                    }
                    return result
                } ?? []
            } ?? []
        } onCancel: {
            cancelFlag.cancel()
        }
        return Task.isCancelled ? [] : ids
    }

    private nonisolated func runMultiTermSearch(
        query: SearchQuery,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause?,
        resultLimit: Int
    ) async -> ([Int64], Bool) {
        guard !Task.isCancelled, resultLimit > 0 else { return ([], false) }
        let limit = max(resultLimit, min(max(resultLimit * 4, 500), 2000))
        let prepared = SearchQueryMatcher.PreparedQuery(query)
        let itemTypes = typeFilter ?? []
        let tag = tagId == -1 ? nil : tagId
        let usesTrigramFTS = await ftsTokenizerMode() == true

        let orderedTerms = query.terms.sorted { lhs, rhs in
            let lhsPriority = Self.sqlTermEvaluationPriority(lhs)
            let rhsPriority = Self.sqlTermEvaluationPriority(rhs)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            return lhs.raw.count > rhs.raw.count
        }

        let cancelFlag = SQLiteCancelFlag()
        let rows: ([Int64], Bool) = await withTaskCancellationHandler {
            await withReadDBAsync { db, _ -> ([Int64], Bool) in
                try self.withSQLiteCancelHandler(db: db, cancelFlag: cancelFlag) {
                    // A complete phrase always outranks scattered matches. Use FTS only
                    // to decide whether to try the cheaper literal query, which rechecks
                    // spelling, filters and recency before we can return early.
                    let phrase = query.contiguousPhrase
                    if usesTrigramFTS, query.terms.allSatisfy({ !$0.isQuoted && !$0.hasFacetHints }),
                       self.canPrefilterWithTrigrams(phrase) {
                        let escaped = phrase.replacingOccurrences(of: "\"", with: "\"\"")
                        if try self.hasTrigramHit(db, query: "\"\(escaped)\"", atOffset: resultLimit - 1) {
                            let direct = try self.runLiteralSearch(
                                db, keyword: phrase, escaped: self.escapeForLike(phrase), itemTypes: itemTypes,
                                tag: tag, extraFilter: extraFilter, limit: resultLimit, allowCompactAppMatch: false
                            )
                            if direct.count == resultLimit { return (direct, false) }
                        }
                    }

                    let distinctApps = try self.loadDistinctAppsOnReader(db)

                    var appMatchesByTerm: [TermAppMatch?] = []
                    appMatchesByTerm.reserveCapacity(orderedTerms.count)
                    var ftsPreFilterTerms: [String] = []

                    for term in orderedTerms {
                        let allowAppSubstring = SearchQueryMatcher.allowsAppSubstringMatch(
                            for: term,
                            isMultiTerm: query.isMultiTerm
                        )
                        let appMatch = distinctApps.map {
                            self.matchDistinctApps(
                                raw: term.raw,
                                normalizedNoSpaces: term.normalizedNoSpaces,
                                isQuoted: term.isQuoted,
                                allowAppSubstring: allowAppSubstring,
                                multiWordAppAlias: term.multiWordAppAlias,
                                in: $0
                            )
                        }
                        appMatchesByTerm.append(appMatch)

                        if usesTrigramFTS,
                           let appMatch,
                           !appMatch.hasHiddenAppMatch,
                           !term.hasFacetHints,
                           let probe = self.trigramNeedle(term.raw) {
                            ftsPreFilterTerms.append(probe)
                        }
                    }

                    // For a required word such as 香蕉牛奶 no accent expansion is needed.
                    // Check the remaining words in SQL so "香蕉牛奶 cafe" still finds Café.
                    let required = ftsPreFilterTerms.filter { !$0.utf8.contains(where: { $0 < 128 }) }
                    var ftsCandidateIDs = try self.trigramCandidateIDs(
                        db, terms: required.isEmpty ? ftsPreFilterTerms : required, cap: max(limit, 2000)
                    )
                    let hasRequiredIDs = !required.isEmpty && ftsCandidateIDs != nil

                    var baseFilters: [String] = ["is_encrypted = 0"]
                    var baseBindings: [Binding?] = []

                    // Cover a metadata term with the union of its indexes and its literal spelling.
                    if usesTrigramFTS, !hasRequiredIDs, (ftsCandidateIDs == nil || ftsCandidateIDs!.count > limit) {
                        struct IndexedUnionCandidate {
                            let priority: Int
                            let term: SearchQueryTerm
                            let branches: [(sql: String, bindings: [Binding?])]
                        }

                        var indexedCandidates: [IndexedUnionCandidate] = []
                        indexedCandidates.reserveCapacity(orderedTerms.count)

                        for (idx, term) in orderedTerms.enumerated() {
                            guard !term.isQuoted,
                                  self.canPrefilterWithTrigrams(term.raw),
                                  let appMatch = appMatchesByTerm[idx],
                                  !appMatch.hasUnindexedHiddenAppName else {
                                continue
                            }
                            let hints = term.facetHints
                            guard !hints.matchesLAN,
                                  hints.fileExtensions.isEmpty,
                                  !hints.itemTypes.contains("text") else {
                                continue
                            }

                            var branches: [(sql: String, bindings: [Binding?])] = []
                            var priority = Int.max

                            if !hints.matchingTagIDs.isEmpty {
                                let placeholders = Array(repeating: "?", count: hints.matchingTagIDs.count).joined(separator: ",")
                                branches.append((
                                    "SELECT id FROM ClipboardHistory WHERE tag_id IN (\(placeholders))",
                                    hints.matchingTagIDs.map { $0 as Binding? }
                                ))
                                priority = min(priority, 0)
                            }
                            if let range = hints.dateRange {
                                branches.append((
                                    "SELECT id FROM ClipboardHistory WHERE timestamp >= ? AND timestamp < ?",
                                    [range.startTimestamp, range.endTimestamp]
                                ))
                                priority = min(priority, 1)
                            }
                            if !appMatch.appPaths.isEmpty {
                                let placeholders = Array(repeating: "?", count: appMatch.appPaths.count).joined(separator: ",")
                                branches.append((
                                    "SELECT id FROM ClipboardHistory WHERE app_path IN (\(placeholders))",
                                    appMatch.appPaths.map { $0 as Binding? }
                                ))
                                priority = min(priority, 2)
                            }
                            if !hints.pasteboardTypes.isEmpty || hints.matchesFileURLPasteboard {
                                var types = hints.pasteboardTypes
                                if hints.matchesFileURLPasteboard && !types.contains(SearchQuery.fileURLPasteboardType) {
                                    types.append(SearchQuery.fileURLPasteboardType)
                                }
                                let placeholders = Array(repeating: "?", count: types.count).joined(separator: ",")
                                branches.append((
                                    "SELECT id FROM ClipboardHistory WHERE type IN (\(placeholders))",
                                    types.map { $0 as Binding? }
                                ))
                                priority = min(priority, 3)
                            }
                            if !hints.itemTypes.isEmpty {
                                let placeholders = Array(repeating: "?", count: hints.itemTypes.count).joined(separator: ",")
                                branches.append((
                                    "SELECT id FROM ClipboardHistory WHERE item_type IN (\(placeholders))",
                                    hints.itemTypes.map { $0 as Binding? }
                                ))
                                priority = min(priority, 4)
                            }

                            guard !branches.isEmpty else { continue }
                            indexedCandidates.append(
                                IndexedUnionCandidate(priority: priority, term: term, branches: branches)
                            )
                        }

                        indexedCandidates.sort { lhs, rhs in
                            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                            return lhs.term.raw.count > rhs.term.raw.count
                        }

                        let unionCap = max(limit * 2, 8000)
                        for candidate in indexedCandidates {
                            if let current = ftsCandidateIDs, current.count <= limit {
                                break
                            }
                            let escaped = candidate.term.raw.replacingOccurrences(of: "\"", with: "\"\"")
                            if prepared.filenameConstraint != nil, ftsCandidateIDs == nil {
                                // A filename search must rank all matches. Keep the union inside SQLite
                                // so a common app or format cannot overflow the ID buffer and force a scan.
                                var branches = candidate.branches.map(\.sql)
                                branches.append("SELECT rowid FROM ClipboardHistory_fts WHERE ClipboardHistory_fts MATCH ?")
                                branches.append("SELECT id FROM ClipboardHistory WHERE \(Self.foldedSearchRowsSQL)")
                                baseFilters.append("id IN (\(branches.joined(separator: " UNION ALL ")))")
                                baseBindings.append(contentsOf: candidate.branches.flatMap(\.bindings))
                                baseBindings.append("\"\(escaped)\"")
                                break
                            }
                            var unionIDs: [Int64] = []
                            var seenUnion = Set<Int64>()
                            unionIDs.reserveCapacity(min(unionCap, 256))
                            var overflowed = false

                            for branch in candidate.branches where !overflowed {
                                var bindings = branch.bindings
                                bindings.append(unionCap + 1)
                                let stmt = try db.prepare(branch.sql + " LIMIT ?").bind(bindings)
                                while let row = try stmt.failableNext() {
                                    if let id = self.bindingToInt64(row[0]), seenUnion.insert(id).inserted {
                                        if unionIDs.count >= unionCap {
                                            overflowed = true
                                            break
                                        }
                                        unionIDs.append(id)
                                    }
                                }
                            }

                            if !overflowed {
                                let ftsStmt = try db.prepare("""
                                    SELECT rowid FROM ClipboardHistory_fts
                                    WHERE ClipboardHistory_fts MATCH ?
                                    LIMIT ?
                                """).bind("\"\(escaped)\"", unionCap + 1)
                                while let row = try ftsStmt.failableNext() {
                                    if let id = self.bindingToInt64(row[0]), seenUnion.insert(id).inserted {
                                        if unionIDs.count >= unionCap {
                                            overflowed = true
                                            break
                                        }
                                        unionIDs.append(id)
                                    }
                                }
                            }

                            guard !overflowed else { continue }
                            ftsCandidateIDs = ftsCandidateIDs?.filter { seenUnion.contains($0) } ?? unionIDs
                        }
                    }

                    if !hasRequiredIDs, let indexed = ftsCandidateIDs {
                        ftsCandidateIDs = try self.includingFoldedCandidates(db, ids: indexed, cap: max(limit, 2000))
                    }

                    if !itemTypes.isEmpty {
                        let placeholders = Array(repeating: "?", count: itemTypes.count).joined(separator: ",")
                        baseFilters.append("item_type IN (\(placeholders))")
                        for type in itemTypes { baseBindings.append(type) }
                    }
                    if let tag {
                        baseFilters.append("tag_id = ?")
                        baseBindings.append(tag)
                    }
                    if let extraFilter, !extraFilter.isEmpty {
                        baseFilters.append(contentsOf: extraFilter.predicates)
                        baseBindings.append(contentsOf: extraFilter.sqliteBindings)
                    }

                    for (idx, term) in orderedTerms.enumerated() {
                        let clause = self.multiFacetSQL(
                            for: term,
                            appMatch: appMatchesByTerm[idx],
                            phrase: query.contiguousPhrase
                        )
                        guard !clause.predicates.isEmpty else { continue }
                        baseFilters.append("(\(clause.predicates.joined(separator: " OR ")))")
                        baseBindings.append(contentsOf: clause.sqliteBindings)
                    }

                    // Rank before truncating. Keep only the score, timestamp and ID
                    // so a dense filename query doesn't retain all matching bodies.
                    var matches: [FacetedMatch] = []
                    matches.reserveCapacity(min(limit, 128))
                    let columns = """
                        SELECT id, timestamp, search_text, app_name, app_path, IFNULL(custom_title, ''),
                               item_type, type, tag_id, IFNULL(received_from_lan, 0)
                        FROM ClipboardHistory
                        """
                    func rankedIDs() -> [Int64] {
                        matches.sorted(by: FacetedMatch.ranksBefore).prefix(resultLimit).map(\.id)
                    }
                    func collect(_ stmt: Statement, capped: Bool) throws -> Bool {
                        var count = 0
                        while let row = try stmt.failableNext() {
                            if cancelFlag.isCancelled { break }
                            if capped && count == limit { return true }
                            count += 1
                            if let match = self.scoreFacetedRow(row, prepared: prepared) {
                                matches.append(match)
                                if matches.count == 2 * limit {
                                    matches.sort(by: FacetedMatch.ranksBefore)
                                    matches.removeLast(limit)
                                }
                            }
                        }
                        return false
                    }

                    if let ftsCandidateIDs {
                        for chunk in ftsCandidateIDs.chunked(into: 900) {
                            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                            let filters = ["id IN (\(placeholders))"] + baseFilters
                            let bindings: [Binding?] = chunk.map { $0 } + baseBindings
                            let sql = "\(columns) WHERE \(filters.joined(separator: " AND "))"
                            _ = try collect(db.prepare(sql).bind(bindings), capped: false)
                        }
                        return (rankedIDs(), false)
                    }

                    // For a filename hint, the oldest prefix can beat every newer
                    // interior match. Evaluate all SQL hits with bounded memory.
                    let capped = prepared.filenameConstraint == nil
                    var sql = "\(columns) WHERE \(baseFilters.joined(separator: " AND "))"
                    if capped {
                        sql += " ORDER BY timestamp DESC, id DESC LIMIT ?"
                        baseBindings.append(limit + 1)
                    }
                    let truncated = try collect(db.prepare(sql).bind(baseBindings), capped: capped)
                    return (rankedIDs(), truncated)
                } ?? ([], false)
            } ?? ([], false)
        } onCancel: {
            cancelFlag.cancel()
        }
        return Task.isCancelled ? ([], false) : rows
    }

    private nonisolated func scoreFacetedRow(
        _ row: Statement.Element, prepared: SearchQueryMatcher.PreparedQuery
    ) -> FacetedMatch? {
        guard let id = bindingToInt64(row[0]),
              let timestamp = bindingToInt64(row[1]) else { return nil }
        let searchText = (row[2] as? String) ?? ""
        let appName = (row[3] as? String) ?? ""
        let appPath = (row[4] as? String) ?? ""
        let customTitle = ((row[5] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let itemType = (row[6] as? String) ?? ""
        let pasteboardType = (row[7] as? String) ?? ""
        let tagId = Int(bindingToInt64(row[8]) ?? -1)
        let receivedFromLAN = (bindingToInt64(row[9]) ?? 0) != 0

        let candidate = SearchCandidate(
            title: customTitle, text: searchText, appName: appName, appPath: appPath,
            itemType: itemType, pasteboardType: pasteboardType, tagId: tagId,
            receivedFromLAN: receivedFromLAN, timestamp: timestamp
        )
        guard let score = SearchQueryMatcher.evaluateLiteral(prepared, against: candidate) else { return nil }
        return FacetedMatch(id: id, timestamp: timestamp, score: score)
    }

    private nonisolated static func sqlTermEvaluationPriority(_ term: SearchQueryTerm) -> Int {
        if term.hasFacetHints { return 0 }
        if term.raw.count >= 3 { return 1 }
        return 2
    }

    private nonisolated static func facetOnlySQL(for term: SearchQueryTerm) -> SQLFilterClause {
        guard !term.isQuoted, term.hasFacetHints else {
            return SQLFilterClause(predicates: [], bindings: [])
        }
        let hints = term.facetHints
        var predicates: [String] = []
        var bindings: [SQLFilterBinding] = []

        if !hints.itemTypes.isEmpty {
            let placeholders = Array(repeating: "?", count: hints.itemTypes.count).joined(separator: ",")
            predicates.append("item_type IN (\(placeholders))")
            for type in hints.itemTypes { bindings.append(.string(type)) }
        }
        if hints.matchesFileURLPasteboard {
            predicates.append("type = ?")
            bindings.append(.string(SearchQuery.fileURLPasteboardType))
        }
        if !hints.pasteboardTypes.isEmpty {
            let placeholders = Array(repeating: "?", count: hints.pasteboardTypes.count).joined(separator: ",")
            predicates.append("type IN (\(placeholders))")
            for type in hints.pasteboardTypes { bindings.append(.string(type)) }
        }
        if !hints.fileExtensions.isEmpty {
            var extPredicates: [String] = []
            for ext in hints.fileExtensions {
                extPredicates.append("search_text LIKE ? ESCAPE '\\'")
                extPredicates.append("search_text LIKE ? ESCAPE '\\'")
                bindings.append(.string("%.\(ext)"))
                bindings.append(.string("%.\(ext)\n%"))
            }
            predicates.append("(type = ? AND (\(extPredicates.joined(separator: " OR "))))")
            bindings.insert(.string(SearchQuery.fileURLPasteboardType), at: bindings.count - hints.fileExtensions.count * 2)
        }
        if hints.matchesLAN {
            predicates.append("received_from_lan = 1")
        }
        if !hints.matchingTagIDs.isEmpty {
            let placeholders = Array(repeating: "?", count: hints.matchingTagIDs.count).joined(separator: ",")
            predicates.append("tag_id IN (\(placeholders))")
            for id in hints.matchingTagIDs { bindings.append(.int(id)) }
        }
        if let range = hints.dateRange {
            predicates.append("(timestamp >= ? AND timestamp < ?)")
            bindings.append(.int64(range.startTimestamp))
            bindings.append(.int64(range.endTimestamp))
        }

        return SQLFilterClause(predicates: predicates, bindings: bindings)
    }

    private nonisolated func multiFacetSQL(
        for term: SearchQueryTerm,
        appMatch: TermAppMatch?,
        phrase: String
    ) -> SQLFilterClause {
        var predicates: [String] = []
        var bindings: [SQLFilterBinding] = []

        // 1. Cheap metadata column checks first so SQLite short-circuits before text scans.
        let facetClause = Self.facetOnlySQL(for: term)
        predicates.append(contentsOf: facetClause.predicates)
        bindings.append(contentsOf: facetClause.bindings)

        // 2. App matches: exact IN (...) when cached distinctApps is available (zero per-row UDFs),
        //    falling back to folded_contains + app_bundle + canonical alias exact match on writer connections.
        if let appMatch {
            if !appMatch.appNames.isEmpty {
                let placeholders = Array(repeating: "?", count: appMatch.appNames.count).joined(separator: ",")
                predicates.append("app_name IN (\(placeholders))")
                for name in appMatch.appNames { bindings.append(.string(name)) }
            }
            if !appMatch.appPaths.isEmpty {
                let placeholders = Array(repeating: "?", count: appMatch.appPaths.count).joined(separator: ",")
                predicates.append("app_path IN (\(placeholders))")
                for path in appMatch.appPaths { bindings.append(.string(path)) }
            }
        } else {
            let allowAppSubstring = SearchQueryMatcher.allowsAppSubstringMatch(for: term, isMultiTerm: true)
            if allowAppSubstring {
                predicates.append("folded_contains(?, app_name) = 1")
                bindings.append(.string(term.raw))

                predicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND folded_contains(?, app_bundle(app_path)) = 1)")
                bindings.append(.string(term.raw))
            } else {
                predicates.append("LOWER(TRIM(app_name)) = ?")
                bindings.append(.string(term.lowercased))

                predicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND LOWER(app_bundle(app_path)) = ?)")
                bindings.append(.string(term.lowercased))
            }

            if allowAppSubstring,
               !term.isQuoted,
               term.normalizedNoSpaces.count >= 3,
               !term.raw.contains(where: \.isWhitespace) {
                predicates.append("(app_name LIKE '% %' AND folded_contains(?, REPLACE(app_name, ' ', '')) = 1)")
                bindings.append(.string(term.normalizedNoSpaces))
                predicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND app_path LIKE '% %' AND folded_contains(?, REPLACE(app_bundle(app_path), ' ', '')) = 1)")
                bindings.append(.string(term.normalizedNoSpaces))
            }
            if !term.isQuoted {
                let aliasNames = SearchAppAliases.expandedMatchNames(forQuery: term.multiWordAppAlias ?? term.raw)
                if !aliasNames.isEmpty {
                    let placeholders = Array(repeating: "?", count: aliasNames.count).joined(separator: ",")
                    predicates.append("LOWER(TRIM(app_name)) IN (\(placeholders))")
                    for alias in aliasNames { bindings.append(.string(alias)) }
                    predicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND LOWER(app_bundle(app_path)) IN (\(placeholders)))")
                    for alias in aliasNames { bindings.append(.string(alias)) }
                }
            }
        }

        // 3. Short custom_title, then search_text using zero-allocation UTF-8 folded matching.
        //    For unquoted 1-char ASCII alnum tokens in multi-term queries, skip parent directory paths
        //    on `public.file-url` rows inside SQL so scanCap is never polluted by `/Users/example/Downloads/b*.png`.
        predicates.append("(custom_title IS NOT NULL AND folded_contains(?, custom_title) = 1)")
        bindings.append(.string(term.raw))

        if SearchQueryMatcher.allowsParentPathMatch(for: term, isMultiTerm: true) {
            predicates.append("folded_contains(?, search_text) = 1")
            bindings.append(.string(term.raw))
        } else {
            predicates.append("((type != ? AND folded_contains(?, search_text) = 1) OR (type = ? AND folded_file_text_contains(?, search_text) = 1))")
            bindings.append(.string(SearchQuery.fileURLPasteboardType))
            bindings.append(.string(term.raw))
            bindings.append(.string(SearchQuery.fileURLPasteboardType))
            bindings.append(.string(term.raw))

            // Restrict isolated letters, but keep a complete phrase such as Things 3
            // in the source app or Project 7 in a directory.
            predicates.append("(type = ? AND folded_contains(?, search_text) = 1)")
            bindings.append(.string(SearchQuery.fileURLPasteboardType))
            bindings.append(.string(phrase))
            predicates.append("folded_contains(?, app_name) = 1 OR folded_contains(?, app_bundle(app_path)) = 1")
            bindings.append(.string(phrase))
            bindings.append(.string(phrase))
        }

        return SQLFilterClause(predicates: predicates, bindings: bindings)
    }

    // MARK: - Security Mode Faceted Search

    private nonisolated func searchEncryptedFaceted(
        query: SearchQuery,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause?,
        appFilter: SearchRuleFilters.AppFilter?,
        limit: Int,
        scope: UInt64
    ) async -> [Int64] {
        let prepared = SearchQueryMatcher.PreparedQuery(query)
        var matches: [FacetedMatch] = []
        matches.reserveCapacity(min(limit, 128))
        var directCount = 0
        let batchSize = 500
        var cursor: RowCursor? = nil
        var scanned = 0
        let maxScan = min(max(5000, limit * 200), 20000)

        // A full secondary bucket says nothing about older contiguous matches.
        while scanned < maxScan, directCount < limit {
            guard !Task.isCancelled, let revision = encryptedSearchCache.revision(in: scope) else { return [] }

            let rows: [Row] = await withReadDBAsync { db, table in
                var sqlQuery = table
                    .select(
                        Col.id, Col.ts, Col.searchText, Col.appName, Col.appPath,
                        Col.customTitle, Col.itemType, Col.type, Col.tagId, Col.receivedFromLan
                    )
                    .order(Col.ts.desc, Col.id.desc)
                    .limit(batchSize)

                if let cursor { sqlQuery = sqlQuery.filter(cursor.olderRows) }
                if let types = typeFilter, !types.isEmpty {
                    sqlQuery = sqlQuery.filter(types.contains(Col.itemType))
                }
                if let tagId, tagId != -1 {
                    sqlQuery = sqlQuery.filter(Col.tagId == tagId)
                }
                if let extraFilter, !extraFilter.isEmpty {
                    sqlQuery = sqlQuery.filter(
                        SQLite.Expression<Bool>(extraFilter.predicates.joined(separator: " AND "), extraFilter.sqliteBindings)
                    )
                }
                return Array(try db.prepare(sqlQuery))
            } ?? []

            if rows.isEmpty { break }
            cursor = self.cursor(from: rows.last)

            let batchRemaining = query.isSinglePlainTerm || query.isSingleQuotedPhrase
                ? limit - directCount
                : batchSize
            let batchMatches: [FacetedMatch]
            if scanned >= batchSize, rows.count == batchSize, batchRemaining == batchSize {
                // Older batches are outside the warm prefix. Split their independent
                // decryptions across two workers with a single key lookup per batch.
                let key = await SecurityService.loadSearchKey()
                guard !Task.isCancelled, encryptedSearchCache.scope == scope else { return [] }
                let offset = scanned
                let half = rows.count / 2
                async let first = encryptedSearchCache.matchingFaceted(
                    in: Array(rows.prefix(half)), prepared: prepared, appFilter: appFilter,
                    limit: half, scope: scope, revision: revision, firstRowIndex: offset, loadKey: { key }
                )
                async let second = encryptedSearchCache.matchingFaceted(
                    in: Array(rows.dropFirst(half)), prepared: prepared, appFilter: appFilter,
                    limit: rows.count - half, scope: scope, revision: revision, firstRowIndex: offset + half, loadKey: { key }
                )
                guard let left = await first, let right = await second else { return [] }
                batchMatches = left + right
            } else {
                guard let batch = await encryptedSearchCache.matchingFaceted(
                    in: rows, prepared: prepared, appFilter: appFilter, limit: batchRemaining,
                    scope: scope, revision: revision, firstRowIndex: scanned, loadKey: SecurityService.loadSearchKey
                ) else { return [] }
                batchMatches = batch
            }

            directCount += batchMatches.count(where: { $0.score.tier >= 3 })
            matches.append(contentsOf: batchMatches)
            if matches.count > max(batchSize, 2 * limit) {
                matches.sort(by: FacetedMatch.ranksBefore)
                matches.removeLast(matches.count - limit)
            }

            scanned += rows.count
            if rows.count < batchSize { break }
        }

        guard !Task.isCancelled, encryptedSearchCache.scope == scope else { return [] }

        matches.sort(by: FacetedMatch.ranksBefore)
        return matches.prefix(limit).map(\.id)
    }
}
