// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3
import Darwin
import Accelerate
import CryptoKit
import os.lock

extension DeckSQLManager {
    // MARK: - Lightweight Statistics Queries (avoid loading large blobs)

    func count(since timestamp: Int64) async -> Int {
        return await withReadDBAsync { db, table in
            let query = table.filter(Col.ts >= timestamp)
            return try db.scalar(query.count)
        } ?? 0
    }

    struct StatisticsSummaryRow: Sendable {
        let total: Int
        let today: Int
        let week: Int
    }

    struct TimestampRange: Sendable {
        let start: Int64
        let end: Int64
    }

    /// Summary counters in one SQLite statement. Keep each count as an
    /// independent subquery so timestamp ranges can use the timestamp index
    /// instead of forcing a full-table SUM(CASE...) scan.
    func fetchStatisticsSummary(todayStart: Int64, weekStart: Int64) async -> StatisticsSummaryRow {
        return await withReadDBAsync { db, _ in
            let sql = """
            SELECT
                (SELECT COUNT(*) FROM ClipboardHistory) AS total_count,
                (SELECT COUNT(*) FROM ClipboardHistory WHERE timestamp >= ?) AS today_count,
                (SELECT COUNT(*) FROM ClipboardHistory WHERE timestamp >= ?) AS week_count
            """

            let stmt = try db.prepare(sql).bind(todayStart, weekStart)
            guard let row = try stmt.failableNext() else {
                return StatisticsSummaryRow(total: 0, today: 0, week: 0)
            }

            return StatisticsSummaryRow(
                total: Int(self.bindingToInt64(row[0]) ?? 0),
                today: Int(self.bindingToInt64(row[1]) ?? 0),
                week: Int(self.bindingToInt64(row[2]) ?? 0)
            )
        } ?? StatisticsSummaryRow(total: 0, today: 0, week: 0)
    }

    /// Counts rows inside fixed timestamp ranges in one query. The statistics
    /// page passes local-calendar day boundaries, so DST/local-day semantics are
    /// preserved while avoiding fetching every timestamp into Swift.
    func fetchTimestampRangeCounts(_ ranges: [TimestampRange]) async -> [Int] {
        guard !ranges.isEmpty else { return [] }
        guard ranges.count <= 31, ranges.allSatisfy({ $0.end > $0.start }) else {
            return Array(repeating: 0, count: ranges.count)
        }

        let rangeQuery = Self.timestampRangeCountQuery(for: ranges)
        return await withReadDBAsync { db, _ in
            let sql = """
            SELECT \(rangeQuery.selectClauses)
            FROM ClipboardHistory
            WHERE timestamp >= \(rangeQuery.minStart) AND timestamp < \(rangeQuery.maxEnd)
            """

            let stmt = try db.prepare(sql)
            guard let row = try stmt.failableNext() else {
                return Array(repeating: 0, count: ranges.count)
            }

            var counts: [Int] = []
            counts.reserveCapacity(ranges.count)
            for index in ranges.indices {
                counts.append(Int(self.bindingToInt64(row[index]) ?? 0))
            }
            return counts
        } ?? Array(repeating: 0, count: ranges.count)
    }

    private nonisolated static func timestampRangeCountQuery(
        for ranges: [TimestampRange]
    ) -> (selectClauses: String, minStart: Int64, maxEnd: Int64) {
        var clauses: [String] = []
        clauses.reserveCapacity(ranges.count)
        var minStart = ranges[0].start
        var maxEnd = ranges[0].end

        for (index, range) in ranges.enumerated() {
            clauses.append(
                "COALESCE(SUM(CASE WHEN timestamp >= \(range.start) AND timestamp < \(range.end) THEN 1 ELSE 0 END), 0) AS c\(index)"
            )
            if range.start < minStart { minStart = range.start }
            if range.end > maxEnd { maxEnd = range.end }
        }

        return (clauses.joined(separator: ", "), minStart, maxEnd)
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

    struct TypeCountRow: Sendable {
        let type: String
        let count: Int
    }

    struct AppPathCountRow: Sendable {
        let appPath: String
        let count: Int
    }

    /// Type distribution across the whole database (metadata-only, no blobs).
    func fetchTypeCounts() async -> [TypeCountRow] {
        guard !Task.isCancelled else { return [] }
        return await withReadDBAsync { db, _ in
            let sql = """
            SELECT item_type, COUNT(*) AS c
            FROM ClipboardHistory
            GROUP BY item_type
            ORDER BY c DESC
            """

            var results: [TypeCountRow] = []
            let stmt = try db.prepare(sql)
            while let row = try stmt.failableNext() {
                guard let type = row[0] as? String,
                      let countValue = self.bindingToInt64(row[1]) else {
                    continue
                }
                results.append(
                    TypeCountRow(
                        type: type,
                        count: Int(countValue)
                    )
                )

                if results.count % 50 == 0, Task.isCancelled { break }
            }
            return results
        } ?? []
    }

    /// Top app paths across the whole database (metadata-only, no blobs).
    func fetchTopAppPaths(limit: Int = 5) async -> [AppPathCountRow] {
        guard limit > 0 else { return [] }
        guard !Task.isCancelled else { return [] }

        // Avoid pathological values.
        let safeLimit = max(1, min(limit, 50))

        return await withReadDBAsync { db, _ in
            let sql = """
            SELECT app_path, COUNT(*) AS c
            FROM ClipboardHistory
            GROUP BY app_path
            ORDER BY c DESC
            LIMIT \(safeLimit)
            """

            var results: [AppPathCountRow] = []
            results.reserveCapacity(safeLimit)

            let stmt = try db.prepare(sql)
            while let row = try stmt.failableNext() {
                guard let appPath = row[0] as? String,
                      let countValue = self.bindingToInt64(row[1]) else {
                    continue
                }
                results.append(
                    AppPathCountRow(
                        appPath: appPath,
                        count: Int(countValue)
                    )
                )
            }
            return results
        } ?? []
    }

    nonisolated func stablePendingUniqueId(for id: Int64) -> String {
        syncOnDBQueue {
            if let pending = pendingUniqueIdBackfill[id] {
                return pending
            }
            let newId = UUID().uuidString
            pendingUniqueIdBackfill[id] = newId
            return newId
        }
    }

    private nonisolated func existingPendingUniqueIds(for ids: [Int64]) -> [Int64: String] {
        syncOnDBQueue {
            var result: [Int64: String] = [:]
            result.reserveCapacity(ids.count)
            for id in ids {
                if let pending = pendingUniqueIdBackfill[id] {
                    result[id] = pending
                }
            }
            return result
        }
    }

    private nonisolated func removePendingUniqueIdIfMatching(id: Int64, uniqueId: String) {
        removePendingUniqueIdsIfMatching([id: uniqueId])
    }

    nonisolated func removePendingUniqueIdsIfMatching(_ uniqueIdsByRowId: [Int64: String]) {
        guard !uniqueIdsByRowId.isEmpty else { return }
        syncOnDBQueue {
            for (id, uniqueId) in uniqueIdsByRowId {
                guard pendingUniqueIdBackfill[id] == uniqueId else { continue }
                pendingUniqueIdBackfill.removeValue(forKey: id)
            }
        }
    }

    func backfillUniqueIdIfNeeded(id: Int64, uniqueId: String) {
        Task { [weak self] in
            guard let self else { return }
            let didUpdate = await self.withDBAsync {
                guard let db = self.db, let table = self.table else { return false }
                let query = table.filter(Col.id == id && Col.uniqueId == "")
                return try db.run(query.update(Col.uniqueId <- uniqueId)) > 0
            } ?? false

            if didUpdate {
                self.removePendingUniqueIdIfMatching(id: id, uniqueId: uniqueId)
            }
        }
    }

    nonisolated func scheduleReadPathMetadataBackfillIfNeeded() {
        let shouldSchedule = syncOnDBQueue { () -> Bool in
            guard !readPathMetadataBackfillScheduled else { return false }
            readPathMetadataBackfillScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        enqueueReadPathMetadataBackfillTask()
    }

    private nonisolated func enqueueReadPathMetadataBackfillTask() {
        Task.detached(priority: .utility) { [weak self] in
            await self?.performReadPathMetadataBackfill()
        }
    }

    private nonisolated func performReadPathMetadataBackfill() async {
        let batchSize = 200
        let maxUniqueRowsPerRun = 5_000
        var totalUniqueBackfilled = 0
        var shouldScheduleNextRun = false
        defer {
            let shouldSchedule = syncOnDBQueue { () -> Bool in
                readPathMetadataBackfillScheduled = false
                guard shouldScheduleNextRun else { return false }
                readPathMetadataBackfillScheduled = true
                return true
            }
            if shouldSchedule {
                enqueueReadPathMetadataBackfillTask()
            }
        }

        while !Task.isCancelled && totalUniqueBackfilled < maxUniqueRowsPerRun {
            let remainingLimit = max(1, min(batchSize, maxUniqueRowsPerRun - totalUniqueBackfilled))
            let updated = await withDBAsyncBackground {
                guard let db = self.db else { return 0 }
                let selectSQL = """
                    SELECT id
                    FROM ClipboardHistory
                    WHERE unique_id = ''
                    ORDER BY id ASC
                    LIMIT ?
                """
                let stmt = try db.prepare(selectSQL).bind(remainingLimit)
                var ids: [Int64] = []
                ids.reserveCapacity(batchSize)
                while let row = try stmt.failableNext() {
                    if let id = self.bindingToInt64(row[0]) {
                        ids.append(id)
                    }
                }
                guard !ids.isEmpty else { return 0 }

                let updateSQL = "UPDATE ClipboardHistory SET unique_id = ? WHERE id = ? AND unique_id = ''"
                let updateStmt = try db.prepare(updateSQL)
                let pendingUniqueIds = self.existingPendingUniqueIds(for: ids)
                var committedPendingUniqueIds: [Int64: String] = [:]
                committedPendingUniqueIds.reserveCapacity(pendingUniqueIds.count)
                var updated = 0
                try db.transaction {
                    for id in ids {
                        let pendingUniqueId = pendingUniqueIds[id]
                        let uniqueId = pendingUniqueId ?? UUID().uuidString
                        try updateStmt.run(uniqueId, id)
                        let changes = Int(db.changes)
                        if changes > 0 {
                            updated += changes
                            if let pendingUniqueId {
                                committedPendingUniqueIds[id] = pendingUniqueId
                            }
                        }
                    }
                }
                self.removePendingUniqueIdsIfMatching(committedPendingUniqueIds)
                return updated
            } ?? 0

            guard updated > 0 else { break }
            totalUniqueBackfilled += updated
            await Task.yield()
        }

        let fixedTemporary = await withDBAsyncBackground {
            guard let db = self.db else { return 0 }
            let sql = """
                UPDATE ClipboardHistory
                SET is_temporary = 0
                WHERE tag_id = ? AND is_temporary = 1
            """
            try db.run(sql, DeckTag.importantTagId)
            return Int(db.changes)
        } ?? 0

        shouldScheduleNextRun = !Task.isCancelled && totalUniqueBackfilled >= maxUniqueRowsPerRun

        if totalUniqueBackfilled > 0 || fixedTemporary > 0 {
            await log.info("Read-path metadata backfill completed: unique_id=\(totalUniqueBackfilled), temporary=\(fixedTemporary)")
        }
    }
    
    func rowToClipboardItem(_ row: Row, isEncrypted: Bool? = nil, loadFullData: Bool = true) -> ClipboardItem? {
        do {
            let type = try row.get(Col.type)
            let rawData: Data
            do {
                rawData = try row.get(Col.data)
            } catch {
                // List mode selects listModeProjectedDataExpr (CASE ... AS data)
                rawData = (try? row.get(listModeProjectedDataExpr)) ?? Data()
            }
            let timestamp = try row.get(Col.ts)
            let id = try row.get(Col.id)
            let rawAppName = try row.get(Col.appName)
            let rawCustomTitle = (try? row.get(Col.customTitle)) ?? nil
            let rawSourceAnchor = (try? row.get(Col.sourceAnchor)) ?? nil
            let appPath = try row.get(Col.appPath)
            let rawPreviewData = try row.get(Col.previewData)
            let rawSearchText = try row.get(Col.searchText)
            let length = try row.get(Col.length)
            let tagId = try row.get(Col.tagId)
            let blobPath = try row.get(Col.blobPath)
            let storedUniqueId = try row.get(Col.uniqueId)
            let resolvedUniqueId: String
            if storedUniqueId.isEmpty {
                resolvedUniqueId = stablePendingUniqueId(for: id)
            } else {
                resolvedUniqueId = storedUniqueId
            }
            let storedItemType = try row.get(Col.itemType)
            let rawIsTemporary = (try? row.get(Col.isTemporary)) ?? false
            let receivedFromLAN = (try? row.get(Col.receivedFromLan)) ?? false
            let storedIsEncrypted = try? row.get(Col.isEncrypted)
            let isTemporary = tagId == DeckTag.importantTagId ? false : rawIsTemporary
            
            // Decrypt lightweight fields up-front (needed for list rendering / filtering).
            let shouldDecrypt = isEncrypted ?? storedIsEncrypted ?? DeckUserDefaults.securityModeEnabled
            let previewData = rawPreviewData.map { decryptData($0, force: shouldDecrypt) }
            let searchText = decryptString(rawSearchText, force: shouldDecrypt)
            let appName = decryptString(rawAppName, force: shouldDecrypt)
            let customTitle = rawCustomTitle.map { decryptString($0, force: shouldDecrypt) }
            let sourceAnchorString = rawSourceAnchor.map { decryptString($0, force: shouldDecrypt) }
            let sourceAnchor = SourceAnchor.fromJSON(sourceAnchorString)

            // IMPORTANT:
            // The history panel loads items with `loadFullData == false` (pagination).
            // Previously we decrypted & inlined the full `data` blob for every item regardless,
            // which caused memory to grow with scroll distance and spiked CPU during fast scrolling.
            // Here we keep only lightweight inline payloads and lazily fetch full data on demand.

            var inlineData = Data()
            var dataIsFull = loadFullData

            // Keep small payloads inline to avoid extra DB fetch for common items,
            // but never keep large payloads inline when loadFullData == false.
            let maxInlineBytesForNonImage: Int = 32 * 1024
            // File URL payloads are typically small (newline-separated paths), but keep a higher
            // ceiling to avoid breaking paste for multi-select file copies.
            let maxInlineBytesForFile: Int = 256 * 1024
            // If an image has no preview (e.g. very small images), keep a slightly larger inline
            // budget so the UI can still render a thumbnail without fetching.
            let maxInlineBytesForImageWithoutPreview: Int = 256 * 1024

            let itemType = ClipItemType(rawValue: storedItemType)
            // With list-query data projection (large content returns X''), rawData is empty but content_length is still the original length.
            // Without special handling this would be misread as dataIsFull=true and block lazy loading of the real data.
            let projectedEmptyData = (!loadFullData && blobPath == nil && rawData.isEmpty && length > 0)

            if let blobPath {
                // Full payload is stored in an external blob. Only load it if explicitly requested.
                if loadFullData, let fullData = BlobStorage.shared.load(path: blobPath) {
                    inlineData = fullData
                    dataIsFull = true
                } else {
                    dataIsFull = false
                    if let preview = previewData, !preview.isEmpty {
                        inlineData = preview
                    }
                }
            } else if loadFullData {
                inlineData = decryptData(rawData, force: shouldDecrypt)
                dataIsFull = true
            } else if projectedEmptyData {
                // List-mode query projected `data` to an empty blob to avoid loading large payloads.
                // Keep preview for images; otherwise keep empty and rely on lazy-load when needed.
                if itemType == .image, let preview = previewData, !preview.isEmpty {
                    if PasteboardType(type) == .fileURL {
                        // `public.file-url` data must be the URL string; a thumbnail cannot stand in or filePaths parsing fails (blank panel, cannot paste).
                        inlineData = decryptData(rawData, force: shouldDecrypt)
                        dataIsFull = !rawData.isEmpty
                    } else {
                        inlineData = preview
                        dataIsFull = false
                    }
                } else {
                    inlineData = Data()
                    dataIsFull = false
                }
            } else if itemType == .image, let preview = previewData, !preview.isEmpty {
                // Image list mode: keep only the thumbnail inline, but fileURL still uses the path string as data; the thumbnail goes only via previewData.
                if PasteboardType(type) == .fileURL {
                    inlineData = decryptData(rawData, force: shouldDecrypt)
                    dataIsFull = true
                } else {
                    inlineData = preview
                    dataIsFull = false
                }
            } else {
                // Non-image list mode: inline only very small payloads; otherwise lazy-load.
                let maxInlineBytes = (itemType == .file) ? maxInlineBytesForFile : maxInlineBytesForNonImage

                if rawData.count <= maxInlineBytes || (itemType == .image && rawData.count <= maxInlineBytesForImageWithoutPreview) {
                    inlineData = decryptData(rawData, force: shouldDecrypt)
                    dataIsFull = true
                } else {
                    inlineData = Data()
                    dataIsFull = false
                }
            }
            
            let rawRepresentations = (try? row.get(Col.clipboardRepresentations)) ?? nil
            let item = ClipboardItem(
                pasteboardType: PasteboardType(type),
                data: inlineData,
                previewData: previewData,
                timestamp: timestamp,
                appPath: appPath,
                appName: appName,
                customTitle: customTitle,
                sourceAnchor: sourceAnchor,
                searchText: searchText,
                contentLength: length,
                tagId: tagId,
                isTemporary: isTemporary,
                receivedFromLAN: receivedFromLAN,
                id: id,
                uniqueId: resolvedUniqueId,
                blobPath: blobPath,
                dataIsFull: dataIsFull,
                itemType: itemType,
                representationData: rawRepresentations.map { decryptData($0, force: shouldDecrypt) }
            )
            if rawRepresentations == nil, (try? row.get(Col.hasClipboardRepresentations)) == true {
                item.setDeferredRepresentationDataLoader { [weak self] in
                    self?.fetchRepresentations(for: id)
                }
            }

            if !loadFullData {
                item.deferLongSearchText { [weak self] in
                    self?.fetchSearchText(for: id, isEncrypted: shouldDecrypt)
                }
            }

            if !dataIsFull, blobPath == nil {
                item.setDeferredDataLoader { [weak self] in
                    self?.fetchData(for: id, isEncrypted: shouldDecrypt)
                }
                if itemType == .image {
                    let storage = dbPathLock.withLock { (path: currentDBPath, generation: snapshotSearchGeneration) }
                    item.setHistoryImageDataLoader { [weak self] in
                        await self?.fetchHistoryImageData(for: id, uniqueId: resolvedUniqueId, timestamp: timestamp,
                                                          path: storage.path, generation: storage.generation)
                    }
                }
            }

            return item
        } catch {
            log.error("Failed to convert row to ClipboardItem: \(error)")
            return nil
        }
    }

    func mapRowsToClipboardItems(_ rows: [Row], loadFullData: Bool = false) async -> [ClipboardItem] {
        guard !rows.isEmpty else { return [] }
        guard !Task.isCancelled else { return [] }
        return rows.compactMap { rowToClipboardItem($0, loadFullData: loadFullData) }
    }
}
