// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    // Fullwidth punctuation (e.g. ， and ：) doesn't fold to ASCII with our compare
    // options. Including it here would make most Chinese documents fallback candidates.
    nonisolated static let foldedSearchRowsSQL: String = {
        let pattern = "*[\u{0080}-\u{07ff}\u{1000}-\u{1fff}\u{212a}\u{212b}\u{f000}-\u{ff00}\u{ff61}-\u{ffff}]*"
        // Comparing byte and scalar counts avoids a GLOB scan on long ASCII bodies.
        return """
            is_encrypted = 0 AND (
                (length(CAST(search_text AS BLOB)) != length(search_text) AND search_text GLOB '\(pattern)')
                OR custom_title GLOB '\(pattern)' OR app_name GLOB '\(pattern)'
            )
            """
    }()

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

    nonisolated func installAppBundleFunction(on connection: Connection, role: String) {
        connection.createFunction("app_bundle", argumentCount: 1, deterministic: true) { args in
            guard args.count == 1, let path = args[0] as? String else {
                return ""
            }
            return SearchQuery.appBundleName(from: path)
        }
        log.debug("Registered custom app_bundle function for SQLite \(role)")
    }

    nonisolated func installFoldedContainsFunction(on connection: Connection, role: String) {
        let flags = SQLITE_UTF8 | SQLITE_DETERMINISTIC
        let rc = sqlite3_create_function_v2(
            connection.handle,
            "folded_contains",
            2,
            flags,
            nil,
            { context, argc, argv in
                guard argc == 2, let argv,
                      let needlePtr = sqlite3_value_text(argv[0]),
                      let hayPtr = sqlite3_value_text(argv[1]) else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let needleLen = Int(sqlite3_value_bytes(argv[0]))
                let hayLen = Int(sqlite3_value_bytes(argv[1]))
                guard needleLen > 0, hayLen > 0 else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let needleBuf = UnsafeBufferPointer(start: needlePtr, count: needleLen)
                let hayBuf = UnsafeBufferPointer(start: hayPtr, count: hayLen)
                let matched = SearchQueryMatcher.utf8FoldedContains(needle: needleBuf, in: hayBuf)
                sqlite3_result_int(context, matched ? 1 : 0)
            },
            nil,
            nil,
            nil
        )
        if rc == SQLITE_OK {
            log.debug("Registered custom folded_contains function for SQLite \(role)")
        } else {
            log.warn("Failed to register custom folded_contains function for SQLite \(role): rc=\(rc)")
        }
    }

    nonisolated func installFoldedFileTextContainsFunction(on connection: Connection, role: String) {
        let flags = SQLITE_UTF8 | SQLITE_DETERMINISTIC
        let rc = sqlite3_create_function_v2(
            connection.handle,
            "folded_file_text_contains",
            2,
            flags,
            nil,
            { context, argc, argv in
                guard argc == 2, let argv,
                      let needlePtr = sqlite3_value_text(argv[0]),
                      let hayPtr = sqlite3_value_text(argv[1]) else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let needleLen = Int(sqlite3_value_bytes(argv[0]))
                let hayLen = Int(sqlite3_value_bytes(argv[1]))
                guard needleLen > 0, hayLen > 0 else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let needleBuf = UnsafeBufferPointer(start: needlePtr, count: needleLen)
                let hayBuf = UnsafeBufferPointer(start: hayPtr, count: hayLen)
                let matched = SearchQueryMatcher.utf8FoldedFileTextContains(needle: needleBuf, in: hayBuf)
                sqlite3_result_int(context, matched ? 1 : 0)
            },
            nil,
            nil,
            nil
        )
        if rc == SQLITE_OK {
            log.debug("Registered custom folded_file_text_contains function for SQLite \(role)")
        } else {
            log.warn("Failed to register custom folded_file_text_contains function for SQLite \(role): rc=\(rc)")
        }
    }

    nonisolated func installSearchFunctions(on connection: Connection, role: String) {
        installRegexpFunction(on: connection, role: role)
        installAppBundleFunction(on: connection, role: role)
        installFoldedContainsFunction(on: connection, role: role)
        installFoldedFileTextContainsFunction(on: connection, role: role)
    }

    /// - Returns: Whether registration completed on a valid writer; an unavailable reader is allowed to fall back to the writer read path.
    nonisolated func registerCustomFunctions() -> Bool {
        let writerOK = syncOnDBQueue {
            guard let db = db else { return false }
            installSearchFunctions(on: db, role: "writer")
            return true
        }

        let readerOK = syncOnDBReadQueue {
            guard let readerDb else { return true }
            installSearchFunctions(on: readerDb, role: "reader")
            return true
        }

        return writerOK && readerOK
    }

    private nonisolated static let ftsInsertTriggerSQL = """
        CREATE TRIGGER ClipboardHistory_ai
        AFTER INSERT ON ClipboardHistory
        WHEN new.is_encrypted = 0
        BEGIN
            INSERT INTO ClipboardHistory_fts(rowid, search_text, app_name, custom_title)
            VALUES (new.id, new.search_text, new.app_name, new.custom_title);
        END
        """

    private nonisolated static let ftsDeleteTriggerSQL = """
        CREATE TRIGGER ClipboardHistory_ad
        AFTER DELETE ON ClipboardHistory
        WHEN old.is_encrypted = 0
        BEGIN
            INSERT INTO ClipboardHistory_fts(ClipboardHistory_fts, rowid, search_text, app_name, custom_title)
            VALUES ('delete', old.id, old.search_text, old.app_name, old.custom_title);
        END
        """

    private nonisolated static let ftsUpdateTriggerSQL = """
        CREATE TRIGGER ClipboardHistory_au
        AFTER UPDATE OF id, search_text, app_name, custom_title, is_encrypted ON ClipboardHistory
        WHEN old.id IS NOT new.id
          OR old.search_text IS NOT new.search_text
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
        """

    private nonisolated static func compactSQL(_ sql: String?) -> String {
        guard let sql else { return "" }
        var out = ""
        out.reserveCapacity(sql.utf8.count)
        for byte in sql.utf8 {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                continue
            }
            if byte >= 0x41 && byte <= 0x5A {
                out.unicodeScalars.append(UnicodeScalar(byte + 32))
            } else {
                out.unicodeScalars.append(UnicodeScalar(byte))
            }
        }
        return out
    }

    private nonisolated static let expectedFTSTriggerSQLCompact: [String: String] = [
        "ClipboardHistory_ai": compactSQL(ftsInsertTriggerSQL),
        "ClipboardHistory_ad": compactSQL(ftsDeleteTriggerSQL),
        "ClipboardHistory_au": compactSQL(ftsUpdateTriggerSQL),
    ]

    private nonisolated static func ftsSQLUsesTrigram(_ ftsSQL: String?) -> Bool {
        let compact = compactSQL(ftsSQL)
        return compact.contains("tokenize='trigram'") || compact.contains("tokenize=\"trigram\"")
    }

    private nonisolated func existingFTSTriggersMatch(in db: Connection) -> Bool {
        do {
            let stmt = try db.prepare(
                "SELECT name, sql FROM sqlite_master WHERE type='trigger' AND name IN ('ClipboardHistory_ai', 'ClipboardHistory_ad', 'ClipboardHistory_au')"
            )
            var matched = 0
            while let row = try stmt.failableNext() {
                guard let name = row[0] as? String,
                      let expected = Self.expectedFTSTriggerSQLCompact[name],
                      Self.compactSQL(row[1] as? String) == expected else {
                    return false
                }
                matched += 1
            }
            return matched == Self.expectedFTSTriggerSQLCompact.count
        } catch {
            return false
        }
    }

    /// Fast read-only schema check for warm launches on an already-initialized database.
    /// Avoids executing ~15 DDL statements and an unconditional FTS trigger DROP/CREATE write transaction.
    private nonisolated func fastVerifyWarmSchema(in db: Connection, tab: Table) -> Bool {
        guard !DeckUserDefaults.securityModeEnabled else { return false }
        guard let userVersion = try? db.scalar("PRAGMA user_version") as? Int64, userVersion >= 10 else {
            return false
        }
        do {
            let stmt = try db.prepare("SELECT type, name, sql FROM sqlite_master")
            var tables = Set<String>()
            var indexes = Set<String>()
            var ftsSQL: String? = nil
            var matchedFTSTriggers = 0
            var hasEmbeddingTrigger = false
            var hasReorderTrigger = false
            while let row = try stmt.failableNext() {
                guard let type = row[0] as? String, let name = row[1] as? String else { continue }
                switch type {
                case "table":
                    tables.insert(name)
                    if name == "ClipboardHistory_fts" {
                        ftsSQL = row[2] as? String
                    }
                case "index":
                    indexes.insert(name)
                case "trigger":
                    if let expected = Self.expectedFTSTriggerSQLCompact[name],
                       Self.compactSQL(row[2] as? String) == expected {
                        matchedFTSTriggers += 1
                    } else if name == "ClipboardHistory_embedding_ad" {
                        hasEmbeddingTrigger = true
                    } else if name == "ClipboardHistory_reorder" {
                        hasReorderTrigger = true
                    }
                default:
                    break
                }
            }

            let requiredTables = [
                "ClipboardHistory",
                "ClipboardHistory_fts",
                "ClipboardHistory_embedding",
                "SyncOutbox",
                "SyncControl",
                "SyncWaiting",
                "SyncOriginals",
            ]
            for name in requiredTables where !tables.contains(name) {
                return false
            }
            let requiredIndexes = [
                "idx_clipboardhistory_ts_id",
                "idx_clipboardhistory_item_type_ts_id",
                "idx_clipboardhistory_tag_ts_id",
                "idx_clipboardhistory_unique_id",
                "idx_clipboardhistory_folded_search",
                "idx_clipboardhistory_plaintext_app_path_name",
                "idx_clipboardhistory_app_path_ts_id",
                "idx_clipboardhistory_type_ts_id",
                "idx_clipboardhistory_blob_path",
            ]
            for name in requiredIndexes where !indexes.contains(name) {
                return false
            }
            guard matchedFTSTriggers == Self.expectedFTSTriggerSQLCompact.count,
                  hasEmbeddingTrigger, hasReorderTrigger else {
                return false
            }
            guard (try? db.scalar("SELECT 1 FROM SyncControl LIMIT 1")) != nil else {
                return false
            }
            if syncRecorder != nil {
                try installSyncTriggers(in: db)
            }
            table = tab
            ftsUsesTrigram = Self.ftsSQLUsesTrigram(ftsSQL)
            publishSearchTopologySnapshot()
            return true
        } catch {
            return false
        }
    }

    /// - Returns: Whether the main table was created and the `table` reference assigned.
    nonisolated func createTable() -> Bool {
        let schema = Diagnostics.begin(.historySchema)
        var marksUpdated = false
        do {
            let ready = try syncOnDBQueue {
                guard let db = db else { return false }
                let tab = Table("ClipboardHistory")
                if fastVerifyWarmSchema(in: db, tab: tab) {
                    log.info("Database schema verified via warm fast path (trigram=\(ftsUsesTrigram))")
                    return true
                }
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
                // Everything below names the columns, so an older table gets them first.
                try db.transaction(.immediate) {
                    try Self.addMissingColumns(in: db)
                    if DeckUserDefaults.securityModeEnabled {
                        // Every clip of a protected history is marked. Its search index is made anew below.
                        try Self.dropFTSTriggers(in: db)
                        try db.run("UPDATE ClipboardHistory SET is_encrypted = 1 WHERE is_encrypted = 0")
                        marksUpdated = db.changes > 0
                    }
                }

                // Composite index for stable (timestamp,id) ordering.
                // - Keyset pagination depends on this to avoid OFFSET scans.
                // - Also covers single-column timestamp queries as its leftmost prefix.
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
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_folded_search
                        ON ClipboardHistory(id) WHERE \(Self.foldedSearchRowsSQL)
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_folded_search: \(error.localizedDescription)")
                }
                // Partial covering index for DISTINCT (app_path, app_name) lookup on plaintext rows.
                // Avoids scanning large BLOB-overflow table pages after every clipboard copy while
                // keeping `is_encrypted` out of the index key so SQLite never hijacks recency queries
                // (`WHERE is_encrypted = 0 ... ORDER BY timestamp DESC, id DESC LIMIT ?`) into a temp sort.
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_plaintext_app_path_name
                        ON ClipboardHistory(app_path, app_name)
                        WHERE is_encrypted = 0
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_plaintext_app_path_name: \(error.localizedDescription)")
                }
                // Composite indexes for fast app_path and pasteboard-type queries (plaintext & Security Mode)
                // and sub-millisecond covering pre-filters in multi-term faceted search.
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_app_path_ts_id
                        ON ClipboardHistory(app_path, timestamp DESC, id DESC)
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_app_path_ts_id: \(error.localizedDescription)")
                }
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_type_ts_id
                        ON ClipboardHistory(type, timestamp DESC, id DESC)
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_type_ts_id: \(error.localizedDescription)")
                }
                // Every writer uses ON CONFLICT(unique_id). The index and legacy deduplication
                // must succeed together before a connection is ready for writes.
                let uniqueIndex = """
                    CREATE UNIQUE INDEX IF NOT EXISTS idx_clipboardhistory_unique_id
                    ON ClipboardHistory(unique_id) WHERE unique_id <> ''
                    """
                try db.transaction(.immediate) {
                    do {
                        try db.run(uniqueIndex)
                    } catch where sqlite3_errcode(db.handle) == SQLITE_CONSTRAINT {
                        try db.run("""
                            DELETE FROM ClipboardHistory
                            WHERE unique_id <> ''
                              AND id NOT IN (
                                SELECT MAX(id) FROM ClipboardHistory
                                WHERE unique_id <> ''
                                GROUP BY unique_id
                              )
                            """)
                        try db.run(uniqueIndex)
                    }
                }
                // Partial index for fast blob_path scans (backup verification, cleanup sweeps, maintenance).
                do {
                    try db.run("""
                        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_blob_path
                        ON ClipboardHistory(id)
                        WHERE blob_path IS NOT NULL
                        """)
                } catch {
                    log.debug("Failed to create idx_clipboardhistory_blob_path: \(error.localizedDescription)")
                }

                try createSyncTables(in: db)
                // A reordered clip keeps its content identity. Derived values keyed by its old
                // row number belong to the previous copy, just as on deletion.
                try db.run("""
                    CREATE TRIGGER IF NOT EXISTS ClipboardHistory_reorder
                    AFTER UPDATE OF id ON ClipboardHistory WHEN old.id <> new.id BEGIN
                        DELETE FROM ClipboardHistory_embedding WHERE id = old.id;
                        DELETE FROM SyncOriginals WHERE history_id = old.id;
                    END
                    """)

                table = tab

                createFTS5Table()
                createEmbeddingTable()

                log.info("Database table created successfully")
                return true
            }
            schema?.finish(ready ? (marksUpdated ? .marksUpdated : .success) : .databaseFailed)
            return ready
        } catch {
            schema?.finish(.databaseFailed)
            log.error("DB queue failed during table creation: \(error.localizedDescription)")
            return false
        }
    }

    /// The columns that came after 1.0, for histories and backups of older versions.
    nonisolated static func addMissingColumns(in db: Connection) throws {
        let columns = Set(try SQLiteIntegrity.strings(db.handle, "SELECT name FROM pragma_table_info('ClipboardHistory')"))
        for (name, definition) in [
            ("blob_path", "TEXT"), ("is_temporary", "INTEGER NOT NULL DEFAULT 0"), ("source_anchor", "TEXT"),
            ("is_encrypted", "INTEGER NOT NULL DEFAULT 0"), ("custom_title", "TEXT"),
            ("received_from_lan", "INTEGER NOT NULL DEFAULT 0"), ("clipboard_representations", "BLOB")
        ] where !columns.contains(name) {
            try db.run("ALTER TABLE ClipboardHistory ADD COLUMN \(name) \(definition)")
        }
    }

    private nonisolated static func dropFTSTriggers(in db: Connection) throws {
        try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_ai")
        try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_ad")
        try db.run("DROP TRIGGER IF EXISTS ClipboardHistory_au")
    }

    nonisolated func dropFTS5TableAndTriggers(in db: Connection) throws {
        try Self.dropFTSTriggers(in: db)
        try db.run("DROP TABLE IF EXISTS ClipboardHistory_fts")
        ftsUsesTrigram = false
        publishSearchTopologySnapshot()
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

    nonisolated func createFTS5Table(
        forceRecreate: Bool = false, preferTrigram: Bool = true, respectSecurityMode: Bool = true
    ) {
        syncOnDBQueue {
            guard let db else { return }
            let skipPlaintext = respectSecurityMode && DeckUserDefaults.securityModeEnabled
            let shouldRecreateIndex = forceRecreate || skipPlaintext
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

            // Readers must see the old complete index or the new complete index.
            // A partially populated trigram index would silently hide literal hits.
            do {
                try db.transaction(.immediate) {
                    if shouldRecreateIndex { try dropFTS5TableAndTriggers(in: db) }
                    let exists = try db.scalar("""
                        SELECT 1 FROM sqlite_master WHERE type='table' AND name='ClipboardHistory_fts'
                        """) != nil
                    if preferTrigram {
                        do { try db.run(trigramSQL) }
                        catch {
                            log.warn("FTS5 trigram unavailable, falling back to default: \(error.localizedDescription)")
                            try db.run(defaultSQL)
                        }
                    } else {
                        try db.run(defaultSQL)
                    }
                    if !exists || !existingFTSTriggersMatch(in: db) {
                        try Self.dropFTSTriggers(in: db)
                        try db.run(Self.ftsInsertTriggerSQL)
                        try db.run(Self.ftsDeleteTriggerSQL)
                        try db.run(Self.ftsUpdateTriggerSQL)
                    }
                    if !exists && !skipPlaintext {
                        try db.run("""
                            INSERT INTO ClipboardHistory_fts(rowid, search_text, app_name, custom_title)
                            SELECT id, search_text, app_name, custom_title
                            FROM ClipboardHistory WHERE is_encrypted = 0
                            """)
                    }
                }
            } catch {
                log.error("Failed to install FTS5 index and triggers: \(error.localizedDescription)")
            }
            updateFTSTokenizerState()
        }
    }

    nonisolated func createEmbeddingTable() {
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

            ftsUsesTrigram = Self.ftsSQLUsesTrigram(ftsSQL)
            publishSearchTopologySnapshot()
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
        createFTS5Table(
            forceRecreate: true, preferTrigram: shouldPreferTrigram, respectSecurityMode: respectSecurityMode
        )
        invalidateSearchCache()
    }
}
