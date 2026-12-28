// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite

extension DeckSQLManager {
    /// Current database schema version.
    /// History:
    /// - 0: initial
    /// - 1: blob_path column and large-image migration
    /// - 2: semantic embedding cache table
    /// - 3: is_temporary column
    /// - 4: source_anchor column (IDE provenance metadata)
    /// - 5: is_encrypted column (per-row encryption state)
    /// - 6: custom_title column
    /// - 7: received_from_lan column (LAN receive flag for the type:lan filter)
    /// - 8: embedding model version bump; old cache cleared and rebuilt in background
    /// - 9: unified CJK word-embedding vector space; old cache cleared and rebuilt in background
    /// - 10: stores the original format representations of a clipboard item
    private nonisolated static let currentSchemaVersion: Int32 = 10
    private static let fileSearchTextBackfillTargetVersion = 1

    private nonisolated func getSchemaVersion() -> Int32 {
        return withDB {
            guard let db = self.db else { return 0 }
            return Int32(try db.scalar("PRAGMA user_version") as? Int64 ?? 0)
        } ?? 0
    }

    nonisolated func setSchemaVersion(_ version: Int32) {
        withDB {
            guard let db = self.db else { return }
            try db.run("PRAGMA user_version = \(version)")
        }
    }

    /// Whether the main DB and table reference are still usable after migration (avoids marking success while half-initialized)
    private nonisolated func migrationStoresLookHealthy() -> Bool {
        syncOnDBQueue { db != nil && table != nil }
    }

    nonisolated func applyMigrations() -> (healthy: Bool, startsImageMigration: Bool) {
        let currentVersion = getSchemaVersion()
        log.info("Current database schema version: \(currentVersion)")

        if currentVersion < Self.currentSchemaVersion {
            let basePath = getStoragePath()
            let paths = databasePaths(for: basePath)
            backupDatabaseIfNeeded(
                dbPath: paths.dbPath,
                backupPath: paths.backupPath,
                force: true,
                synchronous: true
            )
        }

        let needsLargeImageMigration = currentVersion < 1
        let needsEmbeddingMigration = currentVersion < 2
        let needsTemporaryMigration = currentVersion < 3
        let needsSourceAnchorMigration = currentVersion < 4
        let needsEncryptionStateMigration = currentVersion < 5
        let needsCustomTitleMigration = currentVersion < 6
        let needsReceivedFromLanMigration = currentVersion < 7
        let needsSemanticEmbeddingModelMigration = currentVersion < 9

        let applyCustomTitleMigrationIfNeeded = { [weak self] in
            guard let self, needsCustomTitleMigration else { return }
            self.addCustomTitleColumnIfNeeded()
            self.rebuildFTSForCustomTitleMigration()
        }

        let applyReceivedFromLanMigrationIfNeeded = { [weak self] in
            guard let self, needsReceivedFromLanMigration else { return }
            self.addReceivedFromLanColumnIfNeeded()
            self.backfillReceivedFromLanFlagsIfNeeded()
        }

        // Migration 0 -> 1: add blob_path column
        if needsLargeImageMigration {
            withDB {
                guard let db = self.db else { return }
                let stmt = try db.prepare("PRAGMA table_info(ClipboardHistory)")
                var columns: [String] = []
                while let row = try stmt.failableNext() {
                    if let name = row[1] as? String {
                        columns.append(name)
                    }
                }
                if !columns.contains("blob_path") {
                    try db.run("ALTER TABLE ClipboardHistory ADD COLUMN blob_path TEXT")
                    log.info("Added blob_path column for large payload offloading")
                }
            }

            if needsEmbeddingMigration {
                createEmbeddingTable()
            }

            if needsTemporaryMigration {
                addTemporaryColumnIfNeeded()
            }
            if needsSourceAnchorMigration {
                addSourceAnchorColumnIfNeeded()
            }
            if needsEncryptionStateMigration {
                addEncryptionStateColumnIfNeeded()
            }
            applyCustomTitleMigrationIfNeeded()
            applyReceivedFromLanMigrationIfNeeded()

            // Run the large-image migration first, then backfill the semantic cache
            let postMigration: (@Sendable () async -> Void)?
            if needsEmbeddingMigration {
                postMigration = { [weak self] in
                    _ = await self?.performSemanticEmbeddingBackfill()
                }
            } else {
                postMigration = nil
            }
            migrateLargeImagesIfNeeded(
                finalVersion: Self.currentSchemaVersion,
                postMigration: postMigration
            )
            return (migrationStoresLookHealthy(), true)
        }

        // Migration 1 -> 2: add semantic embedding cache table
        if needsEmbeddingMigration {
            createEmbeddingTable()
            if needsTemporaryMigration {
                addTemporaryColumnIfNeeded()
            }
            if needsSourceAnchorMigration {
                addSourceAnchorColumnIfNeeded()
            }
            if needsEncryptionStateMigration {
                addEncryptionStateColumnIfNeeded()
            }
            applyCustomTitleMigrationIfNeeded()
            applyReceivedFromLanMigrationIfNeeded()
            backfillSemanticEmbeddingsIfNeeded(targetVersion: Self.currentSchemaVersion)
            return (migrationStoresLookHealthy(), false)
        }

        if currentVersion < Self.currentSchemaVersion {
            if needsTemporaryMigration {
                addTemporaryColumnIfNeeded()
            }
            if needsSourceAnchorMigration {
                addSourceAnchorColumnIfNeeded()
            }
            if needsEncryptionStateMigration {
                addEncryptionStateColumnIfNeeded()
            }
            applyCustomTitleMigrationIfNeeded()
            applyReceivedFromLanMigrationIfNeeded()
            if needsSemanticEmbeddingModelMigration {
                resetSemanticEmbeddingCachesForModelUpgrade()
                // Persist the schema/model marker immediately after the destructive
                // reset. Backfill is resumable and bounded; if the app exits before it
                // completes, the next launch must continue backfilling without clearing
                // the cache again.
                setSchemaVersion(Self.currentSchemaVersion)
                scheduleSemanticEmbeddingBackfillIfNeeded()
                return (migrationStoresLookHealthy(), false)
            }
            setSchemaVersion(Self.currentSchemaVersion)
        }

        return (migrationStoresLookHealthy(), false)
    }

    private nonisolated func resetSemanticEmbeddingCachesForModelUpgrade() {
        dropVecTables()
        withDB {
            guard let db = self.db else { return }
            try db.run("DELETE FROM ClipboardHistory_embedding")
        }
        SemanticSearchService.shared.clearCache()
        log.info("Semantic embedding cache reset for \(SemanticSearchService.embeddingModelVersion)")
    }

    private nonisolated func addReceivedFromLanColumnIfNeeded() {
        withDB {
            guard let db = self.db else { return }
            let stmt = try db.prepare("PRAGMA table_info(ClipboardHistory)")
            var columns: [String] = []
            while let row = try stmt.failableNext() {
                if let name = row[1] as? String {
                    columns.append(name)
                }
            }
            guard !columns.contains("received_from_lan") else { return }
            try db.run("ALTER TABLE ClipboardHistory ADD COLUMN received_from_lan INTEGER NOT NULL DEFAULT 0")
            log.info("Added received_from_lan column for LAN-received clipboard markers")
        }
    }

    /// Flags history rows reliably identifiable as LAN-received (plaintext path contains `/LANReceived/`) as `received_from_lan`.
    private nonisolated func backfillReceivedFromLanFlagsIfNeeded() {
        withDB {
            guard let db = self.db else { return }
            let marker = "/" + LANReceivedCleanup.folderComponent + "/"
            let escaped = marker.replacingOccurrences(of: "'", with: "''")
            // Only unencrypted rows, to avoid LIKE on ciphertext; for small payloads `data` may be a file:// list.
            let sql = """
            UPDATE ClipboardHistory SET received_from_lan = 1
            WHERE is_encrypted = 0
              AND received_from_lan = 0
              AND (
                search_text LIKE '%\(escaped)%'
                OR IFNULL(blob_path, '') LIKE '%\(escaped)%'
                OR (length(data) <= 1048576 AND CAST(data AS TEXT) LIKE '%\(escaped)%')
              )
            """
            do {
                try db.run(sql)
                log.info("Backfill received_from_lan (historical LANReceived paths) executed")
            } catch {
                log.error("Backfill received_from_lan failed: \(error.localizedDescription)")
            }
        }
    }

    private nonisolated func addTemporaryColumnIfNeeded() {
        withDB {
            guard let db = self.db else { return }
            let stmt = try db.prepare("PRAGMA table_info(ClipboardHistory)")
            var columns: [String] = []
            while let row = try stmt.failableNext() {
                if let name = row[1] as? String {
                    columns.append(name)
                }
            }
            guard !columns.contains("is_temporary") else { return }
            try db.run("ALTER TABLE ClipboardHistory ADD COLUMN is_temporary INTEGER NOT NULL DEFAULT 0")
            log.info("Added is_temporary column for temporary items")
        }
    }

    private nonisolated func addSourceAnchorColumnIfNeeded() {
        withDB {
            guard let db = self.db else { return }
            let stmt = try db.prepare("PRAGMA table_info(ClipboardHistory)")
            var columns: [String] = []
            while let row = try stmt.failableNext() {
                if let name = row[1] as? String {
                    columns.append(name)
                }
            }
            guard !columns.contains("source_anchor") else { return }
            try db.run("ALTER TABLE ClipboardHistory ADD COLUMN source_anchor TEXT")
            log.info("Added source_anchor column for IDE anchors")
        }
    }

    private nonisolated func addEncryptionStateColumnIfNeeded() {
        withDB {
            guard let db = self.db else { return }
            let stmt = try db.prepare("PRAGMA table_info(ClipboardHistory)")
            var columns: [String] = []
            while let row = try stmt.failableNext() {
                if let name = row[1] as? String {
                    columns.append(name)
                }
            }
            guard !columns.contains("is_encrypted") else { return }
            try db.run("ALTER TABLE ClipboardHistory ADD COLUMN is_encrypted INTEGER NOT NULL DEFAULT 0")
            let encryptedValue = DeckUserDefaults.securityModeEnabled ? 1 : 0
            try db.run("UPDATE ClipboardHistory SET is_encrypted = ?", encryptedValue)
            log.info("Added is_encrypted column for encryption state")
        }
    }

    private nonisolated func addCustomTitleColumnIfNeeded() {
        withDB {
            guard let db = self.db else { return }
            let stmt = try db.prepare("PRAGMA table_info(ClipboardHistory)")
            var columns: [String] = []
            while let row = try stmt.failableNext() {
                if let name = row[1] as? String {
                    columns.append(name)
                }
            }
            guard !columns.contains("custom_title") else { return }
            try db.run("ALTER TABLE ClipboardHistory ADD COLUMN custom_title TEXT")
            log.info("Added custom_title column for user-defined titles")
        }
    }

    private nonisolated func rebuildFTSForCustomTitleMigration() {
        let preferTrigram = syncOnDBQueue { ftsUsesTrigram }
        rebuildFTSIndex(preferTrigram: preferTrigram)
    }

    func backfillFileSearchTextIfNeeded() {
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif
        guard DeckUserDefaults.fileSearchTextBackfillVersion < Self.fileSearchTextBackfillTargetVersion else { return }

        Task(priority: .background) { [weak self] in
            guard let self else { return }
            guard await self.performFileSearchTextBackfill() else { return }
            DeckUserDefaults.fileSearchTextBackfillVersion = Self.fileSearchTextBackfillTargetVersion
        }
    }

    /// False if Deck may not have the key. It is done at another launch then.
    private func performFileSearchTextBackfill() async -> Bool {
        let batchSize = 200
        var lastSeenID: Int64 = 0
        var updated = 0

        while true {
            guard !Task.isCancelled else { break }

            let rows: [Row] = await withDBAsyncBackground {
                guard let db = self.db, let table = self.table else { return [] }
                let query = table
                    .select(Col.id, Col.data, Col.searchText, Col.type)
                    .filter((Col.type == PasteboardType.fileURL.rawValue) && (Col.id > lastSeenID))
                    .order(Col.id.asc)
                    .limit(batchSize)
                return Array(try db.prepare(query))
            } ?? []

            guard !rows.isEmpty else { break }
            if let lastID = try? rows.last?.get(Col.id) {
                lastSeenID = lastID
            }

            guard let cipher = await SecurityService.prepareKey() else { return false }
            for row in rows {
                guard !Task.isCancelled else { break }
                do {
                    let id = try row.get(Col.id)
                    guard let existingSearchText = HistoryCipher.open(
                        try row.get(Col.searchText), isSealed: cipher.isEncrypting, with: cipher.key
                    ), let decodedData = HistoryCipher.open(try row.get(Col.data), isSealed: cipher.isEncrypting, with: cipher.key)
                    else { continue }
                    guard let text = String(data: decodedData, encoding: .utf8) else { continue }
                    let paths = text.components(separatedBy: "\n").filter { !$0.isEmpty }
                    let newSearchText = ClipboardItem.searchTextForFilePaths(paths)
                    guard !newSearchText.isEmpty else { continue }

                    if existingSearchText == newSearchText {
                        continue
                    }

                    let existingLower = existingSearchText.lowercased()
                    if !existingLower.isEmpty {
                        let fileNames = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
                        if fileNames.contains(where: { !($0.isEmpty) && existingLower.contains($0.lowercased()) }) {
                            continue
                        }
                    }

                    await updateSearchText(id: id, searchText: newSearchText)
                    updated += 1
                } catch {
                    continue
                }
            }

            if rows.count < batchSize { break }
            await Task.yield()
        }

        if updated > 0 {
            await log.info("File search text backfill completed: \(updated) items updated")
        }
        return true
    }

    private nonisolated func migrateLargeImagesIfNeeded(
        finalVersion: Int32,
        postMigration: (@Sendable () async -> Void)? = nil
    ) {
        Task(priority: .background) { [weak self] in
            guard let self else { return }
            // Startup leaves this task in charge of starting resumable backfill.
            defer { self.scheduleSemanticEmbeddingBackfillIfNeeded() }
            let completed = await self.performLargeImageMigration()
            guard completed else {
                await log.warn("Large image migration incomplete; schema version not updated")
                return
            }
            if let postMigration {
                await postMigration()
            }
            self.setSchemaVersion(finalVersion)
            await log.info("Database schema updated to version \(finalVersion)")
        }
    }

    private func performLargeImageMigration() async -> Bool {
        guard syncOnDBBackgroundQueue({ db != nil && table != nil }) else { return false }

        // Paginate to avoid loading everything at once
        let batchSize = 50
        var lastId: Int64 = 0
        var totalMigrated = 0

        while true {
            guard !Task.isCancelled else {
                await log.info("Large image migration cancelled after \(totalMigrated) items")
                return false
            }

            let rows: [Row] = await withDBAsyncBackground {
                guard let db = self.db, let table = self.table else { return [] }
                let blobIsNil = Expression<Bool>("blob_path IS NULL")
                let filter = (Col.itemType == ClipItemType.image.rawValue) && blobIsNil && (Col.id > lastId)
                let query = table
                    .filter(filter)
                    .order(Col.id.asc)
                    .limit(batchSize)
                return Array(try db.prepare(query))
            } ?? []

            guard !rows.isEmpty else { break }

            if let lastRow = rows.last, let rowId = try? lastRow.get(Col.id) {
                lastId = rowId
            }

            for row in rows {
                guard !Task.isCancelled else {
                    await log.info("Large image migration cancelled after \(totalMigrated) items")
                    return false
                }

                // Without the key nothing counts as done.
                guard let cipher = await SecurityService.prepareKey(), let items = await items(from: [row], loadFullData: true) else { return false }
                guard let item = items.first, item.data.count > Const.largeBlobThreshold, let rowId = item.id else { continue }

                guard let lease = await BlobStorage.acquireStagingLease() else { return false }
                defer { withExtendedLifetime(lease) {} }
                let path = await BlobStorage.shared.storeAsync(data: item.data, uniqueId: item.uniqueId, key: cipher.key, lease: lease)

                guard let path else { continue }

                // Avoid storing preview duplicates for blob-backed items.
                guard let encryptedData = cipher.seal(Data()) else { return false }

                let updated = await withDBAsyncBackground {
                    guard cipher.isCurrent, let db = self.db, let table = self.table,
                          Self.database(db, matches: lease) else { return false }
                    let query = table.filter(Col.id == rowId)
                    try db.run(query.update(
                        Col.data <- encryptedData,
                        Col.blobPath <- path
                    ))
                    return true
                }
                guard updated == true else { return false }

                totalMigrated += 1
            }

            if rows.count < batchSize { break }

            // Yield between batches so long scans do not hog the thread.
            await Task.yield()
        }

        await log.info("Large image migration completed: \(totalMigrated) items migrated")
        await vacuumDatabase(reason: "blob migration", compact: totalMigrated > 0)
        return true
    }

    private func vacuumDatabase(reason: String, compact: Bool = true) async {
        let didCheckpoint = await withDBAsyncBackground {
            guard let db = self.db else { return false }
            try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
            return true
        } == true

        if didCheckpoint {
            await log.info("WAL checkpoint completed (\(reason))")
        }

        guard compact else { return }
        let didVacuum = await withDBAsyncBackground {
            guard let db = self.db else { return false }
            try db.run("VACUUM")
            return true
        } == true

        if didVacuum {
            await log.info("Database vacuum completed (\(reason))")
        }
    }

    func scheduleDatabaseVacuum(reason: String) {
        Task(priority: .background) { [weak self] in
            await self?.vacuumDatabase(reason: reason)
        }
    }
}
