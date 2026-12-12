// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    // Fullwidth punctuation (e.g. ， and ：) doesn't fold to ASCII with our compare
    // options. Including it here would make most Chinese documents fallback candidates.
    nonisolated static let foldedSearchRowsSQL: String = {
        let pattern = "*[\u{0080}-\u{07ff}\u{1000}-\u{1fff}\u{f000}-\u{ff00}\u{ff61}-\u{ffff}]*"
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
    func registerCustomFunctions() -> Bool {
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

                try createSyncTables(in: db)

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

    func createEmbeddingTable() {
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
}
