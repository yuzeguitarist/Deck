// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock
@preconcurrency import SQLite
import SQLite3
import Accelerate
import CryptoKit

extension DeckSQLManager {
    nonisolated func backfillSemanticEmbeddingsIfNeeded(targetVersion: Int32) {
        // Schema/table creation is complete before this point; semantic embedding
        // population is resumable maintenance and must not gate user_version.
        // Otherwise an empty history (or an interrupted bounded chunk) repeats the
        // migration/backup path on every launch.
        setSchemaVersion(targetVersion)
        log.info("Database schema updated to version \(targetVersion)")
        scheduleSemanticEmbeddingBackfillIfNeeded()
    }

    /// Pauses or unpauses background semantic embedding backfill.
    /// While the panel is presenting or active, backfill yields immediately so multi-thread
    /// `NLEmbedding` (`libBNNS`) work never contends with foreground UI or idle-panel checks.
    /// After the panel closes, any deferred work resumes gently once the app has rested.
    nonisolated func setEmbeddingBackfillPaused(_ paused: Bool) {
        let action: (cancelTask: Task<Void, Never>?, scheduleResume: Bool) =
            embeddingBackfillPauseLock.withLock { state in
                state.paused = paused
                if paused {
                    let existing = state.resumeTask
                    state.resumeTask = nil
                    return (existing, false)
                }
                guard state.pendingResume else {
                    return (nil, false)
                }
                state.pendingResume = false
                let existing = state.resumeTask
                state.resumeTask = nil
                return (existing, true)
            }
        action.cancelTask?.cancel()
        if action.scheduleResume {
            let resumeTask = Task(priority: .background) { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self, !self.isEmbeddingBackfillPaused else { return }
                self.scheduleSemanticEmbeddingBackfillIfNeeded()
            }
            let replaced = embeddingBackfillPauseLock.withLock { state -> Task<Void, Never>? in
                if state.paused {
                    state.pendingResume = true
                    return resumeTask
                }
                let prev = state.resumeTask
                state.resumeTask = resumeTask
                return prev
            }
            replaced?.cancel()
        }
    }

    private nonisolated func markEmbeddingBackfillPendingIfPaused() -> Bool {
        embeddingBackfillPauseLock.withLock { state in
            guard state.paused else { return false }
            state.pendingResume = true
            return true
        }
    }

    nonisolated func scheduleSemanticEmbeddingBackfillIfNeeded() {
        guard !markEmbeddingBackfillPendingIfPaused() else { return }
        guard shouldScheduleSemanticEmbeddingBackfill(), !encryptionMigrationInProgress else { return }
        guard !markEmbeddingBackfillPendingIfPaused() else { return }
        let generation = currentStorageGeneration
        let startAfterID: Int64? = semanticEmbeddingBackfillStateQueue.sync {
            guard !semanticEmbeddingBackfillInProgress else { return nil }
            semanticEmbeddingBackfillInProgress = true
            if semanticEmbeddingBackfillCursor.storageGeneration != generation {
                semanticEmbeddingBackfillCursor = (generation, 0)
                semanticEmbeddingConsecutiveWriteFailures = 0
            }
            return semanticEmbeddingBackfillCursor.lastSeenID
        }
        guard let startAfterID else { return }
        Task(priority: .background) { [weak self] in
            guard let self else { return }
            let result = await self.performSemanticEmbeddingBackfill(
                startAfterID: startAfterID,
                expectedStorageGeneration: generation
            )

            let pausedAfterRound = self.markEmbeddingBackfillPendingIfPaused()
            let shouldContinue = !Task.isCancelled && !pausedAfterRound && self.shouldScheduleSemanticEmbeddingBackfill()
            let canContinueAfterRound: Bool = self.semanticEmbeddingBackfillStateQueue.sync {
                self.semanticEmbeddingBackfillInProgress = false
                if self.currentStorageGeneration == generation {
                    self.semanticEmbeddingBackfillCursor = (generation, result.reachedEnd ? 0 : result.lastSeenID)
                }
                if pausedAfterRound {
                    return false
                }
                if result.advanced > 0 {
                    self.semanticEmbeddingConsecutiveWriteFailures = 0
                    return true
                }
                if result.writeFailures > 0 {
                    self.semanticEmbeddingConsecutiveWriteFailures += 1
                    return self.semanticEmbeddingConsecutiveWriteFailures <= 3
                }
                self.semanticEmbeddingConsecutiveWriteFailures = 0
                // Advance across unreadable prefixes in later rounds, but stop once the full table was scanned.
                return !result.reachedEnd
            }

            if shouldContinue, canContinueAfterRound {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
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

    nonisolated func performSemanticEmbeddingBackfill(
        startAfterID initialCursor: Int64 = 0,
        expectedStorageGeneration: UInt64? = nil
    ) async -> SemanticEmbeddingBackfillResult {
        let generation = expectedStorageGeneration ?? currentStorageGeneration
        let batchSize = 50
        let maxItems = DeckUserDefaults.securityModeEnabled ? 100 : 200
        var processed = 0
        var advanced = 0
        var retryableFailures = 0
        var writeFailures = 0
        var lastSeenID = initialCursor
        /// Rows that cannot be read are passed over, so that they do not hold up the rows after them.
        var scanned = 0
        let maxScanned = 2_000
        var reachedEnd = false

        while processed < maxItems, scanned < maxScanned {
            guard !Task.isCancelled, !encryptionMigrationInProgress, !isEmbeddingBackfillPaused,
                  currentStorageGeneration == generation else { break }

            let startAfterID = lastSeenID
            let rows: [(id: Int64, searchText: String, isEncrypted: Bool?)] = await withDBAsyncBackground {
                guard !self.encryptionMigrationInProgress,
                      self.currentStorageGeneration == generation,
                      let db = self.db else { return [] }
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

            guard !rows.isEmpty else {
                reachedEnd = true
                break
            }
            scanned += rows.count

            let encrypt = DeckUserDefaults.securityModeEnabled
            var pendingWrites: [(id: Int64, storedTextHash: String, storedData: Data, vector: [Float]?)] = []
            pendingWrites.reserveCapacity(min(rows.count, maxItems - processed))

            var pausedMidBatch = false
            for row in rows {
                guard !Task.isCancelled, !encryptionMigrationInProgress, currentStorageGeneration == generation else { break }
                if isEmbeddingBackfillPaused {
                    pausedMidBatch = true
                    break
                }
                lastSeenID = row.id
                let rawText: String
                switch decryptStringForBackgroundBackfill(row.searchText, isEncrypted: row.isEncrypted) {
                case .text(let text):
                    rawText = text
                case .retry:
                    retryableFailures += 1
                    continue
                }

                let normalized = SemanticSearchService.normalizedSemanticText(rawText)
                if normalized.isEmpty {
                    let plainTextHash = "skip:empty:\(SemanticSearchService.semanticTextHash(normalizedText: normalized))"
                    guard let prepared = prepareBackfillRowWrite(
                        id: row.id,
                        plainTextHash: plainTextHash,
                        rawData: Data(),
                        vector: nil,
                        encrypt: encrypt
                    ) else {
                        processed += 1
                        writeFailures += 1
                        if processed >= maxItems { break }
                        continue
                    }
                    pendingWrites.append(prepared)
                    processed += 1
                    if processed >= maxItems { break }
                    continue
                }

                let textHash = SemanticSearchService.semanticTextHash(normalizedText: normalized)
                guard let vector = SemanticSearchService.shared.vector(for: normalized, cacheKey: "i:\(row.id)-\(textHash)") else {
                    let plainTextHash = "skip:unavailable:\(textHash)"
                    guard let prepared = prepareBackfillRowWrite(
                        id: row.id,
                        plainTextHash: plainTextHash,
                        rawData: Data(),
                        vector: nil,
                        encrypt: encrypt
                    ) else {
                        processed += 1
                        writeFailures += 1
                        if processed >= maxItems { break }
                        continue
                    }
                    pendingWrites.append(prepared)
                    processed += 1
                    if processed >= maxItems { break }
                    continue
                }
                guard let prepared = prepareBackfillRowWrite(
                    id: row.id,
                    plainTextHash: textHash,
                    rawData: encodeEmbedding(vector),
                    vector: vector,
                    encrypt: encrypt
                ) else {
                    processed += 1
                    writeFailures += 1
                    if processed >= maxItems { break }
                    continue
                }
                pendingWrites.append(prepared)
                processed += 1
                if processed >= maxItems { break }
                await Task.yield()
            }

            if !pendingWrites.isEmpty {
                let batchOutcome = commitBackfillBatch(
                    pendingWrites,
                    expectedStorageGeneration: generation
                )
                advanced += batchOutcome.advanced
                writeFailures += batchOutcome.writeFailures
            }

            if pausedMidBatch {
                _ = markEmbeddingBackfillPendingIfPaused()
                break
            }
            if rows.count < batchSize && processed < maxItems {
                reachedEnd = true
                break
            }

            await Task.yield()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        if processed > 0 {
            await log.info("Semantic embedding backfill completed: attempted=\(processed), advanced=\(advanced), retryable=\(retryableFailures), writeFailures=\(writeFailures)")
        }
        return SemanticEmbeddingBackfillResult(
            attempted: processed, advanced: advanced, retryableFailures: retryableFailures,
            writeFailures: writeFailures, lastSeenID: lastSeenID, reachedEnd: reachedEnd
        )
    }

    private nonisolated func prepareBackfillRowWrite(
        id: Int64,
        plainTextHash: String,
        rawData: Data,
        vector: [Float]?,
        encrypt: Bool
    ) -> (id: Int64, storedTextHash: String, storedData: Data, vector: [Float]?)? {
        let storedData: Data
        if encrypt {
            guard let encrypted = SecurityService.backgroundEncryptSilently(rawData) else {
                log.error("Security mode enabled but semantic embedding encryption failed; rejecting plaintext write")
                notifyEncryptionFailureIfNeeded()
                return nil
            }
            storedData = encrypted
        } else {
            storedData = rawData
        }
        guard let storedTextHash = prepareStoredTextHash(plainTextHash, encrypt: encrypt) else {
            log.error("Security mode enabled but semantic text_hash encryption failed; rejecting plaintext write")
            notifyEncryptionFailureIfNeeded()
            return nil
        }
        return (id: id, storedTextHash: storedTextHash, storedData: storedData, vector: vector)
    }

    private nonisolated func commitBackfillBatch(
        _ batch: [(id: Int64, storedTextHash: String, storedData: Data, vector: [Float]?)],
        expectedStorageGeneration generation: UInt64
    ) -> (advanced: Int, writeFailures: Int) {
        guard !batch.isEmpty else { return (0, 0) }
        guard !encryptionMigrationInProgress, currentStorageGeneration == generation else {
            return (0, batch.count)
        }
        var storedVectors: [(id: Int64, vector: [Float])] = []
        storedVectors.reserveCapacity(batch.count)
        let dbOutcome: (advanced: Int, writeFailures: Int)? = withDB {
            guard !self.encryptionMigrationInProgress,
                  self.currentStorageGeneration == generation,
                  let db = self.db else { return (0, batch.count) }
            var batchAdvanced = 0
            var batchFailures = 0
            let tab = Table("ClipboardHistory_embedding")
            try db.transaction {
                for entry in batch {
                    guard (try db.scalar("SELECT 1 FROM ClipboardHistory WHERE id = ?", entry.id)) != nil else {
                        batchFailures += 1
                        continue
                    }
                    let insert = tab.insert(
                        or: .replace,
                        EmbeddingCol.id <- entry.id,
                        EmbeddingCol.textHash <- entry.storedTextHash,
                        EmbeddingCol.embedding <- entry.storedData
                    )
                    try db.run(insert)
                    batchAdvanced += 1
                    if let vector = entry.vector {
                        storedVectors.append((entry.id, vector))
                    }
                }
            }
            return (batchAdvanced, batchFailures)
        }

        guard let dbOutcome else {
            return (0, batch.count)
        }

        if !storedVectors.isEmpty,
           !DeckUserDefaults.securityModeEnabled,
           searchTopologyLock.withLock({ $0.dbOpen && $0.vecIndexEnabled }) {
            var preparedVecRows: [(id: Int64, dimension: Int, payload: SQLite.Blob)] = []
            preparedVecRows.reserveCapacity(storedVectors.count)
            for entry in storedVectors {
                let normalized = normalizeVector(entry.vector)
                guard !normalized.isEmpty else { continue }
                preparedVecRows.append((entry.id, normalized.count, vectorToFloat32Blob(normalized)))
            }
            if !preparedVecRows.isEmpty {
                _ = withDB {
                    guard !self.encryptionMigrationInProgress,
                          self.currentStorageGeneration == generation,
                          self.vecIndexEnabled,
                          !DeckUserDefaults.securityModeEnabled,
                          let db = self.db else { return }
                    // Resolve and create vec tables on `dbQueue` BEFORE entering `db.transaction`,
                    // because SQLite.swift runs transaction closures on the Connection's own serial
                    // queue (where `dbQueueKey` is not set, so `syncOnDBQueue` would deadlock).
                    var tableByDim: [Int: String] = [:]
                    for row in preparedVecRows where tableByDim[row.dimension] == nil {
                        guard self.isVecDimensionUsable(row.dimension) else { continue }
                        self.ensureVecTable(dimension: row.dimension)
                        guard self.vecReadyDimensions.contains(row.dimension) else { continue }
                        tableByDim[row.dimension] = self.resolveVecActiveTableName(dimension: row.dimension, db: db)
                    }
                    guard !tableByDim.isEmpty else { return }
                    var failedDims: Set<Int> = []
                    try db.transaction {
                        for row in preparedVecRows {
                            guard !failedDims.contains(row.dimension),
                                  let tableName = tableByDim[row.dimension] else { continue }
                            do {
                                try db.run(
                                    "INSERT OR REPLACE INTO \(tableName)(rowid, embedding) VALUES (?, ?)",
                                    row.id,
                                    row.payload
                                )
                            } catch {
                                if self.isVecInternalSQLiteError(error) {
                                    failedDims.insert(row.dimension)
                                }
                            }
                        }
                    }
                    for dim in failedDims {
                        _ = self.rebuildVecTable(dimension: dim, db: db, reason: "vec backfill upsert internal error")
                    }
                }
            }
        }

        return dbOutcome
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

    // MARK: - Semantic Embedding Helpers

    nonisolated static let encryptedTextHashPrefix = StorageSecurityHelpers.encryptedTextHashPrefix

    nonisolated static func encodeTextHash(_ textHash: String, using key: SymmetricKey) -> String? {
        StorageSecurityHelpers.encodeTextHash(textHash, using: key)
    }

    nonisolated static func decodeStoredTextHash(_ stored: String, key: SymmetricKey?) -> String? {
        StorageSecurityHelpers.decodeStoredTextHash(stored, key: key)
    }

    private nonisolated func prepareStoredTextHash(_ textHash: String, encrypt: Bool) -> String? {
        guard encrypt else { return textHash }
        guard let encrypted = SecurityService.backgroundEncryptSilently(Data(textHash.utf8)) else {
            return nil
        }
        return Self.encryptedTextHashPrefix + encrypted.base64EncodedString()
    }

    func semanticTextHash(_ text: String) -> String {
        SemanticSearchService.semanticTextHash(text)
    }

    nonisolated func bindingToData(_ binding: Binding?) -> Data? {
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

    nonisolated func bindingToDouble(_ binding: Binding?) -> Double? {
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

    nonisolated func decodeEmbedding(_ data: Data) -> [Float]? {
        guard data.count % MemoryLayout<Float>.size == 0 else { return nil }
        return data.withUnsafeBytes { rawBuffer in
            let buffer = rawBuffer.bindMemory(to: Float.self)
            return Array(buffer)
        }
    }

    nonisolated func normalizeVector(_ vector: [Float]) -> [Float] {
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

    nonisolated func vectorToFloat32Blob(_ vector: [Float]) -> SQLite.Blob {
        SQLite.Blob(bytes: Float32LittleEndian.bytes(vector))
    }

    @discardableResult
    nonisolated func updateVecIndex(id: Int64, vector: [Float], isCurrent: @Sendable () -> Bool = { true }) -> Bool {
        guard isCurrent(), !vector.isEmpty, !DeckUserDefaults.securityModeEnabled else { return false }
        let dimension = vector.count
        let precheck = searchTopologyLock.withLock { state -> (enabled: Bool, broken: Bool) in
            (state.dbOpen && state.vecIndexEnabled, state.vecBrokenDimensions.contains(dimension))
        }
        guard precheck.enabled else { return false }
        if precheck.broken {
            // Preserve one-time broken-dimension warning behavior without hopping to dbQueue on every call.
            _ = syncOnDBQueue { self.isVecDimensionUsable(dimension) }
            return false
        }

        let normalized = normalizeVector(vector)
        guard !normalized.isEmpty else { return false }

        // sqlite-vec accepts raw float32 BLOBs; avoid hot-path JSON formatting/parsing.
        let payload = vectorToFloat32Blob(normalized)

        let outcome = withDB { () -> (succeeded: Bool, shouldLogFailure: Bool) in
            guard isCurrent(), !self.encryptionMigrationInProgress,
                  vecIndexEnabled, !DeckUserDefaults.securityModeEnabled else { return (false, false) }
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

    @discardableResult
    nonisolated func storeSemanticEmbedding(
        id: Int64,
        textHash: String,
        vector: [Float],
        expectedStorageGeneration: UInt64? = nil,
        isCurrent: @Sendable () -> Bool = { true }
    ) -> Bool {
        guard isCurrent(), !encryptionMigrationInProgress else { return false }
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return false }
        let encrypt = DeckUserDefaults.securityModeEnabled
        let encoded = encodeEmbedding(vector)
        let storedData: Data
        if encrypt {
            guard let encrypted = SecurityService.backgroundEncryptSilently(encoded) else {
                log.error("Security mode enabled but semantic embedding encryption failed; rejecting plaintext write")
                notifyEncryptionFailureIfNeeded()
                return false
            }
            storedData = encrypted
        } else {
            storedData = encoded
        }
        guard let storedTextHash = prepareStoredTextHash(textHash, encrypt: encrypt) else {
            log.error("Security mode enabled but semantic text_hash encryption failed; rejecting plaintext write")
            notifyEncryptionFailureIfNeeded()
            return false
        }

        let stored = withDB {
            guard isCurrent(), !self.encryptionMigrationInProgress, let db = self.db else { return false }
            if let expectedStorageGeneration, self.currentStorageGeneration != expectedStorageGeneration { return false }
            // Never resurrect an orphan embedding for a deleted or cleared item (S15).
            guard (try db.scalar("SELECT 1 FROM ClipboardHistory WHERE id = ?", id)) != nil else { return false }
            let tab = Table("ClipboardHistory_embedding")
            let insert = tab.insert(or: .replace,
                                    EmbeddingCol.id <- id,
                                    EmbeddingCol.textHash <- storedTextHash,
                                    EmbeddingCol.embedding <- storedData)
            try db.run(insert)
            return true
        } ?? false

        if stored { updateVecIndex(id: id, vector: vector, isCurrent: isCurrent) }
        return stored
    }

    @discardableResult
    nonisolated func storeSemanticEmbeddingSkipMarker(
        id: Int64,
        normalizedText: String,
        reason: String,
        expectedStorageGeneration: UInt64? = nil
    ) -> Bool {
        guard !encryptionMigrationInProgress else { return false }
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return false }
        let encrypt = DeckUserDefaults.securityModeEnabled
        let plainTextHash = "skip:\(reason):\(SemanticSearchService.semanticTextHash(normalizedText: normalizedText))"
        let storedData: Data
        if encrypt {
            guard let encrypted = SecurityService.backgroundEncryptSilently(Data()) else {
                log.error("Security mode enabled but semantic embedding skip marker encryption failed; rejecting plaintext write")
                notifyEncryptionFailureIfNeeded()
                return false
            }
            storedData = encrypted
        } else {
            storedData = Data()
        }
        guard let storedTextHash = prepareStoredTextHash(plainTextHash, encrypt: encrypt) else {
            log.error("Security mode enabled but semantic skip marker text_hash encryption failed; rejecting plaintext write")
            notifyEncryptionFailureIfNeeded()
            return false
        }

        return withDB {
            guard !self.encryptionMigrationInProgress, let db = self.db else { return false }
            if let expectedStorageGeneration, self.currentStorageGeneration != expectedStorageGeneration { return false }
            guard (try db.scalar("SELECT 1 FROM ClipboardHistory WHERE id = ?", id)) != nil else { return false }
            let tab = Table("ClipboardHistory_embedding")
            let insert = tab.insert(or: .replace,
                                    EmbeddingCol.id <- id,
                                    EmbeddingCol.textHash <- storedTextHash,
                                    EmbeddingCol.embedding <- storedData)
            try db.run(insert)
            return true
        } ?? false
    }

    nonisolated func resumeDeferredSemanticEmbeddings() {
        embeddingQueue.async { [weak self] in
            self?.scheduleSemanticEmbeddingBackfillIfNeeded()
        }
    }

    nonisolated func scheduleSemanticEmbeddingUpdate(id: Int64, searchText: String) {
        let expectedGeneration = currentStorageGeneration
        if SemanticSearchService.shared.defersItemEmbedding {
            // The backfill embeds every row without an embedding when the panel opens.
            // Remove a stale vector so an edited item is re-embedded too.
            embeddingQueue.async { [weak self] in
                self?.withDB {
                    guard let self, self.currentStorageGeneration == expectedGeneration,
                          let db = self.db else { return }
                    try db.run("DELETE FROM ClipboardHistory_embedding WHERE id = ?", id)
                }
            }
            return
        }
        embeddingQueue.async { [weak self] in
            guard let self, self.currentStorageGeneration == expectedGeneration,
                  !self.encryptionMigrationInProgress else { return }
            let normalized = SemanticSearchService.normalizedSemanticText(searchText)
            guard !normalized.isEmpty else { return }
            let textHash = SemanticSearchService.semanticTextHash(normalizedText: normalized)
            guard let vector = SemanticSearchService.shared.vector(for: normalized, cacheKey: "i:\(id)-\(textHash)") else {
                return
            }
            self.storeSemanticEmbedding(
                id: id,
                textHash: textHash,
                vector: vector,
                expectedStorageGeneration: expectedGeneration,
                isCurrent: { self.currentStorageGeneration == expectedGeneration && !self.encryptionMigrationInProgress }
            )
        }
    }

    nonisolated func scheduleSemanticEmbeddingStore(
        id: Int64, textHash: String, vector: [Float], isCurrent: @escaping @Sendable () -> Bool
    ) {
        let expectedGeneration = currentStorageGeneration
        embeddingQueue.async { [weak self] in
            guard let self else { return }
            self.storeSemanticEmbedding(
                id: id,
                textHash: textHash,
                vector: vector,
                expectedStorageGeneration: expectedGeneration,
                isCurrent: { isCurrent() && self.currentStorageGeneration == expectedGeneration && !self.encryptionMigrationInProgress }
            )
        }
    }

    @concurrent
    nonisolated func fetchSemanticEmbeddings(
        expectedHashes: [Int64: String], securityMode: Bool, isCurrent: @escaping @Sendable () -> Bool,
        loadKey: @Sendable () async -> SymmetricKey? = SecurityService.loadSearchKey
    ) async -> [Int64: [Float]] {
        guard !expectedHashes.isEmpty, !Task.isCancelled, isCurrent() else { return [:] }
        let raw: [(Int64, String, Data)] = await withReadDBAsync { db, _ in
            let query = Table("ClipboardHistory_embedding").select(EmbeddingCol.id, EmbeddingCol.textHash, EmbeddingCol.embedding)
            var candidates: [(Int64, String, Data)] = []
            candidates.reserveCapacity(expectedHashes.count)
            for ids in Array(expectedHashes.keys).chunked(into: 900) {
                guard isCurrent() else { return [] }
                let rows = try db.prepareRowIterator(query.filter(ids.contains(EmbeddingCol.id)))
                while let row = try rows.failableNext() {
                    let id = try row.get(EmbeddingCol.id)
                    let storedHash = try row.get(EmbeddingCol.textHash)
                    if !securityMode && expectedHashes[id] != storedHash {
                        continue
                    }
                    candidates.append((id, storedHash, try row.get(EmbeddingCol.embedding)))
                }
            }
            return candidates
        } ?? []
        guard !raw.isEmpty, !Task.isCancelled, isCurrent() else { return [:] }
        let key = securityMode ? await loadKey() : nil
        var result: [Int64: [Float]] = [:]
        result.reserveCapacity(raw.count)
        for (id, storedHash, data) in raw {
            guard !Task.isCancelled, isCurrent() else { return [:] }
            guard let decodedHash = Self.decodeStoredTextHash(storedHash, key: key),
                  expectedHashes[id] == decodedHash else {
                continue
            }
            let decoded = key.flatMap { SecurityService.decryptWithKeySilently(data, using: $0) } ?? data
            result[id] = decodeEmbedding(decoded)
        }
        return result
    }
}
