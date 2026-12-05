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
    // MARK: - Custom SQL Functions

    nonisolated func installRegexpFunction(on connection: Connection, role: String) {
        // REGEXP function: regexp(pattern, text) -> Bool; usage: WHERE search_text REGEXP 'pattern'
        connection.createFunction("regexp", argumentCount: 2, deterministic: true) { args in
            guard args.count == 2,
                  let pattern = args[0] as? String,
                  let text = args[1] as? String else {
                return Int64(0)
            }

            guard let regex = RegexCache.shared.regex(for: pattern) else {
                return Int64(0)
            }

            let range = NSRange(text.startIndex..., in: text)
            let isMatch = regex.firstMatch(in: text, range: range) != nil
            return isMatch ? Int64(1) : Int64(0)
        }
        log.debug("Registered custom REGEXP function for SQLite \(role)")
    }

    /// - Returns: Whether registration completed on a valid writer; an unavailable reader is allowed to fall back to the writer read path.
    func registerCustomFunctions() -> Bool {
        let writerOK = syncOnDBQueue {
            guard let db = db else { return false }
            installRegexpFunction(on: db, role: "writer")
            return true
        }

        let readerOK = syncOnDBReadQueue {
            guard let readerDb else { return true }
            installRegexpFunction(on: readerDb, role: "reader")
            return true
        }

        return writerOK && readerOK
    }

    func searchWithRegex(
        pattern: String,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        limit: Int = 50
    ) async -> [Row] {
        guard !Task.isCancelled else { return [] }

        // Security mode must decrypt in memory before matching the regex
        if DeckUserDefaults.securityModeEnabled {
            return await searchWithRegexInMemory(
                pattern: pattern,
                typeFilter: typeFilter,
                tagId: tagId,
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

            query = query.order(Col.ts.desc, Col.id.desc).limit(limit)

            return Array(try db.prepare(query))
        } ?? []
    }

    /// Regex search in security mode: decrypts in memory and matches, scanning in batches.
    private func searchWithRegexInMemory(
        pattern: String,
        typeFilter: [String]?,
        tagId: Int?,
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
        let maxScan = min(5000, dynamicScanFloor)  // cap in security mode

        while matchingIds.count < limit && scanned < maxScan {
            guard !Task.isCancelled else { break }

            let rows: [Row] = await withReadDBAsync { db, table in
                var query = table
                    .select(Col.id, Col.ts, Col.searchText, Col.appName, Col.customTitle)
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

                    let searchText = decryptString(rawSearchText)
                    let appName = decryptString(rawAppName)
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

    /// - Returns: Whether the main table was created and the `table` reference assigned.
    func createTable() -> Bool {
        do {
            return try syncOnDBQueue {
                guard let db = db else { return false }
                let tab = Table("ClipboardHistory")
                try db.run(tab.create(ifNotExists: true) { t in
                    t.column(Col.id, primaryKey: .autoincrement)
                    t.column(Col.uniqueId)
                    t.column(Col.type)
                    t.column(Col.itemType)
                    t.column(Col.data)
                    t.column(Col.previewData)
                    t.column(Col.ts)
                    t.column(Col.appPath)
                    t.column(Col.appName)
                    t.column(Col.customTitle)
                    t.column(Col.sourceAnchor)
                    t.column(Col.searchText)
                    t.column(Col.length)
                    t.column(Col.tagId, defaultValue: -1)
                    t.column(Col.blobPath)
                    t.column(Col.isTemporary, defaultValue: false)
                    t.column(Col.isEncrypted, defaultValue: false)
                    t.column(Col.receivedFromLan, defaultValue: false)
                    t.column(Col.clipboardRepresentations)
                })
                let hasRepresentationsColumn = try db.scalar(
                    "SELECT COUNT(*) FROM pragma_table_info('ClipboardHistory') WHERE name = 'clipboard_representations'"
                ) as? Int64 == 1
                if !hasRepresentationsColumn {
                    try db.run("ALTER TABLE ClipboardHistory ADD COLUMN clipboard_representations BLOB")
                }

                try db.run(tab.createIndex(Col.ts, ifNotExists: true))
                // Composite index for stable (timestamp,id) ordering.
                // - Keyset pagination depends on this to avoid OFFSET scans.
                // - Also reduces sort work when many rows share the same timestamp.
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_ts_id
                        ON ClipboardHistory(timestamp DESC, id DESC)
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_ts_id: \(error.localizedDescription)")
                }
                // Composite indexes for filtered history pages. The panel frequently combines
                // item-type / tag filters with the same `timestamp DESC, id DESC` keyset order;
                // keeping the order columns in the index avoids extra sorting and wide scans.
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_item_type_ts_id
                        ON ClipboardHistory(item_type, timestamp DESC, id DESC)
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_item_type_ts_id: \(error.localizedDescription)")
                }
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_tag_ts_id
                        ON ClipboardHistory(tag_id, timestamp DESC, id DESC)
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_tag_ts_id: \(error.localizedDescription)")
                }
                // Create a partial unique index for non-empty unique_id to avoid sync duplicates.
                do {
                    try db.run("""
                        CREATE UNIQUE INDEX IF NOT EXISTS idx_clipboardhistory_unique_id
                        ON ClipboardHistory(unique_id)
                        WHERE unique_id <> ''
                        """)
                } catch {
                    log.error("Failed to create unique index for unique_id, attempting deduplication: \(error)")
                    do {
                        try db.run("""
                            DELETE FROM ClipboardHistory
                            WHERE unique_id <> ''
                              AND id NOT IN (
                                SELECT MAX(id) FROM ClipboardHistory
                                WHERE unique_id <> ''
                                GROUP BY unique_id
                              )
                            """)
                        try db.run("""
                            CREATE UNIQUE INDEX IF NOT EXISTS idx_clipboardhistory_unique_id
                            ON ClipboardHistory(unique_id)
                            WHERE unique_id <> ''
                            """)
                    } catch {
                        log.error("Deduplication/unique index creation failed, falling back to non-unique index: \(error)")
                        _ = try? db.run(tab.createIndex(Col.uniqueId, ifNotExists: true))
                    }
                }
                try db.run(tab.createIndex(Col.tagId, ifNotExists: true))
                try db.run(tab.createIndex(Col.itemType, ifNotExists: true))

                table = tab

                createFTS5Table()
                createEmbeddingTable()

                log.info("Database table created successfully")
                return true
            }
        } catch {
            log.error("DB queue failed during table creation: \(error.localizedDescription)")
            return false
        }
    }

    nonisolated func dropFTS5TableAndTriggers(in db: Connection) throws {
        try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_ai")
        try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_ad")
        try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_au")
        try db.run("DROP TABLE IF EXISTS ClipboardHistory_fts")
        ftsUsesTrigram = false
    }

    nonisolated func dropFTS5TableAndTriggers(reason: String) {
        syncOnDBQueue {
            guard let db = db else { return }
            do {
                try dropFTS5TableAndTriggers(in: db)
                log.info("FTS5 table and triggers dropped: \(reason)")
            } catch {
                log.warn("Failed to drop FTS5 table/triggers for \(reason): \(error.localizedDescription)")
            }
        }
    }

    nonisolated func createFTS5Table(forceRecreate: Bool = false, preferTrigram: Bool = true) {
        syncOnDBQueue {
            guard let db = db else { return }
            let shouldRecreateIndex = forceRecreate || DeckUserDefaults.securityModeEnabled
            if shouldRecreateIndex {
                do {
                    try dropFTS5TableAndTriggers(in: db)
                } catch {
                    log.warn("Failed to drop existing FTS5 table/triggers: \(error.localizedDescription)")
                }
            }

            let defaultSQL = """
                CREATE VIRTUAL TABLE IF NOT EXISTS ClipboardHistory_fts USING fts5(
                    search_text,
                    app_name,
                    custom_title,
                    content='ClipboardHistory',
                    content_rowid='id'
                )
            """

            let trigramSQL = """
                CREATE VIRTUAL TABLE IF NOT EXISTS ClipboardHistory_fts USING fts5(
                    search_text,
                    app_name,
                    custom_title,
                    content='ClipboardHistory',
                    content_rowid='id',
                    tokenize='trigram'
                )
            """

            var createdWithTrigram = false
            if preferTrigram {
                do {
                    try db.run(trigramSQL)
                    createdWithTrigram = true
                } catch {
                    log.warn("FTS5 trigram tokenizer unavailable, falling back to default: \(error.localizedDescription)")
                    do {
                        try db.run(defaultSQL)
                    } catch {
                        log.error("Failed to create FTS5 table: \(error.localizedDescription)")
                        return
                    }
                }
            } else {
                do {
                    try db.run(defaultSQL)
                } catch {
                    log.error("Failed to create FTS5 table: \(error.localizedDescription)")
                    return
                }
            }

            // Create triggers to keep FTS in sync.
            // - Only index plaintext rows. Security mode searches decrypt in memory,
            //   so indexing ciphertext is pure write amplification and can leave
            //   useless terms behind.
            // - Only rebuild FTS entries when FTS-backed columns actually change.
            //   Tag / temporary-flag updates must not rewrite the full-text index.
            do {
                try db.transaction {
                    try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_ai")
                    try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_ad")
                    try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_au")

                    try db.run("""
                    CREATE TRIGGER ClipboardHistory_ai
                    AFTER INSERT ON ClipboardHistory
                    WHEN new.is_encrypted = 0
                    BEGIN
                        INSERT INTO ClipboardHistory_fts(rowid, search_text, app_name, custom_title)
                        VALUES (new.id, new.search_text, new.app_name, new.custom_title);
                    END
                    """)

                    try db.run("""
                    CREATE TRIGGER ClipboardHistory_ad
                    AFTER DELETE ON ClipboardHistory
                    WHEN old.is_encrypted = 0
                    BEGIN
                        INSERT INTO ClipboardHistory_fts(ClipboardHistory_fts, rowid, search_text, app_name, custom_title)
                        VALUES ('delete', old.id, old.search_text, old.app_name, old.custom_title);
                    END
                    """)

                    try db.run("""
                    CREATE TRIGGER ClipboardHistory_au
                    AFTER UPDATE OF search_text, app_name, custom_title, is_encrypted ON ClipboardHistory
                    WHEN old.search_text IS NOT new.search_text
                      OR old.app_name IS NOT new.app_name
                      OR old.custom_title IS NOT new.custom_title
                      OR old.is_encrypted IS NOT new.is_encrypted
                    BEGIN
                        INSERT INTO ClipboardHistory_fts(ClipboardHistory_fts, rowid, search_text, app_name, custom_title)
                        SELECT 'delete', old.id, old.search_text, old.app_name, old.custom_title
                        WHERE old.is_encrypted = 0;
                        INSERT INTO ClipboardHistory_fts(rowid, search_text, app_name, custom_title)
                        SELECT new.id, new.search_text, new.app_name, new.custom_title
                        WHERE new.is_encrypted = 0;
                    END
                    """)
                }
            } catch {
                log.error("Failed to create FTS5 triggers: \(error.localizedDescription)")
            }

            ftsUsesTrigram = createdWithTrigram
        }

        updateFTSTokenizerState()
        let usesTrigram = syncOnDBQueue { ftsUsesTrigram }
        log.info("FTS5 table and triggers created successfully (trigram=\(usesTrigram))")
    }

    private func createEmbeddingTable() {
        do {
            try syncOnDBQueue {
                guard let db = db else { return }
                let tab = Table("ClipboardHistory_embedding")
                try db.run(tab.create(ifNotExists: true) { t in
                    t.column(EmbeddingCol.id, primaryKey: true)
                    t.column(EmbeddingCol.textHash)
                    t.column(EmbeddingCol.embedding)
                })

                try db.run("""
                    CREATE TRIGGER IF NOT EXISTS ClipboardHistory_embedding_ad AFTER DELETE ON ClipboardHistory BEGIN
                        DELETE FROM ClipboardHistory_embedding WHERE id = old.id;
                    END
                """)

                log.info("Embedding table and triggers created successfully")
            }
        } catch {
            log.error("DB queue failed during embedding table creation: \(error.localizedDescription)")
        }
    }

    private nonisolated func updateFTSTokenizerState() {
        syncOnDBQueue {
            guard let db = db else { return }

            let sql = "SELECT sql FROM sqlite_master WHERE type='table' AND name='ClipboardHistory_fts' LIMIT 1"
            let ftsSQL: String? = (try? db.scalar(sql) as? String) ?? nil

            let normalized = ftsSQL?.lowercased() ?? ""
            let compact = normalized.components(separatedBy: .whitespacesAndNewlines).joined()
            ftsUsesTrigram = compact.contains("tokenize='trigram'") || compact.contains("tokenize=\"trigram\"")
            log.debug("FTS5 tokenizer detected: \(ftsUsesTrigram ? "trigram" : "default")")
        }
    }

    private nonisolated func isFTSTrigramAvailable() -> Bool {
        syncOnDBQueue {
            guard let db = db else { return false }
            let testTable = "ClipboardHistory_fts_trigram_check"
            var available = false

            do {
                try db.run("CREATE VIRTUAL TABLE IF NOT EXISTS \(testTable) USING fts5(content, tokenize='trigram')")
                available = true
            } catch {
                log.debug("FTS5 trigram tokenizer not available: \(error.localizedDescription)")
            }

            do {
                try db.run("DROP TABLE IF EXISTS \(testTable)")
            } catch {
                log.debug("Failed to drop trigram test table: \(error.localizedDescription)")
            }

            return available
        }
    }

    nonisolated func ensureFTSTrigramIfAvailable() {
        dbBackgroundQueue.async(qos: .utility, flags: .enforceQoS) { [weak self] in
            guard let self else { return }
            guard !DeckUserDefaults.securityModeEnabled else { return }
            self.updateFTSTokenizerState()
            guard !self.ftsUsesTrigram else { return }
            guard self.isFTSTrigramAvailable() else { return }

            log.info("FTS5 trigram tokenizer available, rebuilding FTS table for CJK support")
            self.rebuildFTSIndex(preferTrigram: true)
        }
    }

    /// Rebuild FTS index from existing data (call after migration or if FTS gets out of sync)
    nonisolated func rebuildFTSIndex(preferTrigram: Bool? = nil) {
        rebuildFTSIndex(preferTrigram: preferTrigram, respectSecurityMode: true)
    }

    nonisolated func rebuildFTSIndex(preferTrigram: Bool? = nil, respectSecurityMode: Bool) {
        let shouldPreferTrigram = preferTrigram ?? syncOnDBQueue { ftsUsesTrigram }
        createFTS5Table(forceRecreate: true, preferTrigram: shouldPreferTrigram)

        guard !respectSecurityMode || !DeckUserDefaults.securityModeEnabled else {
            invalidateSearchCache()
            log.info("FTS5 index cleared and rebuild skipped in security mode")
            return
        }

        let rebuilt = syncOnDBQueue { () -> Bool in
            guard let db = self.db else { return false }
            do {
                try db.run("""
                INSERT INTO ClipboardHistory_fts(rowid, search_text, app_name, custom_title)
                SELECT id, search_text, app_name, custom_title
                FROM ClipboardHistory
                WHERE is_encrypted = 0
                """)
                return true
            } catch {
                log.error("Failed to rebuild FTS5 index: \(error.localizedDescription)")
                return false
            }
        }

        if rebuilt {
            // Clear the search cache after an FTS rebuild so it matches the index
            invalidateSearchCache()
            log.info("FTS5 index rebuilt successfully")
        }
    }
    
    // MARK: - Schema Versioning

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
    private static let currentSchemaVersion: Int32 = 10
    private static let fileSearchTextBackfillTargetVersion = 1

    private func getSchemaVersion() -> Int32 {
        return withDB {
            guard let db = self.db else { return 0 }
            return Int32(try db.scalar("PRAGMA user_version") as? Int64 ?? 0)
        } ?? 0
    }

    private nonisolated func setSchemaVersion(_ version: Int32) {
        withDB {
            guard let db = self.db else { return }
            try db.run("PRAGMA user_version = \(version)")
        }
    }

    /// Whether the main DB and table reference are still usable after migration (avoids marking success while half-initialized)
    private func migrationStoresLookHealthy() -> Bool {
        syncOnDBQueue { db != nil && table != nil }
    }

    func applyMigrations() -> (healthy: Bool, startsImageMigration: Bool) {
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
            let postMigration: (() async -> Void)?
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

    private func resetSemanticEmbeddingCachesForModelUpgrade() {
        dropVecTables()
        withDB {
            guard let db = self.db else { return }
            try db.run("DELETE FROM ClipboardHistory_embedding")
        }
        SemanticSearchService.shared.clearCache()
        log.info("Semantic embedding cache reset for \(SemanticSearchService.embeddingModelVersion)")
    }

    private func addReceivedFromLanColumnIfNeeded() {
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
    private func backfillReceivedFromLanFlagsIfNeeded() {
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

    private func addTemporaryColumnIfNeeded() {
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

    private func addSourceAnchorColumnIfNeeded() {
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

    private func addEncryptionStateColumnIfNeeded() {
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

    private func addCustomTitleColumnIfNeeded() {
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

    private func rebuildFTSForCustomTitleMigration() {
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
            await self.performFileSearchTextBackfill()
            DeckUserDefaults.fileSearchTextBackfillVersion = Self.fileSearchTextBackfillTargetVersion
        }
    }

    private func performFileSearchTextBackfill() async {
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

            for row in rows {
                guard !Task.isCancelled else { break }
                do {
                    let id = try row.get(Col.id)
                    let rawSearchText = try row.get(Col.searchText)
                    let existingSearchText = decryptString(rawSearchText)

                    let rawData = try row.get(Col.data)
                    let decodedData = decryptData(rawData)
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
    }

    private func migrateLargeImagesIfNeeded(
        finalVersion: Int32,
        postMigration: (() async -> Void)? = nil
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

                guard let item = rowToClipboardItem(row, isEncrypted: nil) else { continue }
                guard item.data.count > Const.largeBlobThreshold else { continue }
                guard let rowId = try? row.get(Col.id) else { continue }

                guard let lease = await BlobStorage.acquireStagingLease() else { return false }
                defer { withExtendedLifetime(lease) {} }
                let path = await BlobStorage.shared.storeAsync(data: item.data, uniqueId: item.uniqueId, lease: lease)

                guard let path else { continue }

                // Avoid storing preview duplicates for blob-backed items.
                guard let encryptedData = encryptData(Data()) else { return false }

                let updated = await withDBAsyncBackground {
                    guard let db = self.db, let table = self.table,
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

    private nonisolated func backfillSemanticEmbeddingsIfNeeded(targetVersion: Int32) {
        // Schema/table creation is complete before this point; semantic embedding
        // population is resumable maintenance and must not gate user_version.
        // Otherwise an empty history (or an interrupted bounded chunk) repeats the
        // migration/backup path on every launch.
        setSchemaVersion(targetVersion)
        log.info("Database schema updated to version \(targetVersion)")
        scheduleSemanticEmbeddingBackfillIfNeeded()
    }

    nonisolated func scheduleSemanticEmbeddingBackfillIfNeeded() {
        guard shouldScheduleSemanticEmbeddingBackfill() else { return }
        let shouldStart = semanticEmbeddingBackfillStateQueue.sync {
            guard !semanticEmbeddingBackfillInProgress else { return false }
            semanticEmbeddingBackfillInProgress = true
            return true
        }
        guard shouldStart else { return }
        Task(priority: .background) { [weak self] in
            guard let self else { return }
            let result = await self.performSemanticEmbeddingBackfill()

            let shouldContinue = !Task.isCancelled && self.shouldScheduleSemanticEmbeddingBackfill()
            self.semanticEmbeddingBackfillStateQueue.sync {
                self.semanticEmbeddingBackfillInProgress = false
            }

            if shouldContinue {
                let retryOnlyDelay: UInt64 = 5_000_000_000
                let normalDelay: UInt64 = 250_000_000
                let delay = result.advanced == 0 && result.retryableFailures > 0 ? retryOnlyDelay : normalDelay
                try? await Task.sleep(nanoseconds: delay)
                self.scheduleSemanticEmbeddingBackfillIfNeeded()
            }
        }
    }

    private nonisolated func shouldScheduleSemanticEmbeddingBackfill() -> Bool {
        syncOnDBBackgroundQueue {
            guard let db = db else { return false }
            let version = semanticBackfillDataVersion(db)
            if let version, let completedSemanticBackfillCheck,
               completedSemanticBackfillCheck.connection.value === db,
               completedSemanticBackfillCheck.version == version {
                return false
            }
            completedSemanticBackfillCheck = nil

            let sql = """
                SELECT 1
                FROM ClipboardHistory ch
                LEFT JOIN ClipboardHistory_embedding e ON ch.id = e.id
                WHERE e.id IS NULL
                LIMIT 1
            """
            guard let hasMissingEmbeddings = try? db.prepare(sql).step() else {
                return false
            }
            if !hasMissingEmbeddings, let version, semanticBackfillDataVersion(db) == version {
                completedSemanticBackfillCheck = (WeakWriterConnection(db), version)
            }
            return hasMissingEmbeddings
        }
    }

    private nonisolated func semanticBackfillDataVersion(_ db: Connection) -> UInt32? {
        guard sqlite3_get_autocommit(db.handle) != 0,
              sqlite3_txn_state(db.handle, "main") == SQLITE_TXN_NONE,
              (try? db.scalar("PRAGMA main.data_version")) != nil else { return nil }
        // The PRAGMA refreshes the pager for external commits. The file control also sees commits on this connection.
        var version: UInt32 = 0
        return sqlite3_file_control(db.handle, "main", SQLITE_FCNTL_DATA_VERSION, &version) == SQLITE_OK ? version : nil
    }

    private nonisolated func performSemanticEmbeddingBackfill() async -> SemanticEmbeddingBackfillResult {
        let batchSize = 50
        let maxItems = DeckUserDefaults.securityModeEnabled ? 100 : 200
        var processed = 0
        var advanced = 0
        var retryableFailures = 0
        var lastSeenID: Int64 = 0

        while processed < maxItems {
            guard !Task.isCancelled else { break }

            let startAfterID = lastSeenID
            let rows: [(id: Int64, searchText: String, isEncrypted: Bool?)] = await withDBAsyncBackground {
                guard let db = self.db else { return [] }
                let sql = """
                    SELECT ch.id, ch.search_text, ch.is_encrypted
                    FROM ClipboardHistory ch
                    LEFT JOIN ClipboardHistory_embedding e ON ch.id = e.id
                    WHERE e.id IS NULL
                      AND ch.id > ?
                    ORDER BY ch.id ASC
                    LIMIT ?
                """
                let stmt = try db.prepare(sql).bind(startAfterID, batchSize)
                var result: [(Int64, String, Bool?)] = []
                while let row = try stmt.failableNext() {
                    if let id = row[0] as? Int64, let text = row[1] as? String {
                        let rawEncrypted = row[2]
                        let isEncrypted: Bool?
                        if let value = rawEncrypted as? Bool {
                            isEncrypted = value
                        } else if let value = rawEncrypted as? Int64 {
                            isEncrypted = value != 0
                        } else if let value = rawEncrypted as? Int {
                            isEncrypted = value != 0
                        } else {
                            isEncrypted = nil
                        }
                        result.append((id, text, isEncrypted))
                    }
                }
                return result
            } ?? []

            guard !rows.isEmpty else { break }
            lastSeenID = rows.last?.id ?? lastSeenID

            for row in rows {
                guard !Task.isCancelled else { break }
                let rawText: String
                switch decryptStringForBackgroundBackfill(row.searchText, isEncrypted: row.isEncrypted) {
                case .text(let text):
                    rawText = text
                case .retry:
                    retryableFailures += 1
                    processed += 1
                    continue
                }

                let normalized = SemanticSearchService.normalizedSemanticText(rawText)
                guard !normalized.isEmpty else {
                    storeSemanticEmbeddingSkipMarker(id: row.id, normalizedText: normalized, reason: "empty")
                    processed += 1
                    advanced += 1
                    continue
                }

                let textHash = SemanticSearchService.semanticTextHash(normalizedText: normalized)
                guard let vector = SemanticSearchService.shared.vector(for: normalized, cacheKey: "i:\(row.id)-\(textHash)") else {
                    storeSemanticEmbeddingSkipMarker(id: row.id, normalizedText: normalized, reason: "unavailable")
                    processed += 1
                    advanced += 1
                    continue
                }
                storeSemanticEmbedding(id: row.id, textHash: textHash, vector: vector)
                processed += 1
                advanced += 1
                if processed >= maxItems { break }
            }

            await Task.yield()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        if processed > 0 {
            await log.info("Semantic embedding backfill completed: attempted=\(processed), advanced=\(advanced), retryable=\(retryableFailures)")
        }
        return SemanticEmbeddingBackfillResult(attempted: processed, advanced: advanced, retryableFailures: retryableFailures)
    }

    private nonisolated func decryptStringForBackgroundBackfill(_ string: String, isEncrypted: Bool?) -> BackgroundStringDecryptionResult {
        let shouldDecrypt = isEncrypted ?? DeckUserDefaults.securityModeEnabled
        guard shouldDecrypt else { return .text(string) }
        guard let data = Data(base64Encoded: string) else { return .text(string) }
        guard let decrypted = SecurityService.backgroundDecryptSilently(data),
              let result = String(data: decrypted, encoding: .utf8) else {
            return .retry
        }
        return .text(result)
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
