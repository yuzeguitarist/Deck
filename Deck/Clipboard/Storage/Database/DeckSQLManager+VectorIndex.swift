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
    nonisolated func dropVectorTriggersIfModuleMissing() {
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
    private nonisolated func resolveSQLiteLoadExtensionAPI() -> (enable: SQLiteEnableLoadExtensionFn, load: SQLiteLoadExtensionFn)? {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let enablePtr = dlsym(handle, "sqlite3_enable_load_extension"),
              let loadPtr = dlsym(handle, "sqlite3_load_extension") else {
            return nil
        }
        let enable = unsafeBitCast(enablePtr, to: SQLiteEnableLoadExtensionFn.self)
        let load = unsafeBitCast(loadPtr, to: SQLiteLoadExtensionFn.self)
        return (enable, load)
    }

    nonisolated func initializeSQLiteVecOnConnection() {
        syncOnDBQueue {
            guard let db = db else { return }
            vecIndexEnabled = registerStaticVec(on: db, role: "writer")
            if vecIndexEnabled {
                log.info("sqlite-vec initialized via sqlite3_vec_init (static)")
                cleanupLegacyVecTableIfNeeded()
            }
            publishSearchTopologySnapshot()
        }
    }

    nonisolated func registerStaticVec(on db: Connection, role: String) -> Bool {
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

    nonisolated func loadSQLiteVecExtensionIfAvailable() {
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
                publishSearchTopologySnapshot()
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

    private nonisolated func vecExtensionCandidateURLs() -> [URL] {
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

    nonisolated func loadPersistedVecActiveTables() {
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

    nonisolated func vecDefaultTableName(for dimension: Int) -> String {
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
            publishSearchTopologySnapshot()
            persistVecActiveTables()
            return
        }
        guard vecActiveTableNames[dimension] != tableName else { return }
        vecActiveTableNames[dimension] = tableName
        publishSearchTopologySnapshot()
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

    private nonisolated func listVecTables() -> [String] {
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

    nonisolated func resolveVecActiveTableName(dimension: Int, db: Connection) -> String {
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

    private nonisolated func cleanupObsoleteVecTables(dimension: Int, activeTableName: String, db: Connection) {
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
    private nonisolated func dropVecTableWithShadowCleanup(_ tableName: String, db: Connection) -> Bool {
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

    private nonisolated func cleanupLegacyVecTableIfNeeded() {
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

    @discardableResult
    nonisolated func dropVecTables() -> Bool {
        syncOnDBQueue {
            guard let db = db else { return false }
            let tables = listVecTables()
            var succeeded = true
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
                    succeeded = false
                    log.error("Failed to drop vec table \(name): \(error.localizedDescription)")
                }
            }
            resetVecRuntimeState()
            return succeeded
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
        publishSearchTopologySnapshot()
        persistVecActiveTables()
    }

    private nonisolated func vecDimension(from tableName: String) -> Int? {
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

    nonisolated func isVecInternalSQLiteError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let merged = "\(nsError.localizedDescription) \(String(reflecting: error))".lowercased()
        return merged.contains("sqlite-vec") ||
               merged.contains("vec0") ||
               merged.contains("rowids get chunk position") ||
               merged.contains("could not fetch vector data") ||
               merged.contains("opening blob failed") ||
               merged.contains("vector blob")
    }

    nonisolated func isVecDimensionUsable(_ dimension: Int) -> Bool {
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
            publishSearchTopologySnapshot()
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
            publishSearchTopologySnapshot()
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
            self.publishSearchTopologySnapshot()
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
                publishSearchTopologySnapshot()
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
    nonisolated func rebuildVecTable(dimension: Int, db: Connection, reason: String) -> Bool {
        guard dimension > 0 else { return false }
        scheduleVecRecoveryBackfill(dimension: dimension, db: db, reason: reason)
        // Recovery is asynchronous; caller should not retry vec write in current call.
        return false
    }

    nonisolated func ensureVecTable(dimension: Int) {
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
                publishSearchTopologySnapshot()
            } catch {
                log.debug("Failed to create vec table: \(error.localizedDescription)")
                if isVecInternalSQLiteError(error) {
                    scheduleVecRecoveryBackfill(dimension: dimension, db: db, reason: "ensure vec table internal error")
                }
            }
        }
    }

    /// Returns true only when embeddings exist and all vec tables are empty.
    private nonisolated func shouldScheduleVecIndexBackfill() -> Bool {
        return syncOnDBQueue {
            guard vecIndexEnabled, !DeckUserDefaults.securityModeEnabled else { return false }
            guard let db = db else { return false }

            guard (try? db.scalar("SELECT 1 FROM ClipboardHistory_embedding WHERE text_hash NOT LIKE 'skip:%' AND text_hash NOT LIKE 'enc:%' LIMIT 1")) != nil else {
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

    nonisolated func scheduleVecIndexBackfillIfNeeded() {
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
                          AND e.text_hash NOT LIKE 'enc:%'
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
}
