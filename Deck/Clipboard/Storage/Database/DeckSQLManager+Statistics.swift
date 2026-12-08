// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    func count(typeFilter: [String]? = nil) async -> Int {
        return await withReadDBAsync { db, table in
            var query = table
            if let types = typeFilter, !types.isEmpty {
                query = query.filter(types.contains(Col.itemType))
            }
            return try db.scalar(query.count)
        } ?? 0
    }

    func countHistoryForPresentation() async -> Int {
        await withReadDBAsync { db, table in
            // data_version is local to this connection and omits its own commits.
            guard DispatchQueue.getSpecific(key: self.dbReadQueueKey) != nil,
                  self.readerDb === db,
                  sqlite3_get_autocommit(db.handle) != 0,
                  sqlite3_txn_state(db.handle, "main") == SQLITE_TXN_NONE,
                  let version = try? db.scalar("PRAGMA main.data_version") as? Int64 else {
                return try db.scalar(table.count)
            }
            if let cached = self.readerPresentationCount, cached.dataVersion == version {
                return cached.count
            }

            let count = try db.scalar(table.count)
            if (try? db.scalar("PRAGMA main.data_version") as? Int64) == version {
                self.readerPresentationCount = (version, count)
            }
            return count
        } ?? 0
    }

    var totalCount: Int {
        return withReadDB { db, table in
            return try db.scalar(table.count)
        } ?? 0
    }

    // MARK: - Lightweight Statistics Queries (avoid loading large blobs)

    func count(since timestamp: Int64) async -> Int {
        return await withReadDBAsync { db, table in
            let query = table.filter(Col.ts >= timestamp)
            return try db.scalar(query.count)
        } ?? 0
    }

    /// Fetch timestamps since the given unix timestamp (seconds).
    /// Only selects the `ts` column to keep memory stable.
    func fetchTimestamps(since timestamp: Int64) async -> [Int64] {
        guard !Task.isCancelled else { return [] }
        return await withReadDBAsync { db, table in
            let query = table
                .select(Col.ts)
                .filter(Col.ts >= timestamp)
                .order(Col.ts.desc)

            var results: [Int64] = []
            for row in try db.prepare(query) {
                results.append(try row.get(Col.ts))

                // Allow cooperative cancellation for very large datasets.
                if results.count % 2000 == 0, Task.isCancelled { break }
            }
            return results
        } ?? []
    }

    nonisolated struct Statistics: Sendable {
        nonisolated struct Count: Sendable {
            let name: String
            let count: Int
        }

        var total = 0
        /// The most frequent first.
        var types: [Count] = []
        var apps: [Count] = []
    }

    /// How many clips there are since a moment, by type and by app. Protected histories keep app names
    /// encrypted, so those are left out.
    func statistics(since timestamp: Int64) async -> Statistics {
        let namesApps = !DeckUserDefaults.securityModeEnabled
        return await withReadDBAsync { db, table in
            let recent = table.filter(Col.ts >= timestamp)
            func counts(by column: SQLite.Expression<String>) throws -> [Statistics.Count] {
                let query = recent.select(column, column.count).group(column).order(column.count.desc).limit(12)
                return try db.prepare(query).map { Statistics.Count(name: try $0.get(column), count: try $0.get(column.count)) }
            }
            return Statistics(total: try db.scalar(recent.count), types: try counts(by: Col.itemType), apps: namesApps ? try counts(by: Col.appName) : [])
        } ?? Statistics()
    }

    nonisolated struct UsageCounts: Sendable {
        var total = 0
        /// One count for each range asked for.
        var ranges: [Int] = []
        /// The most frequent first.
        var types: [Statistics.Count] = []
    }

    /// How many clips there are, how many fall into each range of timestamps, and how many there are of each type.
    /// Indexes answer all of it.
    nonisolated func usageCounts(in ranges: [Range<Int64>]) async -> UsageCounts {
        await withReadDBAsync { db, table in
            let types = table.select(Col.itemType, Col.itemType.count).group(Col.itemType).order(Col.itemType.count.desc)
            return UsageCounts(
                total: try db.scalar(table.count),
                ranges: try ranges.map { try db.scalar(table.filter(Col.ts >= $0.lowerBound && Col.ts < $0.upperBound).count) },
                types: try db.prepare(types).map { Statistics.Count(name: try $0.get(Col.itemType), count: try $0.get(Col.itemType.count)) }
            )
        } ?? UsageCounts()
    }

    nonisolated struct AppUsage: Sendable {
        /// Where the app was when its newest clip was made.
        var path: String
        var count: Int
    }

    /// The apps most clips come from. Protected histories keep paths readable, unlike app names.
    ///
    /// No index has the path, and it is stored behind the content of a clip, so this reads the whole history.
    /// It does so in slices: other reads get their turn in between, and cancelling the task ends it.
    nonisolated func mostUsedApps(limit: Int) async -> [AppUsage] {
        let slice = 2_000
        // By file name, since an app can have been in several places.
        var apps: [String: (usage: AppUsage, newestID: Int64)] = [:]
        var lastID: Int64 = 0
        while !Task.isCancelled {
            let rows = await withReadDBAsync { [lastID] db, _ in
                try db.prepare("""
                    SELECT app_path, COUNT(*), MAX(id)
                    FROM (SELECT id, app_path FROM ClipboardHistory WHERE id > ? ORDER BY id LIMIT ?)
                    GROUP BY app_path
                    """, lastID, slice).map { row in
                    (path: row[0] as? String ?? "", count: Int(self.bindingToInt64(row[1]) ?? 0), newestID: self.bindingToInt64(row[2]) ?? 0)
                }
            } ?? []
            for row in rows where !row.path.isEmpty {
                let name = (row.path as NSString).lastPathComponent
                var app = apps[name] ?? (AppUsage(path: row.path, count: 0), 0)
                app.usage.count += row.count
                if row.newestID > app.newestID {
                    app.usage.path = row.path
                    app.newestID = row.newestID
                }
                apps[name] = app
            }
            guard let newest = rows.map(\.newestID).max(), newest > lastID else { break }
            lastID = newest
        }
        return Array(apps.values.map(\.usage).sorted { ($0.count, $1.path) > ($1.count, $0.path) }.prefix(limit))
    }
}
