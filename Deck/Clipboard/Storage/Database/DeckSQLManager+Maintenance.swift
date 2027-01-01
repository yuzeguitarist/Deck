// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import os.lock

// MARK: - Maintenance helpers (storage cleanup / rollback snapshot)

extension DeckSQLManager {
    private nonisolated struct UnsafeRowBatch: @unchecked Sendable {
        let rows: [Row]
    }

    struct PageInfo: Sendable {
        let pageCount: Int64
        let freelistCount: Int64
        let pageSize: Int64

        var freelistBytes: Int64 { freelistCount * pageSize }
    }

    struct BlobRecord: Sendable {
        let id: Int64
        let blobPath: String
    }

    struct DeletionResult: Sendable {
        let ids: Set<Int64>
        var count: Int { ids.count }
        let blobPaths: [String]
        let storageDirectory: URL?
    }

    /// Fetch ids matching a filter with minimal IO (select only `id`).
    func fetchIds(filter: SQLite.Expression<Bool>, limit: Int? = nil, storageDirectory: URL) async -> [Int64] {
        await withDBAsyncBackground {
            guard let db = self.db, let table = self.table,
                  Self.database(db, matches: storageDirectory) else { return [] }
            do {
                var query = table.select(Col.id).filter(filter)
                if let limit { query = query.limit(limit) }
                return try db.prepareRowIterator(query).map { try $0.get(Col.id) }
            } catch {
                return []
            }
        } ?? []
    }

    /// Fetch `(id, blobPath)` pairs for all rows with a blob path.
    func fetchBlobRecords(storageDirectory: URL) async -> [BlobRecord] {
        await withDBAsyncBackground {
            guard let db = self.db, let table = self.table,
                  Self.database(db, matches: storageDirectory) else { return [] }
            do {
                let query = table.select(Col.id, Col.blobPath)
                    .filter(Col.blobPath != nil)
                    .order(Col.id.asc)

                var out: [BlobRecord] = []
                out.reserveCapacity(512)
                let iterator = try db.prepareRowIterator(query)
                while let row = try iterator.failableNext() {
                    if let blobPath = try row.get(Col.blobPath) {
                        out.append(BlobRecord(id: try row.get(Col.id), blobPath: blobPath))
                    }
                }
                return out
            } catch {
                return []
            }
        } ?? []
    }

    /// Fetch uniqueIds for a given id list.
    func fetchUniqueIds(ids: [Int64]) async -> [String] {
        guard !ids.isEmpty else { return [] }
        let chunks = ids.chunked(into: 500)
        var out: [String] = []
        out.reserveCapacity(min(ids.count, 1024))

        for chunk in chunks {
            let uids: [String] = await withDBAsyncBackground {
                guard let db = self.db, let table = self.table else { return [] }
                do {
                    let query = table.select(Col.uniqueId)
                        .filter(chunk.contains(Col.id))
                    var uniqueIds: [String] = []
                    uniqueIds.reserveCapacity(chunk.count)
                    for row in try db.prepare(query) {
                        uniqueIds.append(row[Col.uniqueId])
                    }
                    return uniqueIds
                } catch {
                    return []
                }
            } ?? []
            out.append(contentsOf: uids)
            await Task.yield()
        }

        return out
    }

    private nonisolated enum MaintenanceDeletionError: Error {
        case planChanged
    }

    /// Apply a one-click cleanup plan only while it still matches its rollback snapshot.
    func deleteMaintenanceBatch(
        ids: [Int64],
        repairIds: Set<Int64>,
        retentionCutoff: Int64?,
        snapshotBlobs: [BlobRecord],
        lease: BlobStorage.LifecycleLease,
        publishSnapshot: @escaping @Sendable () throws -> Void
    ) async -> Int? {
        let chunks = ids.chunked(into: 500)
        return await withDBAsyncBackground { @Sendable () -> Int? in
            guard let db = self.db, let table = self.table,
                  Self.database(db, matches: lease) else { return nil }
            do {
                var total = 0
                try db.transaction(.immediate) {
                    if let cutoff = retentionCutoff {
                        for chunk in chunks {
                            let expiryIds = repairIds.isEmpty ? chunk : chunk.filter { !repairIds.contains($0) }
                            guard !expiryIds.isEmpty else { continue }
                            let eligible = table.filter(expiryIds.contains(Col.id) && Col.ts < cutoff && Col.tagId == -1)
                            guard try db.scalar(eligible.count) == expiryIds.count else {
                                throw MaintenanceDeletionError.planChanged
                            }
                        }
                    }
                    var blobIndex = 0
                    for chunk in chunks {
                        let query = table.filter(chunk.contains(Col.id))
                        let blobQuery = query.select(Col.id, Col.blobPath)
                            .filter(Col.blobPath != nil)
                            .order(Col.id.asc)
                        let iterator = try db.prepareRowIterator(blobQuery)
                        while let row = try iterator.failableNext() {
                            guard blobIndex < snapshotBlobs.count,
                                  try row.get(Col.id) == snapshotBlobs[blobIndex].id,
                                  let path = try row.get(Col.blobPath),
                                  path.utf8.elementsEqual(snapshotBlobs[blobIndex].blobPath.utf8) else {
                                throw MaintenanceDeletionError.planChanged
                            }
                            blobIndex += 1
                        }
                        total += try Self.keepingToThisMac(db) { try db.run(query.delete()) }
                    }
                    guard total == ids.count, blobIndex == snapshotBlobs.count else {
                        throw MaintenanceDeletionError.planChanged
                    }
                    try publishSnapshot()
                }
                if total > 0 {
                    self.invalidateSearchCache()
                }
                return total
            } catch {
                return nil
            }
        } ?? nil
    }

    /// Export a rollback snapshot database containing the specified ids.
    ///
    /// This creates a small SQLite file with two tables:
    /// - ClipboardHistory
    /// - ClipboardHistory_embedding
    ///
    /// The schema is created via `CREATE TABLE AS SELECT ... WHERE 0` so it stays lightweight.
    func exportSnapshotDatabase(
        ids: [Int64], to snapshotDBPath: String, lease: BlobStorage.LifecycleLease
    ) async throws -> [BlobRecord] {
        guard !ids.isEmpty else { return [] }

        let chunks = ids.chunked(into: 500)
        let result = await withDBAsyncBackground { @Sendable () -> [BlobRecord]? in
            guard let db = self.db, Self.database(db, matches: lease) else { return nil }
            do {
                let escaped = snapshotDBPath.replacingOccurrences(of: "'", with: "''")

                // Create / replace snapshot db.
                try db.execute("ATTACH DATABASE '\(escaped)' AS snap")
                defer { try? db.execute("DETACH DATABASE snap") }

                try db.execute("DROP TABLE IF EXISTS snap.ClipboardHistory")
                try db.execute("DROP TABLE IF EXISTS snap.ClipboardHistory_embedding")

                try db.execute("CREATE TABLE snap.ClipboardHistory AS SELECT * FROM ClipboardHistory WHERE 0")
                try db.execute("CREATE TABLE snap.ClipboardHistory_embedding AS SELECT * FROM ClipboardHistory_embedding WHERE 0")

                for chunk in chunks {
                    let idList = chunk.map(String.init).joined(separator: ",")
                    try db.execute("INSERT INTO snap.ClipboardHistory SELECT * FROM ClipboardHistory WHERE id IN (\(idList))")
                    try db.execute("INSERT INTO snap.ClipboardHistory_embedding SELECT * FROM ClipboardHistory_embedding WHERE id IN (\(idList))")
                }

                guard try db.scalar("SELECT COUNT(*) FROM snap.ClipboardHistory") as? Int64 == Int64(ids.count) else {
                    return nil
                }
                let statement = try db.prepare(
                    "SELECT id, blob_path FROM snap.ClipboardHistory WHERE blob_path IS NOT NULL ORDER BY id"
                )
                var blobs: [BlobRecord] = []
                while let row = try statement.failableNext() {
                    guard let id = row[0] as? Int64, let path = row[1] as? String else { return nil }
                    blobs.append(BlobRecord(id: id, blobPath: path))
                }
                return blobs
            } catch {
                return nil
            }
        } ?? nil

        guard let result else {
            throw NSError(domain: "DeckSQLManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to export snapshot database"])
        }
        return result
    }

    /// Restore rows from a snapshot database created by `exportSnapshotDatabase`.
    /// - Returns: number of rows in the snapshot table (not necessarily all inserted if conflicts exist).
    func restoreSnapshotDatabase(from snapshotDBPath: String, lease: BlobStorage.LifecycleLease) async throws -> Int {
        let result: (ok: Bool, count: Int) = await withDBAsyncBackground {
            guard let db = self.db, Self.database(db, matches: lease) else { return (false, 0) }
            do {
                let escaped = snapshotDBPath.replacingOccurrences(of: "'", with: "''")
                try db.execute("ATTACH DATABASE '\(escaped)' AS snap")
                defer { try? db.execute("DETACH DATABASE snap") }

                let total = (try db.scalar("SELECT COUNT(*) FROM snap.ClipboardHistory") as? Int64) ?? 0

                var snapshotColumns = Set<String>()
                let infoStmt = try db.prepare("PRAGMA snap.table_info(ClipboardHistory)")
                while let infoRow = try infoStmt.failableNext() {
                    if let name = infoRow[1] as? String { snapshotColumns.insert(name) }
                }
                var cols = "id, unique_id, type, item_type, data, preview_data, timestamp, app_path, app_name, custom_title, source_anchor, search_text, content_length, tag_id, blob_path, is_temporary, is_encrypted"
                for optionalColumn in ["received_from_lan", "clipboard_representations"] where snapshotColumns.contains(optionalColumn) {
                    cols += ", \(optionalColumn)"
                }
                try db.execute("INSERT OR IGNORE INTO ClipboardHistory (\(cols)) SELECT \(cols) FROM snap.ClipboardHistory")

                // Embeddings are best-effort.
                try? db.execute("INSERT OR IGNORE INTO ClipboardHistory_embedding (id, text_hash, embedding) SELECT id, text_hash, embedding FROM snap.ClipboardHistory_embedding")

                self.invalidateSearchCache()
                return (true, Int(total))
            } catch {
                return (false, 0)
            }
        } ?? (false, 0)

        guard result.ok else {
            throw NSError(domain: "DeckSQLManager", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to restore snapshot database"])
        }
        return result.count
    }

    /// Gather current DB page statistics.
    func fetchPageInfo() async -> PageInfo {
        await withDBAsyncBackground {
            guard let db = self.db else { return PageInfo(pageCount: 0, freelistCount: 0, pageSize: 4096) }
            do {
                let pageCount = (try db.scalar("PRAGMA page_count") as? Int64) ?? 0
                let freelistCount = (try db.scalar("PRAGMA freelist_count") as? Int64) ?? 0
                let pageSize = (try db.scalar("PRAGMA page_size") as? Int64) ?? 4096
                return PageInfo(pageCount: pageCount, freelistCount: freelistCount, pageSize: pageSize)
            } catch {
                return PageInfo(pageCount: 0, freelistCount: 0, pageSize: 4096)
            }
        } ?? PageInfo(pageCount: 0, freelistCount: 0, pageSize: 4096)
    }

    /// Perform a WAL checkpoint (TRUNCATE).
    func walCheckpointTruncate() async -> Bool {
        await withDBAsyncBackground {
            guard let db = self.db else { return false }
            do {
                try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
                return true
            } catch {
                return false
            }
        } ?? false
    }

    /// Schedule a low-priority passive WAL checkpoint after the app becomes idle.
    /// PASSIVE avoids blocking active readers/writers; TRUNCATE remains reserved for explicit maintenance.
    func scheduleIdleWALCheckpoint(reason: String) {
        cancelIdleWALCheckpoint()
        let generation = currentStorageGeneration
        idleWALCheckpointTask = Task(priority: .utility) { [weak self] in
            defer {
                if !Task.isCancelled { self?.idleWALCheckpointTask = nil }
            }
            do {
                try await Task.sleep(for: .seconds(5), tolerance: .milliseconds(500))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.currentStorageGeneration == generation else { return }
            await self.walCheckpointPassive(reason: reason, generation: generation)
        }
    }

    func cancelIdleWALCheckpoint() {
        idleWALCheckpointTask?.cancel()
        idleWALCheckpointTask = nil
    }

    private func walCheckpointPassive(reason: String, generation: UInt64) async {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let didCheckpoint = await withTaskCancellationHandler {
            await withDBAsyncBackground {
                guard let db = self.db, self.currentStorageGeneration == generation,
                      !cancelled.withLock({ $0 }) else { return false }
                do {
                    try db.execute("PRAGMA wal_checkpoint(PASSIVE)")
                    return true
                } catch {
                    return false
                }
            } ?? false
        } onCancel: {
            cancelled.withLock { $0 = true }
        }

        if didCheckpoint {
            await log.debug("Passive WAL checkpoint completed (\(reason))")
        }
    }

    /// Run SQLite `PRAGMA optimize`.
    func pragmaOptimize() async -> Bool {
        await withDBAsyncBackground {
            guard let db = self.db else { return false }
            do {
                try db.execute("PRAGMA optimize")
                return true
            } catch {
                return false
            }
        } ?? false
    }

    /// Run SQLite `PRAGMA quick_check` and return the first result row (usually "ok").
    func pragmaQuickCheck() async -> String? {
        await withDBAsyncBackground {
            guard let db = self.db else { return nil }
            do {
                return try db.scalar("PRAGMA quick_check") as? String
            } catch {
                return nil
            }
        } ?? nil
    }

    /// Run a VACUUM right now on the background queue.
    func vacuumNow(reason: String) async -> Bool {
        await withDBAsyncBackground {
            guard let db = self.db else { return false }
            do {
                log.info("Running VACUUM (maintenance): \(reason)")
                // Any exit, including a throw from VACUUM, returns the writer
                // connection to its steady bounded page cache and 128MB map ceiling.
                defer {
                    try? db.execute("PRAGMA cache_size = -\(Self.writerCacheSizeKB)")
                    try? db.execute("PRAGMA mmap_size = 134217728")
                }
                try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
                try db.execute("PRAGMA cache_size = -256")
                try db.execute("PRAGMA mmap_size = 0")
                try db.execute("VACUUM")
                try db.execute("PRAGMA shrink_memory")
                return true
            } catch {
                return false
            }
        } ?? false
    }

    /// Read the same database as the leased blob directory, independent of the active connection.
    static nonisolated func referencedBlobNames(
        in storageDirectory: URL,
        caseSensitive: Bool,
        matching candidates: Set<String>? = nil
    ) throws -> Set<String> {
        let db = try Connection(storageDirectory.appendingPathComponent("Deck.sqlite3").path, readonly: true)
        let query = Table("ClipboardHistory").select(Col.blobPath).filter(Col.blobPath != nil)
        let rows = try db.prepareRowIterator(query)
        let blobDirectory = storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        var names: Set<String> = []
        func record(_ basename: String) {
            let name = BlobStorage.comparisonName(basename, caseSensitive: caseSensitive)
            if candidates?.contains(name) != false { names.insert(name) }
        }
        while let row = try rows.failableNext() {
            guard let path = try row.get(Col.blobPath) else { continue }
            let url = URL(fileURLWithPath: path)
            record(url.lastPathComponent)
            if names.count == candidates?.count { break }
            // Reads can follow a managed symlink to a differently named file.
            if let basename = BlobStorage.resolvedBlobAliasName(at: url, in: blobDirectory) {
                record(basename)
                if names.count == candidates?.count { break }
            }
        }
        return names
    }

    func deleteExpiredHistory(before cutoff: Int64) async -> DeletionResult? {
        let result = await withDBAsyncBackground { () throws -> DeletionResult? in
            guard let db = self.db, let table = self.table else { return nil }
            let expired = table.filter(Col.ts < cutoff && Col.tagId == -1)
            // An empty retention pass only needs an indexed read.
            guard try db.scalar(expired.select(Col.id).exists) else {
                return DeletionResult(ids: [], blobPaths: [], storageDirectory: nil)
            }
            let deletion = try self.deleteRows(expired, using: db, isUpkeep: true)
            if deletion.count > 0 {
                self.invalidateSearchCache()
            }
            return deletion
        } ?? nil

        if let result {
            await log.debug("Deleted \(result.count) expired history items")
        }
        return result
    }
}

extension Array {
    nonisolated func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !self.isEmpty else { return [] }
        var result: [[Element]] = []
        result.reserveCapacity((count + size - 1) / size)
        var i = 0
        while i < count {
            let end = Swift.min(i + size, count)
            result.append(Array(self[i..<end]))
            i = end
        }
        return result
    }
}
