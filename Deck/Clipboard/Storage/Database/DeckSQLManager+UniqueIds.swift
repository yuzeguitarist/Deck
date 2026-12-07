// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

extension DeckSQLManager {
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
}
