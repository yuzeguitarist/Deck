// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3
import os.lock

extension DeckSQLManager {
    nonisolated enum SQLFilterBinding: Sendable, Equatable {
        case string(String)
        case int64(Int64)
        case int(Int)
        case bool(Bool)

        var sqliteBinding: Binding {
            switch self {
            case .string(let value): return value
            case .int64(let value): return value
            case .int(let value): return value
            case .bool(let value): return value
            }
        }
    }

    nonisolated struct SQLFilterClause: Sendable, Equatable {
        let predicates: [String]
        let bindings: [SQLFilterBinding]

        var isEmpty: Bool { predicates.isEmpty }
        var sqliteBindings: [Binding?] { bindings.map { $0.sqliteBinding } }
    }

    nonisolated final class SQLiteCancelFlag: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: false)
        func cancel() { lock.withLock { $0 = true } }
        var isCancelled: Bool { lock.withLock { $0 } }
    }

    nonisolated func withSQLiteCancelHandler<T>(
        db: Connection,
        cancelFlag: SQLiteCancelFlag,
        body: () throws -> T
    ) throws -> T? {
        guard !cancelFlag.isCancelled else { return nil }
        let ptr = Unmanaged.passUnretained(cancelFlag).toOpaque()
        sqlite3_progress_handler(db.handle, 2048, { rawPtr -> Int32 in
            guard let rawPtr else { return 0 }
            let flag = Unmanaged<SQLiteCancelFlag>.fromOpaque(rawPtr).takeUnretainedValue()
            return flag.isCancelled ? 1 : 0
        }, ptr)
        defer {
            sqlite3_progress_handler(db.handle, 0, nil, nil)
        }
        do {
            let result = try body()
            return cancelFlag.isCancelled ? nil : result
        } catch let SQLite.Result.error(_, code) where code == SQLITE_INTERRUPT {
            return nil
        } catch let SQLite.Result.extendedError(_, code) where (code & 0xFF) == SQLITE_INTERRUPT {
            return nil
        }
    }

    nonisolated struct TermAppMatch: Sendable {
        let appNames: [String]
        let appPaths: [String]
        /// True when a row matches via `.app` bundle name (when `app_name` differs, e.g. localized
        /// macOS `访达` + `Finder.app`), space-stripped app name (e.g. `googlechrome`), or a
        /// canonical bilingual/shorthand alias (e.g. `访达` -> `Finder`, `微信` -> `WeChat`, `vscode` -> `Code`).
        /// Such matches are absent from `ClipboardHistory_fts`, which only indexes raw `app_name`.
        let hasHiddenAppMatch: Bool
        /// True when a hidden app match is specific to the display name, independent of the bundle.
        let hasUnindexedHiddenAppName: Bool
    }

    // MARK: - Cached Distinct Apps (Reader Queue)

    nonisolated func loadDistinctAppsOnReader(_ db: Connection) throws -> [CachedDistinctApp]? {
        guard DispatchQueue.getSpecific(key: dbReadQueueKey) != nil,
              let generation = dbPathLock.withLock({ snapshotSearchGeneration }),
              let dataVersion = try db.scalar("PRAGMA data_version") as? Int64 else {
            return nil
        }
        if let cached = readerDistinctApps,
           cached.generation == generation,
           cached.dataVersion == dataVersion {
            return cached.apps
        }

        // Loose index scan over partial covering `idx_clipboardhistory_plaintext_app_path_name(app_path, app_name) WHERE is_encrypted = 0`.
        // O(distinctApps * log N) with zero main-table / BLOB-overflow reads after every clipboard copy.
        var apps: [CachedDistinctApp] = []
        apps.reserveCapacity(32)
        var needsFallbackDistinct = false
        let maxLooseDistinctApps = 512

        func makeDistinctApp(appPath: String, appName: String) -> CachedDistinctApp? {
            guard !appName.isEmpty || !appPath.isEmpty else { return nil }
            let bundleName = appPath.isEmpty ? "" : SearchQuery.appBundleName(from: appPath)
            let compactAppName = appName.contains(where: \.isWhitespace) ? SearchQuery.removingSpaces(appName) : ""
            let compactBundleName = bundleName.contains(where: \.isWhitespace) ? SearchQuery.removingSpaces(bundleName) : ""
            return CachedDistinctApp(
                appName: appName,
                appPath: appPath,
                bundleName: bundleName,
                compactAppName: compactAppName,
                compactBundleName: compactBundleName
            )
        }

        let firstStmt = try db.prepare("""
            SELECT app_path, app_name FROM ClipboardHistory
            WHERE is_encrypted = 0
            ORDER BY app_path ASC, app_name ASC
            LIMIT 1
        """)
        if let firstRow = try firstStmt.failableNext() {
            if let firstPath = firstRow[0] as? String, let firstName = firstRow[1] as? String {
                let samePathStmt = try db.prepare("""
                    SELECT app_path, app_name FROM ClipboardHistory
                    WHERE is_encrypted = 0 AND app_path = ? AND app_name > ?
                    ORDER BY app_name ASC
                    LIMIT 1
                """)
                let nextPathStmt = try db.prepare("""
                    SELECT app_path, app_name FROM ClipboardHistory
                    WHERE is_encrypted = 0 AND app_path > ?
                    ORDER BY app_path ASC, app_name ASC
                    LIMIT 1
                """)

                var currentPath = firstPath
                var currentName = firstName
                var visited = 0
                while true {
                    visited += 1
                    if visited > maxLooseDistinctApps {
                        needsFallbackDistinct = true
                        break
                    }
                    if let entry = makeDistinctApp(appPath: currentPath, appName: currentName) {
                        apps.append(entry)
                    }
                    let nextRow: Statement.Element?
                    if let samePathNext = try samePathStmt.bind(currentPath, currentName).failableNext() {
                        nextRow = samePathNext
                    } else {
                        nextRow = try nextPathStmt.bind(currentPath).failableNext()
                    }
                    guard let nextRow else { break }
                    guard let nextPath = nextRow[0] as? String,
                          let nextName = nextRow[1] as? String else {
                        needsFallbackDistinct = true
                        break
                    }
                    currentPath = nextPath
                    currentName = nextName
                }
            } else {
                needsFallbackDistinct = true
            }
        }

        if needsFallbackDistinct {
            apps.removeAll(keepingCapacity: true)
            let stmt = try db.prepare("""
                SELECT DISTINCT app_path, app_name FROM ClipboardHistory
                WHERE is_encrypted = 0
            """)
            while let row = try stmt.failableNext() {
                let appPath = (row[0] as? String) ?? ""
                let appName = (row[1] as? String) ?? ""
                if let entry = makeDistinctApp(appPath: appPath, appName: appName) {
                    apps.append(entry)
                }
            }
        }

        if try db.scalar("PRAGMA data_version") as? Int64 == dataVersion,
           dbPathLock.withLock({ snapshotSearchGeneration }) == generation {
            readerDistinctApps = (generation, dataVersion, apps)
        }
        return apps
    }

    nonisolated func matchDistinctApps(
        raw: String,
        normalizedNoSpaces: String,
        isQuoted: Bool,
        allowAppSubstring: Bool = true,
        multiWordAppAlias: String? = nil,
        hiddenOnly: Bool = false,
        in distinctApps: [CachedDistinctApp]
    ) -> TermAppMatch {
        let allowCompact = !isQuoted && normalizedNoSpaces.count >= 3 && !raw.contains(where: \.isWhitespace)
        let alias = multiWordAppAlias ?? raw
        let allowAlias = !isQuoted && SearchAppAliases.hasAlias(forQuery: alias)
        func matches(_ text: String, _ query: String) -> Bool {
            guard !text.isEmpty else { return false }
            return allowAppSubstring
                ? SearchQueryMatcher.foldedContains(query, in: text)
                : text.caseInsensitiveCompare(query) == .orderedSame
        }

        var appNames: [String] = []
        var seenNames: Set<String> = []
        var appPaths: [String] = []
        var seenPaths: Set<String> = []
        var hasHiddenAppMatch = false
        var hasUnindexedHiddenAppName = false

        for app in distinctApps {
            let directNameHit = matches(app.appName, raw)
            if hiddenOnly && directNameHit { continue }

            // A bundle can have several localized or historical display names. Only a
            // match on the bundle itself justifies including every row for its path.
            if matches(app.bundleName, raw)
                || (allowCompact && matches(app.compactBundleName, normalizedNoSpaces))
                || (allowAlias && SearchAppAliases.matches(query: alias, appName: "", bundleName: app.bundleName)) {
                if seenPaths.insert(app.appPath).inserted {
                    appPaths.append(app.appPath)
                }
            } else if directNameHit
                || (allowCompact && matches(app.compactAppName, normalizedNoSpaces))
                || (allowAlias && SearchAppAliases.matches(query: alias, appName: app.appName, bundleName: "")) {
                if !directNameHit { hasUnindexedHiddenAppName = true }
                if seenNames.insert(app.appName).inserted {
                    appNames.append(app.appName)
                }
            } else {
                continue
            }
            if !directNameHit { hasHiddenAppMatch = true }
        }

        return TermAppMatch(
            appNames: appNames,
            appPaths: appPaths,
            hasHiddenAppMatch: hasHiddenAppMatch,
            hasUnindexedHiddenAppName: hasUnindexedHiddenAppName
        )
    }

    /// Loose covering-index scan over `idx_clipboardhistory_app_path_ts_id(app_path, ...)` for
    /// Security Mode where `app_name` is encrypted at rest but `app_path` remains plaintext.
    private nonisolated func loadDistinctAppPathsOnReader(_ db: Connection) throws -> [CachedDistinctApp] {
        var apps: [CachedDistinctApp] = []
        apps.reserveCapacity(32)
        var needsFallback = false
        let maxLoosePaths = 512

        func makeApp(forPath path: String) -> CachedDistinctApp? {
            guard !path.isEmpty else { return nil }
            let bundleName = SearchQuery.appBundleName(from: path)
            guard !bundleName.isEmpty else { return nil }
            let compactBundle = bundleName.contains(where: \.isWhitespace)
                ? SearchQuery.removingSpaces(bundleName)
                : ""
            return CachedDistinctApp(
                appName: "",
                appPath: path,
                bundleName: bundleName,
                compactAppName: "",
                compactBundleName: compactBundle
            )
        }

        let firstStmt = try db.prepare("""
            SELECT app_path FROM ClipboardHistory
            ORDER BY app_path ASC
            LIMIT 1
        """)
        if let firstRow = try firstStmt.failableNext() {
            if let firstPath = firstRow[0] as? String {
                let nextStmt = try db.prepare("""
                    SELECT app_path FROM ClipboardHistory
                    WHERE app_path > ?
                    ORDER BY app_path ASC
                    LIMIT 1
                """)
                var currentPath = firstPath
                var visited = 0
                while true {
                    visited += 1
                    if visited > maxLoosePaths {
                        needsFallback = true
                        break
                    }
                    if let entry = makeApp(forPath: currentPath) {
                        apps.append(entry)
                    }
                    guard let nextRow = try nextStmt.bind(currentPath).failableNext() else { break }
                    guard let nextPath = nextRow[0] as? String else {
                        needsFallback = true
                        break
                    }
                    currentPath = nextPath
                }
            } else {
                needsFallback = true
            }
        }

        if needsFallback {
            apps.removeAll(keepingCapacity: true)
            let stmt = try db.prepare("SELECT DISTINCT app_path FROM ClipboardHistory")
            while let row = try stmt.failableNext() {
                if let path = row[0] as? String, let entry = makeApp(forPath: path) {
                    apps.append(entry)
                }
            }
        }
        return apps
    }

    /// Resolves whole-app / canonical-alias matches for unquoted query terms (no arbitrary substring
    /// matching, so short words like `a` or `in` never falsely match `Safari` or `Finder`).
    /// Used by Hybrid/Semantic search for conflict-aware facet stripping and `vec0`/Security-Mode pre-filtering.
    @concurrent
    nonisolated func resolveExactAppFacetMatches(
        for terms: [SearchQueryTerm],
        securityMode: Bool = false
    ) async -> [Int: TermAppMatch] {
        guard !Task.isCancelled, !terms.isEmpty else { return [:] }
        return await withReadDBAsync { db, _ -> [Int: TermAppMatch] in
            let distinctApps: [CachedDistinctApp]
            if securityMode {
                distinctApps = try self.loadDistinctAppPathsOnReader(db)
            } else {
                guard let loaded = try self.loadDistinctAppsOnReader(db) else { return [:] }
                distinctApps = loaded
            }
            guard !distinctApps.isEmpty else { return [:] }
            var matches: [Int: TermAppMatch] = [:]
            for (idx, term) in terms.enumerated() where !term.isQuoted {
                let match = self.matchDistinctApps(
                    raw: term.raw,
                    normalizedNoSpaces: term.normalizedNoSpaces,
                    isQuoted: false,
                    allowAppSubstring: false,
                    multiWordAppAlias: term.multiWordAppAlias,
                    in: distinctApps
                )
                if !match.appNames.isEmpty || !match.appPaths.isEmpty {
                    matches[idx] = match
                }
            }
            return matches
        } ?? [:]
    }

    /// Returns true if at least one row in `ids` satisfies `filter` (O(1) PK lookups stopping on first match).
    @concurrent
    nonisolated func anyRowMatchesFilter(
        ids: [Int64],
        filter: SQLFilterClause
    ) async -> Bool {
        guard !Task.isCancelled, !ids.isEmpty, !filter.isEmpty else { return false }
        let sample = Array(ids.prefix(200))
        return await withReadDBAsync { db, _ -> Bool in
            let placeholders = Array(repeating: "?", count: sample.count).joined(separator: ",")
            var bindings: [Binding?] = sample.map { $0 }
            bindings.append(contentsOf: filter.sqliteBindings)
            let sql = """
                SELECT 1 FROM ClipboardHistory
                WHERE id IN (\(placeholders)) AND \(filter.predicates.joined(separator: " AND "))
                LIMIT 1
            """
            let stmt = try db.prepare(sql).bind(bindings)
            return (try stmt.failableNext()) != nil
        } ?? false
    }

    /// Finds rows whose `.app` bundle stem (e.g. `访达` + `Finder.app`) or space-stripped app name
    /// (e.g. `googlechrome` -> `Google Chrome`) matches a single plain keyword even when `app_name`
    /// itself is absent from `ClipboardHistory_fts`. Returns immediately in O(distinctApps) when no
    /// hidden app matches.
    nonisolated func searchHiddenAppMatchIDs(
        keyword: String, typeFilter: [String]?, tagId: Int?, extraFilter: SQLFilterClause?, limit: Int
    ) async -> [Int64] {
        guard !Task.isCancelled, !DeckUserDefaults.securityModeEnabled, limit > 0 else { return [] }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else { return [] }
        let noSpaces = SearchQuery.removingSpaces(trimmed.lowercased())
        let itemTypes = typeFilter ?? []
        let tag = tagId == -1 ? nil : tagId

        let cancelFlag = SQLiteCancelFlag()
        let ids: [Int64] = await withTaskCancellationHandler {
            await withReadDBAsync { db, _ -> [Int64] in
                try self.withSQLiteCancelHandler(db: db, cancelFlag: cancelFlag) {
                    var appPredicates: [String] = []
                    var appBindings: [Binding?] = []

                    if let distinctApps = try self.loadDistinctAppsOnReader(db) {
                        let match = self.matchDistinctApps(
                            raw: trimmed,
                            normalizedNoSpaces: noSpaces,
                            isQuoted: false,
                            hiddenOnly: true,
                            in: distinctApps
                        )
                        let hiddenNames = match.appNames
                        let hiddenPaths = match.appPaths
                        if hiddenNames.isEmpty && hiddenPaths.isEmpty {
                            return []
                        }
                        if !hiddenNames.isEmpty {
                            let placeholders = Array(repeating: "?", count: hiddenNames.count).joined(separator: ",")
                            appPredicates.append("app_name IN (\(placeholders))")
                            for name in hiddenNames { appBindings.append(name) }
                        }
                        if !hiddenPaths.isEmpty {
                            let placeholders = Array(repeating: "?", count: hiddenPaths.count).joined(separator: ",")
                            appPredicates.append("app_path IN (\(placeholders))")
                            for path in hiddenPaths { appBindings.append(path) }
                        }
                    } else {
                        appPredicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND folded_contains(?, app_bundle(app_path)) = 1)")
                        appBindings.append(trimmed)
                        if noSpaces.count >= 3 && !trimmed.contains(where: \.isWhitespace) {
                            appPredicates.append("(app_name LIKE '% %' AND folded_contains(?, REPLACE(app_name, ' ', '')) = 1)")
                            appBindings.append(noSpaces)
                            appPredicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND app_path LIKE '% %' AND folded_contains(?, REPLACE(app_bundle(app_path), ' ', '')) = 1)")
                            appBindings.append(noSpaces)
                        }
                        let aliasNames = SearchAppAliases.expandedMatchNames(forQuery: trimmed)
                        if !aliasNames.isEmpty {
                            let placeholders = Array(repeating: "?", count: aliasNames.count).joined(separator: ",")
                            appPredicates.append("LOWER(TRIM(app_name)) IN (\(placeholders))")
                            for alias in aliasNames { appBindings.append(alias) }
                            appPredicates.append("((app_path LIKE '%.app' OR app_path LIKE '%.app/') AND LOWER(app_bundle(app_path)) IN (\(placeholders)))")
                            for alias in aliasNames { appBindings.append(alias) }
                        }
                    }

                    var filters: [String] = ["is_encrypted = 0", "(\(appPredicates.joined(separator: " OR ")))"]
                    var bindings: [Binding?] = appBindings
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
                    bindings.append(limit)

                    let sql = """
                        SELECT id FROM ClipboardHistory
                        WHERE \(filters.joined(separator: " AND "))
                        ORDER BY timestamp DESC, id DESC
                        LIMIT ?
                    """
                    let stmt = try db.prepare(sql).bind(bindings)
                    var result: [Int64] = []
                    result.reserveCapacity(min(limit, 64))
                    while let row = try stmt.failableNext() {
                        if let id = self.bindingToInt64(row[0]) {
                            result.append(id)
                        }
                    }
                    return result
                } ?? []
            } ?? []
        } onCancel: {
            cancelFlag.cancel()
        }

        return Task.isCancelled ? [] : ids
    }
}
