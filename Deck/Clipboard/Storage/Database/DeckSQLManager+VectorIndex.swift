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
    /// Cascade triggers reference vec0 tables; without the module every DELETE on
    /// the history would fail with "no such module: vec0". Triggers are recreated
    /// by `ensureVecTable` once the module is available again.
    func dropVectorTriggersIfModuleMissing() {
        syncOnDBQueue {
            guard let db, !vecIndexEnabled else { return }
            let schema = (try? SQLiteIntegrity.schemaObjects(db.handle)) ?? []
            for trigger in schema where trigger.type == "trigger" && trigger.sql?.contains(vecTableBaseName) == true {
                do {
                    try db.run("DROP TRIGGER IF EXISTS \(SQLiteIntegrity.quoted(trigger.name))")
                    log.warn("Dropped vector trigger \(trigger.name) because sqlite-vec is unavailable")
                } catch {
                    log.error("Failed to drop vector trigger \(trigger.name): \(error.localizedDescription)")
                }
            }
        }
    }

    private typealias SQLiteEnableLoadExtensionFn = @convention(c) (OpaquePointer?, Int32) -> Int32
    private typealias SQLiteLoadExtensionFn = @convention(c) (
        OpaquePointer?,
        UnsafePointer<Int8>?,
        UnsafePointer<Int8>?,
        UnsafeMutablePointer<UnsafeMutablePointer<Int8>?>?
    ) -> Int32
    private func resolveSQLiteLoadExtensionAPI() -> (enable: SQLiteEnableLoadExtensionFn, load: SQLiteLoadExtensionFn)? {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let enablePtr = dlsym(handle, "sqlite3_enable_load_extension"),
              let loadPtr = dlsym(handle, "sqlite3_load_extension") else {
            return nil
        }
        let enable = unsafeBitCast(enablePtr, to: SQLiteEnableLoadExtensionFn.self)
        let load = unsafeBitCast(loadPtr, to: SQLiteLoadExtensionFn.self)
        return (enable, load)
    }

    func initializeSQLiteVecOnConnection() {
        syncOnDBQueue {
            guard let db = db else { return }
            vecIndexEnabled = registerStaticVec(on: db, role: "writer")
            if vecIndexEnabled {
                log.info("sqlite-vec initialized via sqlite3_vec_init (static)")
                cleanupLegacyVecTableIfNeeded()
            }
        }
    }

    private nonisolated func registerStaticVec(on db: Connection, role: String) -> Bool {
        var error: UnsafeMutablePointer<Int8>?
        defer { if let error { sqlite3_free(error) } }
        // sqlite-vec is compiled with SQLITE_CORE, so pApi can be nil.
        let rc = sqlite3_vec_init(db.handle, &error, nil)
        guard rc == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "unknown error"
            log.debug("sqlite-vec init failed for \(role) (rc=\(rc)): \(message)")
            return false
        }
        return true
    }

    func loadSQLiteVecExtensionIfAvailable() {
        // Static init succeeded; skip dynamic extension loading.
        if vecIndexEnabled { return }

        let candidates = vecExtensionCandidateURLs()
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            log.debug("sqlite-vec extension not found, vector index disabled")
            return
        }

        guard let api = resolveSQLiteLoadExtensionAPI() else {
            log.debug("SQLite load_extension API not available, vector index disabled")
            return
        }

        let didEnable = syncOnDBQueue { () -> Bool in
            guard let db = db else { return false }
            if vecIndexEnabled {
                return true
            }
            var error: UnsafeMutablePointer<Int8>?
            let rc: Int32 = url.path.withCString { path in
                _ = api.enable(db.handle, 1)
                defer { _ = api.enable(db.handle, 0) }
                return api.load(db.handle, path, nil, &error)
            }

            if rc == SQLITE_OK {
                vecIndexEnabled = true
                log.info("Loaded sqlite-vec extension at: \(url.path)")
            } else {
                let message = error.map { String(cString: $0) } ?? "unknown error"
                if let error { sqlite3_free(error) }
                log.debug("Failed to load sqlite-vec extension: \(message)")
            }
            return vecIndexEnabled
        }

        if didEnable {
            cleanupLegacyVecTableIfNeeded()
        }
    }

    private func vecExtensionCandidateURLs() -> [URL] {
        var searchPaths: [URL] = []
        let bundle = Bundle.main
        if let url = bundle.resourceURL {
            searchPaths.append(url)
        }
        if let url = bundle.privateFrameworksURL {
            searchPaths.append(url)
        }
        if let url = bundle.builtInPlugInsURL {
            searchPaths.append(url)
        }
        if let url = bundle.executableURL?.deletingLastPathComponent() {
            searchPaths.append(url)
        }

        var result: [URL] = []
        for dir in searchPaths {
            for name in vecExtensionFileNames {
                result.append(dir.appendingPathComponent(name))
            }
        }
        return result
    }

    func loadPersistedVecActiveTables() {
        #if DEBUG
        if MemOptIsolation.isActive {
            vecActiveTableNames = [:]
            return
        }
        #endif
        guard let data = UserDefaults.standard.data(forKey: vecActiveTablesDefaultsKey),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            vecActiveTableNames = [:]
            return
        }
        var mapped: [Int: String] = [:]
        for (dimensionText, tableName) in raw {
            guard let dimension = Int(dimensionText), dimension > 0 else { continue }
            guard !tableName.isEmpty else { continue }
            let defaultName = vecDefaultTableName(for: dimension)
            // The default table is the natural fallback and is not persisted; only recovery table mappings are.
            guard tableName != defaultName else { continue }
            mapped[dimension] = tableName
        }
        vecActiveTableNames = mapped
    }

    private nonisolated func persistVecActiveTables() {
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif
        var persisted: [Int: String] = [:]
        for (dimension, tableName) in vecActiveTableNames {
            if !tableName.isEmpty, tableName != vecDefaultTableName(for: dimension) {
                persisted[dimension] = tableName
            }
        }
        guard !persisted.isEmpty else {
            UserDefaults.standard.removeObject(forKey: vecActiveTablesDefaultsKey)
            return
        }
        var raw: [String: String] = [:]
        raw.reserveCapacity(persisted.count)
        for (dimension, tableName) in persisted {
            raw[String(dimension)] = tableName
        }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: vecActiveTablesDefaultsKey)
        }
    }

    private nonisolated func vecDefaultTableName(for dimension: Int) -> String {
        "\(vecTableBaseName)_\(dimension)"
    }

    private nonisolated func vecRecoveryTableName(for dimension: Int) -> String {
        vecRecoverySequence += 1
        let ts = Int(Date().timeIntervalSince1970)
        return "\(vecTableBaseName)_recovery_\(dimension)_\(ts)_\(vecRecoverySequence)"
    }

    private nonisolated func vecTableName(for dimension: Int) -> String {
        vecActiveTableNames[dimension] ?? vecDefaultTableName(for: dimension)
    }

    private nonisolated func setVecActiveTableName(dimension: Int, tableName: String) {
        guard dimension > 0 else { return }
        let defaultName = vecDefaultTableName(for: dimension)
        if tableName == defaultName {
            guard vecActiveTableNames.removeValue(forKey: dimension) != nil else { return }
            persistVecActiveTables()
            return
        }
        guard vecActiveTableNames[dimension] != tableName else { return }
        vecActiveTableNames[dimension] = tableName
        persistVecActiveTables()
    }

    private nonisolated func vecLegacyTriggerName(for dimension: Int) -> String {
        "\(vecTableBaseName)_ad_\(dimension)"
    }

    private nonisolated func vecTriggerName(for tableName: String) -> String {
        "\(tableName)_ad"
    }

    private nonisolated func vecTriggerName(for tableName: String, dimension: Int) -> String {
        tableName == vecDefaultTableName(for: dimension)
            ? vecLegacyTriggerName(for: dimension)
            : vecTriggerName(for: tableName)
    }

    private nonisolated func vecTableExists(_ tableName: String, db: Connection) -> Bool {
        let sql = "SELECT name FROM sqlite_master WHERE type='table' AND name=? LIMIT 1"
        return (try? db.scalar(sql, tableName) as? String) != nil
    }

    private func listVecTables() -> [String] {
        return (try? syncOnDBQueue {
            guard let db = db else { return [] }
            let sql = """
                SELECT name FROM sqlite_master
                WHERE type='table'
                  AND name LIKE ?
                  AND sql IS NOT NULL
                  AND sql LIKE 'CREATE VIRTUAL TABLE%'
                  AND instr(lower(sql), 'using vec0') > 0
            """
            let pattern = "\(vecTableBaseName)%"
            let stmt = try db.prepare(sql).bind(pattern)
            var names: [String] = []
            while let row = try stmt.failableNext() {
                if let name = row[0] as? String {
                    names.append(name)
                }
            }
            return names
        }) ?? []
    }

    private nonisolated func listVecTables(for dimension: Int, db: Connection) -> [String] {
        guard dimension > 0 else { return [] }
        let defaultName = vecDefaultTableName(for: dimension)
        let recoveryPattern = "\(vecTableBaseName)_recovery_\(dimension)_%"
        do {
            let sql = """
                SELECT name FROM sqlite_master
                WHERE type='table'
                  AND (name = ? OR name LIKE ?)
                  AND sql IS NOT NULL
                  AND sql LIKE 'CREATE VIRTUAL TABLE%'
                  AND instr(lower(sql), 'using vec0') > 0
                ORDER BY name
            """
            let stmt = try db.prepare(sql).bind(defaultName, recoveryPattern)
            var names: [String] = []
            while let row = try stmt.failableNext() {
                if let name = row[0] as? String {
                    names.append(name)
                }
            }
            return names
        } catch {
            return []
        }
    }

    private nonisolated func resolveVecActiveTableName(dimension: Int, db: Connection) -> String {
        let defaultName = vecDefaultTableName(for: dimension)
        let recoveryPrefix = "\(vecTableBaseName)_recovery_\(dimension)_"
        let tables = listVecTables(for: dimension, db: db)
        let latestRecovery = Self.latestRecoveryVecTable(in: tables, recoveryPrefix: recoveryPrefix)

        if let active = vecActiveTableNames[dimension] {
            if vecTableExists(active, db: db) {
                if active.hasPrefix(recoveryPrefix) {
                    return active
                }
                if let latestRecovery {
                    if latestRecovery != active {
                        setVecActiveTableName(dimension: dimension, tableName: latestRecovery)
                    }
                    return latestRecovery
                }
                return active
            }
            vecActiveTableNames.removeValue(forKey: dimension)
            persistVecActiveTables()
        }

        if let latestRecovery {
            setVecActiveTableName(dimension: dimension, tableName: latestRecovery)
            return latestRecovery
        }
        setVecActiveTableName(dimension: dimension, tableName: defaultName)
        return defaultName
    }

    private nonisolated static func latestRecoveryVecTable(
        in tables: [String],
        recoveryPrefix: String
    ) -> String? {
        var latest: String?
        for table in tables {
            guard table.hasPrefix(recoveryPrefix) else { continue }
            if latest == nil || table > latest! {
                latest = table
            }
        }
        return latest
    }

    private func cleanupObsoleteVecTables(dimension: Int, activeTableName: String, db: Connection) {
        let tables = listVecTables(for: dimension, db: db)
        guard !tables.isEmpty else { return }
        let defaultName = vecDefaultTableName(for: dimension)
        for name in tables where name != activeTableName {
            guard !vecCleanupDeferredTables.contains(name) else { continue }
            var triggerNames = [vecTriggerName(for: name)]
            if name == defaultName {
                triggerNames.append(vecLegacyTriggerName(for: dimension))
            }
            for triggerName in Set(triggerNames) {
                do {
                    try db.run("DROP TRIGGER IF EXISTS \(triggerName)")
                } catch {
                    log.debug("Failed to drop vec trigger \(triggerName): \(error.localizedDescription)")
                }
            }
            if dropVecTableWithShadowCleanup(name, db: db) {
                vecCleanupDeferredTables.remove(name)
                log.info("Dropped obsolete vec table \(name)")
            } else {
                if vecCleanupDeferredTables.insert(name).inserted {
                    log.warn("Deferred obsolete vec table cleanup for \(name); will retry after future reinitialize")
                }
            }
        }
    }

    @discardableResult
    private func dropVecTableWithShadowCleanup(_ tableName: String, db: Connection) -> Bool {
        do {
            try db.run("DROP TABLE IF EXISTS \(tableName)")
            return true
        } catch {
            let merged = "\(error.localizedDescription) \(String(reflecting: error))".lowercased()
            if merged.contains("shadow") || merged.contains("may not be dropped") {
                // sqlite-vec shadow tables cannot be dropped directly; defer cleanup to a later launch.
                log.debug("Vec table \(tableName) cleanup deferred due to shadow dependency: \(error.localizedDescription)")
                return false
            }
            log.debug("Failed to drop vec table \(tableName): \(error.localizedDescription)")
            return false
        }
    }

    private func cleanupLegacyVecTableIfNeeded() {
        syncOnDBQueue {
            guard let db = db else { return }
            guard !vecLegacyTableCleaned else { return }
            vecLegacyTableCleaned = true
            do {
                let legacyName = vecTableBaseName
                let sql = "SELECT name FROM sqlite_master WHERE type='table' AND name=? LIMIT 1"
                let exists = (try? db.scalar(sql, legacyName) as? String) != nil
                guard exists else { return }
                try db.run("DROP TABLE IF EXISTS \(legacyName)")
                try db.run("DROP TRIGGER IF EXISTS \(legacyName)_ad")
                log.info("Dropped legacy vec table \(legacyName)")
            } catch {
                log.debug("Failed to clean legacy vec table: \(error.localizedDescription)")
            }
        }
    }

    func dropVecTables() {
        syncOnDBQueue {
            guard let db = db else { return }
            let tables = listVecTables()
            for name in tables {
                do {
                    if let dimension = vecDimension(from: name) {
                        var triggerNames = [vecTriggerName(for: name)]
                        if name == vecDefaultTableName(for: dimension) {
                            triggerNames.append(vecLegacyTriggerName(for: dimension))
                        }
                        for triggerName in Set(triggerNames) {
                            try db.run("DROP TRIGGER IF EXISTS \(triggerName)")
                        }
                    }
                    try db.run("DROP TABLE IF EXISTS \(name)")
                } catch {
                    log.debug("Failed to drop vec table \(name): \(error.localizedDescription)")
                }
            }
            resetVecRuntimeState()
        }
    }

    nonisolated func resetVecRuntimeState() {
        vecReadyDimensions.removeAll()
        vecBrokenDimensions.removeAll()
        vecBrokenDimensionLogged.removeAll()
        vecRecoveryInProgressDimensions.removeAll()
        vecCleanupDeferredTables.removeAll()
        vecRecoverySequence = 0
        vecActiveTableNames.removeAll()
        persistVecActiveTables()
    }

    private func vecDimension(from tableName: String) -> Int? {
        let defaultPrefix = "\(vecTableBaseName)_"
        if tableName.hasPrefix(defaultPrefix),
           let value = Int(tableName.dropFirst(defaultPrefix.count)) {
            return value
        }

        let recoveryPrefix = "\(vecTableBaseName)_recovery_"
        guard tableName.hasPrefix(recoveryPrefix) else { return nil }
        let suffix = tableName.dropFirst(recoveryPrefix.count)
        guard let dimensionPart = suffix.split(separator: "_").first else { return nil }
        return Int(dimensionPart)
    }

    private nonisolated func isVecInternalSQLiteError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let merged = "\(nsError.localizedDescription) \(String(reflecting: error))".lowercased()
        return merged.contains("sqlite-vec") ||
               merged.contains("vec0") ||
               merged.contains("rowids get chunk position") ||
               merged.contains("could not fetch vector data") ||
               merged.contains("opening blob failed") ||
               merged.contains("vector blob")
    }

    private nonisolated func isVecDimensionUsable(_ dimension: Int) -> Bool {
        guard dimension > 0 else { return false }
        guard !vecBrokenDimensions.contains(dimension) else {
            if vecBrokenDimensionLogged.insert(dimension).inserted {
                log.warn("Vec dimension \(dimension) temporarily disabled; vec index/search will use fallback until background recovery completes")
            }
            return false
        }
        return true
    }

    private nonisolated func scheduleVecRecoveryBackfill(dimension: Int, db: Connection, reason: String) {
        guard dimension > 0 else { return }
        guard !vecRecoveryInProgressDimensions.contains(dimension) else { return }

        let recoveryTableName = vecRecoveryTableName(for: dimension)
        let createSQL = """
            CREATE VIRTUAL TABLE IF NOT EXISTS \(recoveryTableName) USING vec0(
                embedding float[\(dimension)]
            )
        """

        do {
            try db.run(createSQL)
            vecRecoveryInProgressDimensions.insert(dimension)
            vecReadyDimensions.remove(dimension)
            vecMissingDimensionLogged.remove(dimension)
            vecBrokenDimensions.insert(dimension)
            vecBrokenDimensionLogged.remove(dimension)
            log.warn("Vec recovery started for dim=\(dimension), table=\(recoveryTableName), reason=\(reason)")
            Task(priority: .background) { [weak self] in
                await self?.performVecRecoveryBackfill(
                    dimension: dimension,
                    recoveryTableName: recoveryTableName,
                    reason: reason
                )
            }
        } catch {
            vecBrokenDimensions.insert(dimension)
            log.error("Failed to create vec recovery table \(recoveryTableName): \(error.localizedDescription)")
            log.debug("Vec recovery create detail (\(recoveryTableName)): \(String(reflecting: error))")
        }
    }

    private func performVecRecoveryBackfill(dimension: Int, recoveryTableName: String, reason: String) async {
        let indexed: Int? = await withDBAsyncBackground {
            guard self.vecIndexEnabled, !DeckUserDefaults.securityModeEnabled else { return nil }
            guard let db = self.db else { return nil }
            guard self.vecRecoveryInProgressDimensions.contains(dimension) else { return nil }
            guard self.vecTableExists(recoveryTableName, db: db) else { return nil }

            let rowBytes = dimension * MemoryLayout<Float>.size
            let selectSQL = """
                SELECT id, embedding
                FROM ClipboardHistory_embedding
                WHERE length(embedding) = ?
                ORDER BY id DESC
            """

            let selectStmt = try db.prepare(selectSQL).bind(rowBytes)
            let indexed = try self.backfillVecRecoveryRows(
                selectStmt: selectStmt,
                dimension: dimension,
                recoveryTableName: recoveryTableName,
                db: db
            )

            let triggerName = self.vecTriggerName(for: recoveryTableName, dimension: dimension)
            try db.run("""
                CREATE TRIGGER IF NOT EXISTS \(triggerName)
                AFTER DELETE ON ClipboardHistory_embedding BEGIN
                    DELETE FROM \(recoveryTableName) WHERE rowid = old.id;
                END
            """)

            self.setVecActiveTableName(dimension: dimension, tableName: recoveryTableName)
            self.vecReadyDimensions.insert(dimension)
            self.vecBrokenDimensions.remove(dimension)
            self.vecBrokenDimensionLogged.remove(dimension)
            self.vecMissingDimensionLogged.remove(dimension)
            self.vecRecoveryInProgressDimensions.remove(dimension)
            self.cleanupObsoleteVecTables(dimension: dimension, activeTableName: recoveryTableName, db: db)
            return indexed
        } ?? nil

        if let indexed {
            await log.warn("Vec recovery completed for dim=\(dimension), table=\(recoveryTableName), indexed=\(indexed), reason=\(reason)")
        } else {
            syncOnDBQueue {
                vecRecoveryInProgressDimensions.remove(dimension)
                vecReadyDimensions.remove(dimension)
                vecBrokenDimensions.insert(dimension)
            }
            await log.error("Vec recovery failed for dim=\(dimension), table=\(recoveryTableName)")
        }
    }

    private nonisolated func backfillVecRecoveryRows(
        selectStmt: Statement,
        dimension: Int,
        recoveryTableName: String,
        db: Connection
    ) throws -> Int {
        var indexed = 0
        try db.transaction {
            while let row = try selectStmt.failableNext() {
                guard let id = bindingToInt64(row[0]),
                      let rawData = bindingToData(row[1]) else {
                    continue
                }
                guard let vector = decodeEmbedding(rawData), vector.count == dimension else {
                    continue
                }
                let normalized = normalizeVector(vector)
                guard !normalized.isEmpty else { continue }
                let payload = vectorToFloat32Blob(normalized)
                try db.run(
                    "INSERT OR REPLACE INTO \(recoveryTableName)(rowid, embedding) VALUES (?, ?)",
                    id,
                    payload
                )
                indexed += 1
            }
        }
        return indexed
    }

    @discardableResult
    private nonisolated func rebuildVecTable(dimension: Int, db: Connection, reason: String) -> Bool {
        guard dimension > 0 else { return false }
        scheduleVecRecoveryBackfill(dimension: dimension, db: db, reason: reason)
        // Recovery is asynchronous; caller should not retry vec write in current call.
        return false
    }

    private nonisolated func ensureVecTable(dimension: Int) {
        syncOnDBQueue {
            guard vecIndexEnabled, dimension > 0 else { return }
            guard isVecDimensionUsable(dimension) else { return }
            guard let db = db else { return }
            if vecReadyDimensions.contains(dimension) { return }
            let tableName = resolveVecActiveTableName(dimension: dimension, db: db)
            let triggerName = vecTriggerName(for: tableName, dimension: dimension)
            do {
                let sql = """
                    CREATE VIRTUAL TABLE IF NOT EXISTS \(tableName) USING vec0(
                        embedding float[\(dimension)]
                    )
                """
                try db.run(sql)
                try db.run("""
                    CREATE TRIGGER IF NOT EXISTS \(triggerName)
                    AFTER DELETE ON ClipboardHistory_embedding BEGIN
                        DELETE FROM \(tableName) WHERE rowid = old.id;
                    END
                """)
                setVecActiveTableName(dimension: dimension, tableName: tableName)
                vecReadyDimensions.insert(dimension)
            } catch {
                log.debug("Failed to create vec table: \(error.localizedDescription)")
                if isVecInternalSQLiteError(error) {
                    scheduleVecRecoveryBackfill(dimension: dimension, db: db, reason: "ensure vec table internal error")
                }
            }
        }
    }

    /// Returns true only when embeddings exist and all vec tables are empty.
    private func shouldScheduleVecIndexBackfill() -> Bool {
        return syncOnDBQueue {
            guard vecIndexEnabled, !DeckUserDefaults.securityModeEnabled else { return false }
            guard let db = db else { return false }

            guard (try? db.scalar("SELECT 1 FROM ClipboardHistory_embedding WHERE text_hash NOT LIKE 'skip:%' LIMIT 1")) != nil else {
                return false
            }

            let tables = listVecTables()
            for name in tables {
                do {
                    if (try db.scalar("SELECT rowid FROM \(name) LIMIT 1")) != nil {
                        return false
                    }
                } catch {
                    continue
                }
            }

            return true
        }
    }

    func scheduleVecIndexBackfillIfNeeded() {
        guard shouldScheduleVecIndexBackfill() else {
            log.debug("Vec index backfill not needed; skip scheduling")
            return
        }
        let shouldStart = vecBackfillStateQueue.sync {
            if vecBackfillInProgress {
                return false
            }
            vecBackfillInProgress = true
            return true
        }
        guard shouldStart else {
            log.debug("Vec index backfill already in progress; skip scheduling")
            return
        }
        log.info("Vec index backfill started")
        Task(priority: .background) { [weak self] in
            defer {
                self?.vecBackfillStateQueue.sync {
                    self?.vecBackfillInProgress = false
                }
            }
            await self?.backfillVecIndexIfNeeded()
        }
    }

    private func backfillVecIndexIfNeeded() async {
        guard shouldScheduleVecIndexBackfill() else { return }

        let batchSize = 100
        let maxItems = DeckUserDefaults.securityModeEnabled ? 300 : 1000
        var attempted = 0
        var indexed = 0
        var lastSeenID = Int64.max
        var dimensionCounts: [Int: Int] = [:]
        while attempted < maxItems {
            guard !Task.isCancelled else { break }

            let rows: [(id: Int64, data: Data)] = syncOnDBBackgroundQueue {
                guard let db = db else { return [] }
                do {
                    let sql = """
                        SELECT e.id, e.embedding
                        FROM ClipboardHistory_embedding e
                        WHERE e.id < ?
                          AND e.text_hash NOT LIKE 'skip:%'
                        ORDER BY e.id DESC
                        LIMIT ?
                    """
                    let stmt = try db.prepare(sql).bind(lastSeenID, batchSize)
                    var result: [(Int64, Data)] = []
                    while let row = try stmt.failableNext() {
                        let idValue = row[0]
                        let dataValue = row[1]
                        let id: Int64
                        if let id64 = idValue as? Int64 {
                            id = id64
                        } else if let idInt = idValue as? Int {
                            id = Int64(idInt)
                        } else {
                            continue
                        }
                        guard let data = bindingToData(dataValue) else { continue }
                        result.append((id, data))
                    }
                    return result
                } catch {
                    return []
                }
            }

            guard !rows.isEmpty else { break }
            lastSeenID = rows.last?.id ?? lastSeenID

            for row in rows {
                guard !Task.isCancelled else { break }
                let raw = DeckUserDefaults.securityModeEnabled ? decryptData(row.data) : row.data
                guard let vector = decodeEmbedding(raw) else { continue }
                dimensionCounts[vector.count, default: 0] += 1
                if updateVecIndex(id: row.id, vector: vector) {
                    indexed += 1
                }
                attempted += 1
                if attempted >= maxItems { break }
            }

            await Task.yield()
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        if attempted > 0 {
            let dimensionSummary = dimensionCounts
                .sorted(by: { $0.key < $1.key })
                .map { "\($0.key):\($0.value)" }
                .joined(separator: ", ")
            await log.info("Vec index backfill completed: attempted=\(attempted), indexed=\(indexed) (dims: [\(dimensionSummary)])")
        } else {
            await log.debug("Vec index backfill completed: attempted=0, indexed=0")
        }
    }

    // MARK: - Semantic Embedding Helpers

    func semanticTextHash(_ text: String) -> String {
        SemanticSearchService.semanticTextHash(text)
    }

    private nonisolated func bindingToData(_ binding: Binding?) -> Data? {
        if let blob = binding as? Blob {
            return Data(blob.bytes)
        }
        return nil
    }

    nonisolated func bindingToInt64(_ binding: Binding?) -> Int64? {
        if let value = binding as? Int64 {
            return value
        }
        if let value = binding as? Int {
            return Int64(value)
        }
        if let value = binding as? NSNumber {
            return value.int64Value
        }
        return nil
    }

    private nonisolated func bindingToDouble(_ binding: Binding?) -> Double? {
        if let value = binding as? Double {
            return value
        }
        if let value = binding as? Int64 {
            return Double(value)
        }
        if let value = binding as? Int {
            return Double(value)
        }
        if let value = binding as? NSNumber {
            return value.doubleValue
        }
        return nil
    }

    private nonisolated func encodeEmbedding(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private nonisolated func decodeEmbedding(_ data: Data) -> [Float]? {
        guard data.count % MemoryLayout<Float>.size == 0 else { return nil }
        return data.withUnsafeBytes { rawBuffer in
            let buffer = rawBuffer.bindMemory(to: Float.self)
            return Array(buffer)
        }
    }

    private nonisolated func normalizeVector(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return vector }
        var sumSquares: Float = 0
        vDSP_svesq(vector, 1, &sumSquares, vDSP_Length(vector.count))
        let norm = sqrt(sumSquares)
        guard norm > 0 else { return vector }
        var normalized = vector
        var scale = Float(1.0) / norm
        vDSP_vsmul(normalized, 1, &scale, &normalized, 1, vDSP_Length(normalized.count))
        return normalized
    }

    private nonisolated func vectorToFloat32Blob(_ vector: [Float]) -> SQLite.Blob {
        SQLite.Blob(bytes: Float32LittleEndian.bytes(vector))
    }

    @discardableResult
    private nonisolated func updateVecIndex(id: Int64, vector: [Float], isCurrent: @Sendable () -> Bool = { true }) -> Bool {
        guard isCurrent(), !vector.isEmpty else { return false }
        let canIndex = syncOnDBQueue { vecIndexEnabled } && !DeckUserDefaults.securityModeEnabled
        guard canIndex else { return false }

        let normalized = normalizeVector(vector)
        guard !normalized.isEmpty else { return false }
        let dimension = normalized.count

        // Broken dimension should short-circuit early (avoid withDB and failure logs in hot path).
        let dimensionUsable = syncOnDBQueue { self.isVecDimensionUsable(dimension) }
        guard dimensionUsable else { return false }

        // sqlite-vec accepts raw float32 BLOBs; avoid hot-path JSON formatting/parsing.
        let payload = vectorToFloat32Blob(normalized)

        let outcome = withDB { () -> (succeeded: Bool, shouldLogFailure: Bool) in
            guard isCurrent(), vecIndexEnabled, !DeckUserDefaults.securityModeEnabled else { return (false, false) }
            guard let db = self.db else { return (false, false) }
            guard self.isVecDimensionUsable(dimension) else { return (false, false) }
            ensureVecTable(dimension: dimension)
            guard vecReadyDimensions.contains(dimension) else {
                if vecMissingDimensionLogged.insert(dimension).inserted {
                    log.debug("Vec table not ready for dimension \(dimension); skipping updates")
                }
                let shouldLogFailure = !self.vecBrokenDimensions.contains(dimension)
                return (false, shouldLogFailure)
            }

            var tableName = self.resolveVecActiveTableName(dimension: dimension, db: db)
            let upsertRow = { (targetTableName: String) in
                try db.run(
                    "INSERT OR REPLACE INTO \(targetTableName)(rowid, embedding) VALUES (?, ?)",
                    id,
                    payload
                )
            }
            do {
                _ = try upsertRow(tableName)
            } catch {
                let resolvedTableName = self.resolveVecActiveTableName(dimension: dimension, db: db)
                if resolvedTableName != tableName {
                    do {
                        _ = try upsertRow(resolvedTableName)
                        return (true, false)
                    } catch {
                        tableName = resolvedTableName
                    }
                }
                if self.isVecInternalSQLiteError(error) {
                    let rebuilt = self.rebuildVecTable(dimension: dimension, db: db, reason: "vec upsert internal error")
                    guard rebuilt else { return (false, false) }
                    do {
                        _ = try upsertRow(tableName)
                        return (true, false)
                    } catch {
                        log.debug("Vec upsert still failed after rebuild: \(error.localizedDescription)")
                        let shouldLogFailure = !self.vecBrokenDimensions.contains(dimension)
                        return (false, shouldLogFailure)
                    }
                }
                do {
                    try db.run("DELETE FROM \(tableName) WHERE rowid = ?", id)
                    try db.run(
                        "INSERT INTO \(tableName)(rowid, embedding) VALUES (?, ?)",
                        id,
                        payload
                    )
                } catch {
                    log.debug("Vec upsert failed on table \(tableName): \(error.localizedDescription)")
                    let shouldLogFailure = !self.vecBrokenDimensions.contains(dimension)
                    return (false, shouldLogFailure)
                }
            }
            return (true, false)
        }

        let succeeded = (outcome?.succeeded == true)
        if !succeeded {
            let shouldLog = outcome?.shouldLogFailure ?? false
            if shouldLog {
                log.debug("Vec index update failed for id=\(id), dim=\(dimension)")
            }
        }
        return succeeded
    }

    nonisolated func storeSemanticEmbedding(
        id: Int64, textHash: String, vector: [Float], isCurrent: @Sendable () -> Bool = { true }
    ) {
        guard isCurrent() else { return }
        let encoded = encodeEmbedding(vector)
        let storedData: Data
        if DeckUserDefaults.securityModeEnabled {
            guard let encrypted = SecurityService.backgroundEncryptSilently(encoded) else {
                log.error("Security mode enabled but semantic embedding encryption failed; rejecting plaintext write")
                notifyEncryptionFailureIfNeeded()
                return
            }
            storedData = encrypted
        } else {
            storedData = encoded
        }

        let stored = withDB {
            guard isCurrent(), let db = self.db else { return false }
            let tab = Table("ClipboardHistory_embedding")
            let insert = tab.insert(or: .replace,
                                    EmbeddingCol.id <- id,
                                    EmbeddingCol.textHash <- textHash,
                                    EmbeddingCol.embedding <- storedData)
            try db.run(insert)
            return true
        } ?? false

        if stored { updateVecIndex(id: id, vector: vector, isCurrent: isCurrent) }
    }

    nonisolated func storeSemanticEmbeddingSkipMarker(id: Int64, normalizedText: String, reason: String) {
        let textHash = "skip:\(reason):\(SemanticSearchService.semanticTextHash(normalizedText: normalizedText))"
        let storedData: Data
        if DeckUserDefaults.securityModeEnabled {
            guard let encrypted = SecurityService.backgroundEncryptSilently(Data()) else {
                log.error("Security mode enabled but semantic embedding skip marker encryption failed; rejecting plaintext write")
                notifyEncryptionFailureIfNeeded()
                return
            }
            storedData = encrypted
        } else {
            storedData = Data()
        }

        withDB {
            guard let db = self.db else { return }
            let tab = Table("ClipboardHistory_embedding")
            let insert = tab.insert(or: .replace,
                                    EmbeddingCol.id <- id,
                                    EmbeddingCol.textHash <- textHash,
                                    EmbeddingCol.embedding <- storedData)
            try db.run(insert)
        }
    }

    nonisolated func resumeDeferredSemanticEmbeddings() {
        embeddingQueue.async { [weak self] in
            self?.scheduleSemanticEmbeddingBackfillIfNeeded()
        }
    }

    nonisolated func scheduleSemanticEmbeddingUpdate(id: Int64, searchText: String) {
        if SemanticSearchService.shared.defersItemEmbedding {
            // The backfill embeds every row without an embedding when the panel opens.
            // Remove a stale vector so an edited item is re-embedded too.
            embeddingQueue.async { [weak self] in
                self?.withDB {
                    guard let db = self?.db else { return }
                    try db.run("DELETE FROM ClipboardHistory_embedding WHERE id = ?", id)
                }
            }
            return
        }
        embeddingQueue.async { [weak self] in
            guard let self else { return }
            let normalized = SemanticSearchService.normalizedSemanticText(searchText)
            guard !normalized.isEmpty else { return }
            let textHash = SemanticSearchService.semanticTextHash(normalizedText: normalized)
            guard let vector = SemanticSearchService.shared.vector(for: normalized, cacheKey: "i:\(id)-\(textHash)") else {
                return
            }
            self.storeSemanticEmbedding(id: id, textHash: textHash, vector: vector)
        }
    }

    nonisolated func scheduleSemanticEmbeddingStore(
        id: Int64, textHash: String, vector: [Float], isCurrent: @escaping @Sendable () -> Bool
    ) {
        embeddingQueue.async { [weak self] in
            self?.storeSemanticEmbedding(id: id, textHash: textHash, vector: vector, isCurrent: isCurrent)
        }
    }

    @concurrent
    nonisolated func fetchSemanticEmbeddings(
        expectedHashes: [Int64: String], securityMode: Bool, isCurrent: @escaping @Sendable () -> Bool,
        loadKey: @Sendable () async -> SymmetricKey? = SecurityService.loadSearchKey
    ) async -> [Int64: [Float]] {
        guard !expectedHashes.isEmpty, !Task.isCancelled, isCurrent() else { return [:] }
        let raw: [(Int64, Data)] = await withReadDBAsync { db, _ in
            let query = Table("ClipboardHistory_embedding").select(EmbeddingCol.id, EmbeddingCol.textHash, EmbeddingCol.embedding)
            var matches: [(Int64, Data)] = []
            matches.reserveCapacity(expectedHashes.count)
            for ids in Array(expectedHashes.keys).chunked(into: 900) {
                guard isCurrent() else { return [] }
                let rows = try db.prepareRowIterator(query.filter(ids.contains(EmbeddingCol.id)))
                while let row = try rows.failableNext() {
                    let id = try row.get(EmbeddingCol.id)
                    if try expectedHashes[id] == row.get(EmbeddingCol.textHash) {
                        matches.append((id, try row.get(EmbeddingCol.embedding)))
                    }
                }
            }
            return matches
        } ?? []
        guard !raw.isEmpty, !Task.isCancelled, isCurrent() else { return [:] }
        let key = securityMode ? await loadKey() : nil
        var result: [Int64: [Float]] = [:]
        result.reserveCapacity(raw.count)
        for (id, data) in raw {
            guard !Task.isCancelled, isCurrent() else { return [:] }
            let decoded = key.flatMap { SecurityService.decryptWithKeySilently(data, using: $0) } ?? data
            result[id] = decodeEmbedding(decoded)
        }
        return result
    }

    nonisolated var vecSearchAllowed: Bool {
        !DeckUserDefaults.securityModeEnabled && dbPathLock.withLock { !vecReadsSuspendedForEncryption }
    }

    var isVecSearchAvailable: Bool {
        vecSearchAllowed && syncOnDBQueue { vecIndexEnabled }
    }

    // Queue work and the nested DB-state lock closures must be formed outside
    // MainActor isolation before Dispatch runs them on SQLite's lanes.
    @concurrent
    nonisolated func searchVecCandidates(
        queryVector: [Float],
        limit: Int,
        typeFilter: [String]? = nil,
        tagId: Int? = nil
    ) async -> [(id: Int64, distance: Double)] {
        guard !Task.isCancelled, !queryVector.isEmpty, vecSearchAllowed else { return [] }

        let normalized = normalizeVector(queryVector)
        let dimension = normalized.count
        var filters: [String] = []
        var bindings: [Binding?] = [vectorToFloat32Blob(normalized)]
        if let types = typeFilter, !types.isEmpty {
            let placeholders = Array(repeating: "?", count: types.count).joined(separator: ",")
            filters.append("item_type IN (\(placeholders))")
            for type in types { bindings.append(type) }
        }
        if let tagId, tagId != -1 {
            filters.append("tag_id = ?")
            bindings.append(tagId)
        }
        bindings.append(limit)
        // Restrict vec0's input before it selects neighbors. Filtering hydrated rows
        // would miss valid matches below the global top K.
        let filterSQL = filters.isEmpty ? "" :
            "AND rowid IN (SELECT id FROM ClipboardHistory WHERE \(filters.joined(separator: " AND ")))"

        // GCD closures are outside the submitting Swift task. Share the flag so
        // an obsolete queued search can return before touching either connection.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let results: [(id: Int64, distance: Double)] = await withTaskCancellationHandler {
            let target = try? await asyncOnDBQueue { () -> (name: String, generation: UUID?)? in
                guard !cancelled.withLock({ $0 }), let db = self.db,
                      let name = self.prepareVecTableForSearch(dimension: dimension, db: db) else { return nil }
                return (name, self.dbPathLock.withLock { self.snapshotSearchGeneration })
            }
            guard let target, !cancelled.withLock({ $0 }) else { return [] }

            if let generation = target.generation {
                let readerResult = try? await asyncOnDBReadQueue(vectorSearch: true) { () throws -> [(id: Int64, distance: Double)]? in
                    guard !cancelled.withLock({ $0 }), self.vecSearchAllowed,
                          let db = try self.openVectorReader(for: generation),
                          !cancelled.withLock({ $0 }) else { return nil }
                    do {
                        return try self.fetchVecCandidates(db: db, name: target.name, filterSQL: filterSQL, bindings: bindings)
                    } catch {
                        self.vectorReader = nil
                        throw error
                    }
                }
                if let readerResult {
                    guard dbPathLock.withLock({ snapshotSearchGeneration }) == generation else { return [] }
                    syncOnErrorStateQueue { consecutiveErrorCount = 0 }
                    return readerResult
                }
            }

            guard !cancelled.withLock({ $0 }) else { return [] }
            // A schema change or unavailable reader falls back to the current
            // writer table. Only the writer can schedule corruption recovery.
            let writerResult = await withDBAsync { () throws -> [(id: Int64, distance: Double)] in
                guard !cancelled.withLock({ $0 }),
                      self.dbPathLock.withLock({ self.snapshotSearchGeneration }) == target.generation,
                      let db = self.db,
                      let name = self.prepareVecTableForSearch(dimension: dimension, db: db) else { return [] }
                do {
                    return try self.fetchVecCandidates(db: db, name: name, filterSQL: filterSQL, bindings: bindings)
                } catch {
                    guard !cancelled.withLock({ $0 }) else { return [] }
                    if self.isVecInternalSQLiteError(error) {
                        self.rebuildVecTable(dimension: dimension, db: db, reason: "vec search internal error")
                        return []
                    }
                    throw error
                }
            }
            guard dbPathLock.withLock({ snapshotSearchGeneration }) == target.generation else { return [] }
            return writerResult ?? []
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled || !vecSearchAllowed ? [] : results
    }

    private nonisolated func openVectorReader(for generation: UUID) throws -> Connection? {
        guard let path = dbPathLock.withLock({ snapshotSearchGeneration == generation ? currentDBPath : nil }),
              isDatabaseFileValid() else { return nil }
        if let vectorReader, vectorReader.generation == generation { return vectorReader.connection }
        vectorReader = nil
        let connection = try Connection(path, readonly: true)
        configureSQLiteConnection(connection, role: "vector reader", readOnly: true)
        guard registerStaticVec(on: connection, role: "vector reader") else { return nil }
        vectorReader = (generation, connection)
        return connection
    }

    nonisolated func releaseVectorReader() async {
        try? await asyncOnDBReadQueue(vectorSearch: true) {
            self.vectorReader = nil
        }
    }

    private nonisolated func prepareVecTableForSearch(dimension: Int, db: Connection) -> String? {
        guard vecIndexEnabled, vecSearchAllowed, isVecDimensionUsable(dimension) else {
            return nil
        }
        ensureVecTable(dimension: dimension)
        guard vecReadyDimensions.contains(dimension) else {
            if vecMissingDimensionLogged.insert(dimension).inserted {
                log.debug("Vec table not ready for dimension \(dimension); search fallback")
            }
            return nil
        }
        return resolveVecActiveTableName(dimension: dimension, db: db)
    }

    private nonisolated func fetchVecCandidates(
        db: Connection,
        name: String,
        filterSQL: String,
        bindings: [Binding?]
    ) throws -> [(id: Int64, distance: Double)] {
        let sql = """
            SELECT rowid, distance FROM \(name)
            WHERE embedding MATCH ? \(filterSQL)
            ORDER BY distance
            LIMIT ?
        """
        let stmt = try db.prepare(sql).bind(bindings)
        var rows: [(id: Int64, distance: Double)] = []
        while let row = try stmt.failableNext() {
            if let id = bindingToInt64(row[0]), let distance = bindingToDouble(row[1]) {
                rows.append((id: id, distance: distance))
            }
        }
        return rows
    }
}
