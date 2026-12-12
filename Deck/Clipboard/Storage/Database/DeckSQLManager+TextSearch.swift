// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3
import os.lock

extension DeckSQLManager {
    private func buildFTSQuery(from keyword: String, useTrigram: Bool) -> String {
        let terms = keyword
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .filter { !useTrigram || $0.count >= ftsTrigramMinQueryLength }
            .map { term -> String in
                let escaped = term
                    .replacingOccurrences(of: "\"", with: "\"\"")
                    .replacingOccurrences(of: "*", with: "")
                if useTrigram {
                    return "\"\(escaped)\""
                }
                return "\"\(escaped)\"*"
            }

        return terms.joined(separator: " OR ")
    }

    private func containsCJKCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            // CJK Unified Ideographs and extensions
            (0x4E00...0x9FFF).contains(scalar.value) ||   // CJK Unified
            (0x3400...0x4DBF).contains(scalar.value) ||   // CJK Extension A
            (0x20000...0x2A6DF).contains(scalar.value) || // CJK Extension B
            (0x3000...0x303F).contains(scalar.value) ||   // CJK Symbols
            (0x3040...0x309F).contains(scalar.value) ||   // Hiragana
            (0x30A0...0x30FF).contains(scalar.value) ||   // Katakana
            (0xAC00...0xD7AF).contains(scalar.value)      // Korean Hangul
        }
    }

    private func runFTSQuery(_ ftsQuery: String, limit: Int) async -> [Int64] {
        await runFTSQuery(ftsQuery, typeFilter: nil, tagId: nil, limit: limit)
    }

    private func runFTSQuery(
        _ ftsQuery: String,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause? = nil,
        limit: Int
    ) async -> [Int64] {
        let safeLimit = max(1, limit)
        return await withReadDBAsync { db, _ in
            let hasExtraFilter = extraFilter?.isEmpty == false
            let hasFilters = (typeFilter?.isEmpty == false) || (tagId != nil && tagId != -1) || hasExtraFilter
            if !hasFilters {
                let sql = """
                    SELECT h.id
                    FROM ClipboardHistory_fts
                    JOIN ClipboardHistory h ON h.id = ClipboardHistory_fts.rowid
                    WHERE ClipboardHistory_fts MATCH ?
                      AND h.is_encrypted = 0
                    ORDER BY h.timestamp DESC, h.id DESC
                    LIMIT ?
                """
                let stmt = try db.prepare(sql).bind(ftsQuery, safeLimit)
                var ids: [Int64] = []
                ids.reserveCapacity(safeLimit)
                while let row = try stmt.failableNext() {
                    if let id = self.bindingToInt64(row[0]) {
                        ids.append(id)
                    }
                }
                return ids
            }

            var filters = [
                "h.is_encrypted = 0"
            ]
            var bindings: [Binding?] = [ftsQuery, safeLimit]

            if let types = typeFilter, !types.isEmpty {
                let placeholders = Array(repeating: "?", count: types.count).joined(separator: ",")
                filters.append("h.item_type IN (\(placeholders))")
                for type in types {
                    bindings.append(type)
                }
            }

            if let tagId, tagId != -1 {
                filters.append("h.tag_id = ?")
                bindings.append(tagId)
            }

            if let extraFilter, !extraFilter.isEmpty {
                filters.append(contentsOf: extraFilter.predicates)
                bindings.append(contentsOf: extraFilter.sqliteBindings)
            }

            bindings.append(safeLimit)
            let sql = """
                WITH fts_ids(rowid) AS (
                    SELECT rowid
                    FROM ClipboardHistory_fts
                    WHERE ClipboardHistory_fts MATCH ?
                    ORDER BY rowid DESC
                    LIMIT ?
                )
                SELECT h.id
                FROM fts_ids
                JOIN ClipboardHistory h ON h.id = fts_ids.rowid
                WHERE \(filters.joined(separator: " AND "))
                ORDER BY h.timestamp DESC, h.id DESC
                LIMIT ?
            """
            let stmt = try db.prepare(sql).bind(bindings)
            var ids: [Int64] = []
            ids.reserveCapacity(safeLimit)
            while let row = try stmt.failableNext() {
                if let id = self.bindingToInt64(row[0]) {
                    ids.append(id)
                }
            }
            return ids
        } ?? []
    }

    nonisolated func escapeForLike(_ keyword: String) -> String {
        var escaped = keyword
        escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\")
        escaped = escaped.replacingOccurrences(of: "%", with: "\\%")
        escaped = escaped.replacingOccurrences(of: "_", with: "\\_")
        return escaped
    }

    nonisolated func canPrefilterWithTrigrams(_ keyword: String) -> Bool {
        keyword.unicodeScalars.count >= ftsTrigramMinQueryLength && !keyword.utf8.contains(0) &&
            !keyword.utf8.contains { SearchQueryMatcher.isFoldableUnicodeLeadByte($0, includeKana: true) }
    }

    /// Probe plain spellings for Latin accents. The SQL predicate still checks the
    /// original keyword, and the partial index supplies spellings such as "Café".
    nonisolated func trigramNeedle(_ keyword: String) -> String? {
        if canPrefilterWithTrigrams(keyword) { return keyword }
        guard !keyword.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let plain = keyword.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return plain.utf8.allSatisfy({ $0 < 128 }) && canPrefilterWithTrigrams(plain) ? plain : nil
    }

    /// Avoid crossing into Swift for every ID when only the size threshold matters.
    nonisolated func hasTrigramHit(_ db: Connection, query: String, atOffset offset: Int) throws -> Bool {
        try db.scalar("""
            SELECT 1 FROM ClipboardHistory_fts WHERE ClipboardHistory_fts MATCH ? LIMIT 1 OFFSET ?
            """, query, offset) != nil
    }

    /// nil means the probe cannot safely narrow the scan. An empty array is a valid result.
    nonisolated func trigramCandidateIDs(_ db: Connection, terms: [String], cap: Int) throws -> [Int64]? {
        guard !terms.isEmpty else { return nil }
        let query = terms.map { term in
            let escaped = term.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }.joined(separator: " ")
        if try hasTrigramHit(db, query: query, atOffset: cap) { return nil }
        let stmt = try db.prepare("""
            SELECT rowid FROM ClipboardHistory_fts WHERE ClipboardHistory_fts MATCH ? LIMIT ?
            """).bind(query, cap + 1)
        var ids: [Int64] = []
        while let row = try stmt.failableNext() {
            if let id = bindingToInt64(row[0]) { ids.append(id) }
            if ids.count > cap { return nil }
        }
        return ids
    }

    /// Trigrams don't remove accents. Include potential folded matches even on a nonempty FTS hit.
    nonisolated func includingFoldedCandidates(_ db: Connection, ids: [Int64], cap: Int) throws -> [Int64]? {
        guard ids.count <= cap else { return nil }
        let stmt = try db.prepare("""
            SELECT id FROM ClipboardHistory WHERE \(Self.foldedSearchRowsSQL) LIMIT ?
            """).bind(cap + 1)
        var candidates = Set(ids)
        while let row = try stmt.failableNext() {
            if let id = bindingToInt64(row[0]) { candidates.insert(id) }
            if candidates.count > cap { return nil }
        }
        return Array(candidates)
    }

    @concurrent nonisolated func searchWithSQLLikeIds(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause? = nil,
        limit: Int,
        allowCompactAppMatch: Bool = true
    ) async -> [Int64] {
        guard !Task.isCancelled else { return [] }
        let escaped = escapeForLike(keyword)
        let trigram: String?
        if let probe = trigramNeedle(keyword), await ftsTokenizerMode() == true {
            trigram = probe
        } else {
            trigram = nil
        }
        let itemTypes = typeFilter ?? []
        let tag = tagId == -1 ? nil : tagId

        let cancelFlag = SQLiteCancelFlag()
        let ids: [Int64] = await withTaskCancellationHandler {
            await withReadDBAsync { db, _ -> [Int64] in
                try self.withSQLiteCancelHandler(db: db, cancelFlag: cancelFlag) {
                    if extraFilter?.isEmpty == false || !allowCompactAppMatch ||
                        DispatchQueue.getSpecific(key: self.dbReadQueueKey) == nil {
                        return try self.runLiteralSearch(
                            db, keyword: keyword, escaped: escaped, itemTypes: itemTypes, tag: tag,
                            extraFilter: extraFilter, limit: limit, trigram: trigram, allowCompactAppMatch: allowCompactAppMatch
                        )
                    }
                    return try self.searchLiteralOnReader(
                        db, keyword: keyword, escaped: escaped, itemTypes: itemTypes, tag: tag, limit: limit,
                        trigram: trigram
                    )
                } ?? []
            } ?? []
        } onCancel: {
            cancelFlag.cancel()
        }
        return Task.isCancelled ? [] : ids
    }

    private nonisolated func searchLiteralOnReader(
        _ db: Connection, keyword: String, escaped: String, itemTypes: [String], tag: Int?, limit: Int,
        trigram: String?
    ) throws -> [Int64] {
        guard vecSearchAllowed, (1...256).contains(limit), (1...256).contains(escaped.utf8.count),
              !keyword.utf8.contains(0), itemTypes.count <= 16, itemTypes.allSatisfy({ $0.utf8.count <= 64 }),
              let generation = dbPathLock.withLock({ snapshotSearchGeneration }) else {
            completedLiteralSearch = nil
            return try runLiteralSearch(db, keyword: keyword, escaped: escaped, itemTypes: itemTypes,
                                        tag: tag, limit: limit, trigram: trigram)
        }

        let dataVersion = try db.scalar("PRAGMA data_version") as? Int64
        // A longer query can restore a folded match ("stras" misses "Straße",
        // but "strasse" matches it), so only reuse an identical query.
        if let prior = completedLiteralSearch,
           prior.generation == generation, prior.dataVersion == dataVersion, prior.tagId == tag,
           itemTypes.elementsEqual(prior.itemTypes, by: { $0.utf8.elementsEqual($1.utf8) }),
           keyword.utf8.elementsEqual(prior.keyword.utf8),
           try db.scalar("PRAGMA data_version") as? Int64 == prior.dataVersion,
           dbPathLock.withLock({ snapshotSearchGeneration }) == generation, vecSearchAllowed {
            return Array(prior.ids.prefix(limit))
        }

        completedLiteralSearch = nil
        let ids = try runLiteralSearch(db, keyword: keyword, escaped: escaped, itemTypes: itemTypes,
                                       tag: tag, limit: limit, trigram: trigram)
        // A later request for the same keyword may ask for a larger page.
        if ids.count < limit, let dataVersion, try db.scalar("PRAGMA data_version") as? Int64 == dataVersion,
           dbPathLock.withLock({ snapshotSearchGeneration }) == generation, vecSearchAllowed {
            completedLiteralSearch = CompletedLiteralSearch(keyword: keyword, itemTypes: itemTypes,
                                                            tagId: tag, generation: generation, dataVersion: dataVersion, ids: ids)
        }
        return ids
    }

    private nonisolated func literalPrefilter(
        _ db: Connection, trigram: String, limit: Int, scoped: Bool
    ) throws -> (query: String, candidates: String)? {
        let cap = 900
        var probeLimit = cap
        // For small unfiltered histories, stop probing once the term covers a
        // page and at least 10% of all rows. Gaps in IDs only overestimate size.
        if !scoped, limit < cap,
           let span = try db.scalar("SELECT (SELECT max(id) FROM ClipboardHistory) - (SELECT min(id) FROM ClipboardHistory)") as? Int64 {
            probeLimit = min(cap, max(limit, Int(span / 10)))
        }
        let escaped = trigram.replacingOccurrences(of: "\"", with: "\"\"")
        let query = "\"\(escaped)\""
        var candidates = "SELECT rowid FROM ClipboardHistory_fts WHERE ClipboardHistory_fts MATCH ?"
        if trigram.utf8.contains(where: { $0 < 128 }) {
            candidates += " UNION ALL SELECT id FROM ClipboardHistory WHERE \(Self.foldedSearchRowsSQL)"
        }
        // Probe the same union that will be used by IN. Overlap can only make us
        // switch to the ordered scan earlier, never discard a matching row.
        if try db.scalar("\(candidates) LIMIT 1 OFFSET ?", query, probeLimit) != nil { return nil }
        return (query, candidates)
    }

    nonisolated func runLiteralSearch(
        _ db: Connection,
        keyword: String,
        escaped: String,
        itemTypes: [String],
        tag: Int?,
        extraFilter: SQLFilterClause? = nil,
        limit: Int,
        trigram: String? = nil,
        allowCompactAppMatch: Bool = true
    ) throws -> [Int64] {
        let noSpaces = SearchQuery.removingSpaces(keyword.lowercased())
        var indexed: (query: String, candidates: String)?
        let distinctApps = try loadDistinctAppsOnReader(db)
        var textPredicates: [String] = []
        var bindings: [Binding?] = []

        if let distinctApps {
            let appMatch = matchDistinctApps(
                raw: keyword,
                normalizedNoSpaces: noSpaces,
                isQuoted: !allowCompactAppMatch,
                in: distinctApps
            )
            if let trigram, !appMatch.hasHiddenAppMatch {
                indexed = try? literalPrefilter(
                    db, trigram: trigram, limit: limit,
                    scoped: !itemTypes.isEmpty || tag != nil || extraFilter?.isEmpty == false
                )
            }
            if !appMatch.appNames.isEmpty {
                let placeholders = Array(repeating: "?", count: appMatch.appNames.count).joined(separator: ",")
                textPredicates.append("app_name IN (\(placeholders))")
                for name in appMatch.appNames { bindings.append(name) }
            }
            if !appMatch.appPaths.isEmpty {
                let placeholders = Array(repeating: "?", count: appMatch.appPaths.count).joined(separator: ",")
                textPredicates.append("app_path IN (\(placeholders))")
                for path in appMatch.appPaths { bindings.append(path) }
            }
        } else {
            textPredicates.append("folded_contains(?, app_name) = 1")
            bindings.append(keyword)
            textPredicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND folded_contains(?, app_bundle(app_path)) = 1)")
            bindings.append(keyword)
            if allowCompactAppMatch, noSpaces.count >= 3, !keyword.contains(where: \.isWhitespace) {
                textPredicates.append("(app_name LIKE '% %' AND folded_contains(?, REPLACE(app_name, ' ', '')) = 1)")
                bindings.append(noSpaces)
                textPredicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND app_path LIKE '% %' AND folded_contains(?, REPLACE(app_bundle(app_path), ' ', '')) = 1)")
                bindings.append(noSpaces)
            }
            if allowCompactAppMatch {
                let aliasNames = SearchAppAliases.expandedMatchNames(forQuery: keyword)
                if !aliasNames.isEmpty {
                    let placeholders = Array(repeating: "?", count: aliasNames.count).joined(separator: ",")
                    textPredicates.append("LOWER(TRIM(app_name)) IN (\(placeholders))")
                    for alias in aliasNames { bindings.append(alias) }
                    textPredicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND LOWER(app_bundle(app_path)) IN (\(placeholders)))")
                    for alias in aliasNames { bindings.append(alias) }
                }
            }
        }

        // Keep SQLite's native LIKE for ordinary text. Only rows that may need
        // Unicode folding should cross into Swift when the query itself doesn't.
        let folded = "((custom_title IS NOT NULL AND folded_contains(?, custom_title) = 1) OR folded_contains(?, search_text) = 1)"
        if escaped.utf8.count + 2 <= sqlite3_limit(db.handle, SQLITE_LIMIT_LIKE_PATTERN_LENGTH, -1), !keyword.utf8.contains(0),
           !keyword.utf8.contains(where: { SearchQueryMatcher.isFoldableUnicodeLeadByte($0, includeKana: true) }) {
            let pattern = "%\(escaped)%"
            textPredicates.append("(custom_title LIKE ? ESCAPE '\\' OR search_text LIKE ? ESCAPE '\\')")
            bindings.append(pattern)
            bindings.append(pattern)
            if keyword.utf8.contains(where: { $0 < 128 }) {
                // CASE guarantees lazy evaluation. SQLite can reorder AND operands.
                textPredicates.append("CASE WHEN id IN (SELECT id FROM ClipboardHistory WHERE \(Self.foldedSearchRowsSQL)) THEN \(folded) ELSE 0 END")
                bindings.append(keyword)
                bindings.append(keyword)
            }
        } else {
            textPredicates.append(folded)
            bindings.append(keyword)
            bindings.append(keyword)
        }

        var filters = ["(\(textPredicates.joined(separator: " OR ")))"]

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
        if let indexed {
            filters.append("id IN (\(indexed.candidates))")
            bindings.append(indexed.query)
        }

        bindings.append(limit)
        // The subset is already small. Avoid scanning the scope's timestamp index just to preserve ordering.
        let source = indexed == nil ? "ClipboardHistory" : "ClipboardHistory NOT INDEXED"
        let statement = try db.prepare("""
            SELECT id FROM \(source)
            WHERE \(filters.joined(separator: " AND "))
            ORDER BY timestamp DESC, id DESC
            LIMIT ?
        """).bind(bindings)
        var ids: [Int64] = []
        ids.reserveCapacity(max(0, limit))
        while let row = try statement.failableNext() {
            if let id = bindingToInt64(row[0]) { ids.append(id) }
        }
        return ids
    }

    /// Fast full-text search using FTS5
    /// Returns row IDs matching the search term
    func searchFTS(
        keyword: String,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        extraFilter: SQLFilterClause? = nil,
        limit: Int = 50
    ) async -> [Int64] {
        while let plan = await prepareFTSSearch(keyword) {
            let ids = await searchFTS(plan, typeFilter: typeFilter, tagId: tagId, extraFilter: extraFilter, limit: limit)
            if let scope = plan.encryptedScope, encryptedSearchCache.scope != scope { return [] }
            if plan.isEncrypted == DeckUserDefaults.securityModeEnabled { return ids }
        }
        return []
    }

    private enum FTSSearchPlan: Equatable {
        case indexed(String)
        case literal(String)
        case encrypted(String, scope: UInt64)

        var encryptedScope: UInt64? {
            if case .encrypted(_, let scope) = self { return scope }
            return nil
        }

        var isEncrypted: Bool { encryptedScope != nil }
    }

    private func prepareFTSSearch(_ keyword: String) async -> FTSSearchPlan? {
        guard !Task.isCancelled, !keyword.isEmpty else { return nil }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = encryptedSearchScope
        if let scope, dbPathLock.withLock({ snapshotSearchGeneration != nil }) {
            return .encrypted(trimmed, scope: scope)
        }

        guard let usesTrigram = await ftsTokenizerMode(), !Task.isCancelled,
              isEncryptedSearchScopeCurrent(scope) else { return nil }
        if let currentScope = encryptedSearchScope {
            return .encrypted(trimmed, scope: currentScope)
        }
        if !usesTrigram, containsCJKCharacters(trimmed) {
            return .literal(trimmed)
        }

        let query = buildFTSQuery(from: trimmed, useTrigram: usesTrigram)
        if !query.isEmpty { return .indexed(query) }
        return usesTrigram ? .literal(trimmed) : nil
    }

    nonisolated func ftsTokenizerMode() async -> Bool? {
        try? await asyncOnDBQueue { () -> Bool? in
            guard self.db != nil else { return nil }
            return self.ftsUsesTrigram
        }
    }

    private func searchFTS(
        _ plan: FTSSearchPlan,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause? = nil,
        limit: Int
    ) async -> [Int64] {
        guard !Task.isCancelled, plan.isEncrypted == DeckUserDefaults.securityModeEnabled else { return [] }
        switch plan {
        case .indexed(let query):
            return await runFTSQuery(query, typeFilter: typeFilter, tagId: tagId, extraFilter: extraFilter, limit: limit)
        case .literal(let keyword):
            return await searchWithSQLLikeIds(keyword: keyword, typeFilter: typeFilter, tagId: tagId, extraFilter: extraFilter, limit: limit)
        case .encrypted(let keyword, let scope):
            return await searchEncrypted(keyword: keyword, typeFilter: typeFilter, tagId: tagId, extraFilter: extraFilter, limit: limit, scope: scope)
        }
    }

    /// Search ciphertext fields in recency order using bounded batches.
    private func searchEncrypted(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause? = nil,
        limit: Int,
        scope: UInt64
    ) async -> [Int64] {
        var matchingIds: [Int64] = []
        let lowercasedKeyword = keyword.lowercased()

        let batchSize = 500
        // Keyset pagination on a (timestamp,id) cursor; OFFSET gets slower on large tables (SQLite scans and discards the offset rows).
        var cursor: RowCursor? = nil
        var scanned = 0
        let maxScan = min(max(5000, limit * 200), 20000)

        while matchingIds.count < limit && scanned < maxScan {
            guard !Task.isCancelled, let revision = encryptedSearchCache.revision(in: scope) else { return [] }

            let rows: [Row] = await withReadDBAsync { db, table in
                var query = table
                    .select(Col.id, Col.ts, Col.searchText, Col.appName, Col.appPath, Col.customTitle)
                    .order(Col.ts.desc, Col.id.desc)
                    .limit(batchSize)

                if let cursor { query = query.filter(cursor.olderRows) }

                if let types = typeFilter, !types.isEmpty {
                    query = query.filter(types.contains(Col.itemType))
                }

                if let tagId = tagId, tagId != -1 {
                    query = query.filter(Col.tagId == tagId)
                }

                if let extraFilter, !extraFilter.isEmpty {
                    query = query.filter(
                        SQLite.Expression<Bool>(extraFilter.predicates.joined(separator: " AND "), extraFilter.sqliteBindings)
                    )
                }

                return Array(try db.prepare(query))
            } ?? []

            if rows.isEmpty { break }

            cursor = self.cursor(from: rows.last)

            guard let matches = await encryptedSearchCache.matchingIDs(
                in: rows, keyword: lowercasedKeyword, limit: limit - matchingIds.count,
                scope: scope, revision: revision, firstRowIndex: scanned, loadKey: SecurityService.loadSearchKey
            ) else { return [] }
            matchingIds.append(contentsOf: matches)

            scanned += rows.count
            if rows.count < batchSize { break }
        }

        if scanned >= maxScan && matchingIds.count < limit {
            await log.info("Security mode search reached scan limit (\(maxScan) items), results may be incomplete")
        }

        return !Task.isCancelled && encryptedSearchCache.scope == scope ? matchingIds : []
    }

    /// Search using FTS5 and return full ClipboardItem objects
    func searchWithFTS(
        keyword: String,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        extraFilter: SQLFilterClause? = nil,
        limit: Int = 50
    ) async -> [Row] {
        guard !Task.isCancelled, !keyword.isEmpty else { return [] }
        let hasExtraFilter = extraFilter?.isEmpty == false
        let hasFilters = (typeFilter?.isEmpty == false) || (tagId != nil && tagId != -1) || hasExtraFilter
        let maxLimit = min(max(limit * 20, 2000), 5000)

        var previousPlan: FTSSearchPlan?
        var searchLimit = 0
        var matchingIds: [Int64] = []
        var rows: [Row] = []
        while true {
            guard let plan = await prepareFTSSearch(keyword) else { return [] }

            // Only expand the candidate window for real FTS searches. Fallback paths
            // (security-mode in-memory search and SQL LIKE) already apply type/tag
            // filters while scanning, so increasing the limit just repeats expensive
            // work without discovering a later FTS candidate page.
            let shouldExpandCandidateWindow: Bool
            if case .indexed = plan {
                shouldExpandCandidateWindow = hasFilters
            } else {
                shouldExpandCandidateWindow = false
            }
            if plan != previousPlan {
                searchLimit = shouldExpandCandidateWindow ? max(limit * 2, limit) : max(1, limit)
                previousPlan = plan
            }
            matchingIds = await searchFTS(
                plan,
                typeFilter: shouldExpandCandidateWindow ? nil : typeFilter,
                tagId: shouldExpandCandidateWindow ? nil : tagId,
                extraFilter: shouldExpandCandidateWindow ? nil : extraFilter,
                limit: searchLimit
            )
            if let scope = plan.encryptedScope, encryptedSearchCache.scope != scope { return [] }
            rows = await fetchRowsForIds(matchingIds, typeFilter: typeFilter, tagId: tagId, extraFilter: extraFilter)
            if let scope = plan.encryptedScope, encryptedSearchCache.scope != scope { return [] }
            if plan.isEncrypted != DeckUserDefaults.securityModeEnabled {
                previousPlan = nil
                continue
            }

            if !shouldExpandCandidateWindow ||
                rows.count >= limit ||
                matchingIds.count < searchLimit ||
                searchLimit >= maxLimit {
                break
            }
            searchLimit = min(searchLimit * 2, maxLimit)
        }
        guard rows.count > 1 else { return rows }

        var rowsById: [Int64: Row] = [:]
        rowsById.reserveCapacity(rows.count)
        for row in rows {
            if let id = try? row.get(Col.id) {
                rowsById[id] = row
            }
        }

        var ordered: [Row] = []
        ordered.reserveCapacity(min(limit, matchingIds.count))
        for id in matchingIds {
            guard let row = rowsById[id] else { continue }
            ordered.append(row)
            if ordered.count >= limit { break }
        }
        return ordered
    }

    func fetchRowsForIds(
        _ ids: [Int64],
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause? = nil
    ) async -> [Row] {
        guard !ids.isEmpty else { return [] }

        // Chunked to stay under SQLite's variable limit
        let chunkSize = 900
        var rows: [Row] = []
        rows.reserveCapacity(ids.count)
        var start = 0
        while start < ids.count {
            guard !Task.isCancelled else { break }
            let end = min(start + chunkSize, ids.count)
            let chunk = Array(ids[start..<end])
            let chunkRows: [Row] = await withReadDBAsync { db, table in
                var query = self.listModeBaseQuery(table: table).filter(chunk.contains(Col.id))

                if let types = typeFilter, !types.isEmpty {
                    query = query.filter(types.contains(Col.itemType))
                }

                if let tagId = tagId, tagId != -1 {
                    query = query.filter(Col.tagId == tagId)
                }

                if let extraFilter, !extraFilter.isEmpty {
                    query = query.filter(
                        SQLite.Expression<Bool>(extraFilter.predicates.joined(separator: " AND "), extraFilter.sqliteBindings)
                    )
                }

                return Array(try db.prepare(query))
            } ?? []
            rows.append(contentsOf: chunkRows)
            start = end
        }
        return rows
    }

    func searchWithRegex(
        pattern: String,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        extraFilter: SQLFilterClause? = nil,
        encryptedAppFilter: SearchRuleFilters.AppFilter? = nil,
        limit: Int = 50
    ) async -> [Row] {
        guard !Task.isCancelled else { return [] }

        // Security mode must decrypt in memory before matching the regex
        if DeckUserDefaults.securityModeEnabled {
            return await searchWithRegexInMemory(
                pattern: pattern,
                typeFilter: typeFilter,
                tagId: tagId,
                extraFilter: extraFilter,
                encryptedAppFilter: encryptedAppFilter,
                limit: limit
            )
        }

        // SQLite.swift binds String as a NUL-terminated buffer.
        guard !pattern.utf8.contains(0) else { return [] }

        return await withReadDBAsync { db, table in
            var query = self.listModeBaseQuery(table: table).filter(
                Expression<Bool>(
                    "(regexp(?, search_text) OR regexp(?, custom_title) OR regexp(?, app_name))",
                    [pattern, pattern, pattern]
                )
            )

            if let types = typeFilter, !types.isEmpty {
                query = query.filter(types.contains(Col.itemType))
            }

            if let tagId = tagId, tagId != -1 {
                query = query.filter(Col.tagId == tagId)
            }

            if let extraFilter, !extraFilter.isEmpty {
                query = query.filter(
                    SQLite.Expression<Bool>(extraFilter.predicates.joined(separator: " AND "), extraFilter.sqliteBindings)
                )
            }

            query = query.order(Col.ts.desc, Col.id.desc).limit(limit)

            return Array(try db.prepare(query))
        } ?? []
    }

    /// Regex search in security mode: decrypts in memory and matches, scanning in batches.
    private func searchWithRegexInMemory(
        pattern: String,
        typeFilter: [String]?,
        tagId: Int?,
        extraFilter: SQLFilterClause? = nil,
        encryptedAppFilter: SearchRuleFilters.AppFilter? = nil,
        limit: Int
    ) async -> [Row] {
        guard let regex = RegexCache.shared.regex(for: pattern) else { return [] }

        var matchingIds: [Int64] = []
        matchingIds.reserveCapacity(limit)
        let batchSize = 500
        // Keyset pagination instead of OFFSET scanning
        var cursor: RowCursor? = nil
        var scanned = 0
        let dynamicScanFloor = max(limit * 50, 1000)
        // An app rule can discard entire batches before matching the regex.
        // Keep the same hard ceiling even for a request for one eligible row.
        let maxScan = encryptedAppFilter == nil ? min(5000, dynamicScanFloor) : 5000

        while matchingIds.count < limit && scanned < maxScan {
            guard !Task.isCancelled else { break }

            let rows: [Row] = await withReadDBAsync { db, table in
                var query = table
                    .select(Col.id, Col.ts, Col.searchText, Col.appName, Col.appPath, Col.customTitle)
                    .order(Col.ts.desc, Col.id.desc)
                    .limit(batchSize)

                if let cursor {
                    let cursorFilter = (Col.ts < cursor.timestamp) || (Col.ts == cursor.timestamp && Col.id < cursor.id)
                    query = query.filter(cursorFilter)
                }

                if let types = typeFilter, !types.isEmpty {
                    query = query.filter(types.contains(Col.itemType))
                }

                if let tagId = tagId, tagId != -1 {
                    query = query.filter(Col.tagId == tagId)
                }

                if let extraFilter, !extraFilter.isEmpty {
                    query = query.filter(
                        SQLite.Expression<Bool>(extraFilter.predicates.joined(separator: " AND "), extraFilter.sqliteBindings)
                    )
                }

                return Array(try db.prepare(query))
            } ?? []

            if rows.isEmpty { break }

            cursor = self.cursor(from: rows.last)

            for row in rows {
                guard matchingIds.count < limit else { break }
                guard !Task.isCancelled else { break }

                do {
                    let id = try row.get(Col.id)
                    let rawSearchText = try row.get(Col.searchText)
                    let rawAppName = try row.get(Col.appName)
                    let rawCustomTitle = (try? row.get(Col.customTitle)) ?? nil

                    let appName = decryptString(rawAppName)
                    if let encryptedAppFilter,
                       !encryptedAppFilter.matches(appName: appName, appPath: (try? row.get(Col.appPath)) ?? "") {
                        continue
                    }
                    let searchText = decryptString(rawSearchText)
                    let customTitle = rawCustomTitle.map { decryptString($0) } ?? ""

                    if !customTitle.isEmpty {
                        let range = NSRange(customTitle.startIndex..., in: customTitle)
                        if regex.firstMatch(in: customTitle, range: range) != nil {
                            matchingIds.append(id)
                            continue
                        }
                    }

                    if !searchText.isEmpty {
                        let range = NSRange(searchText.startIndex..., in: searchText)
                        if regex.firstMatch(in: searchText, range: range) != nil {
                            matchingIds.append(id)
                            continue
                        }
                    }

                    if !appName.isEmpty {
                        let range = NSRange(appName.startIndex..., in: appName)
                        if regex.firstMatch(in: appName, range: range) != nil {
                            matchingIds.append(id)
                            continue
                        }
                    }

                    if customTitle.isEmpty && searchText.isEmpty && appName.isEmpty {
                        let empty = ""
                        let range = NSRange(empty.startIndex..., in: empty)
                        if regex.firstMatch(in: empty, range: range) != nil {
                            matchingIds.append(id)
                        }
                    }
                } catch {
                    continue
                }
            }

            scanned += rows.count
            if rows.count < batchSize { break }

            // Yield between batches so long scans do not hog the thread.
            await Task.yield()
        }

        if scanned >= maxScan && matchingIds.count < limit {
            await log.info("Security mode regex search reached scan limit (\(maxScan) items), results may be incomplete")
        }

        guard !matchingIds.isEmpty else { return [] }

        // Chunked to stay under SQLite's variable limit
        let chunkSize = 900
        var fullRows: [Row] = []
        fullRows.reserveCapacity(matchingIds.count)
        var start = 0
        while start < matchingIds.count {
            let end = min(start + chunkSize, matchingIds.count)
            let chunk = Array(matchingIds[start..<end])
            let chunkRows: [Row] = await withReadDBAsync { db, table in
                var query = self.listModeBaseQuery(table: table).filter(chunk.contains(Col.id))

                if let types = typeFilter, !types.isEmpty {
                    query = query.filter(types.contains(Col.itemType))
                }

                if let tagId = tagId, tagId != -1 {
                    query = query.filter(Col.tagId == tagId)
                }

                return Array(try db.prepare(query))
            } ?? []
            fullRows.append(contentsOf: chunkRows)
            start = end
        }

        var rowsById: [Int64: Row] = [:]
        rowsById.reserveCapacity(fullRows.count)
        for row in fullRows {
            if let id = try? row.get(Col.id) {
                rowsById[id] = row
            }
        }

        return matchingIds.compactMap { rowsById[$0] }
    }

    func search(
        filter: SQLite.Expression<Bool>? = nil,
        order: [Expressible]? = nil,
        limit: Int? = nil,
        offset: Int? = nil,
        storageDirectory: URL? = nil
    ) async -> [Row] {
        guard !Task.isCancelled else { return [] }
        let ord = order ?? [Col.ts.desc, Col.id.desc]

        return await withReadDBAsync { db, table in
            if let storageDirectory, !Self.database(db, matches: storageDirectory) { return [] }
            var query = table.order(ord)
            if let f = filter { query = query.filter(f) }
            if let l = limit { query = query.limit(l, offset: offset ?? 0) }
            return try db.prepareRowIterator(query).map { $0 }
        } ?? []
    }
}
