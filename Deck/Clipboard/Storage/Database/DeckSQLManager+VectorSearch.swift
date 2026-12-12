// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import os.lock

extension DeckSQLManager {
    nonisolated var vecSearchAllowed: Bool {
        !DeckUserDefaults.securityModeEnabled && dbPathLock.withLock { !vecReadsSuspendedForEncryption }
    }

    var isVecSearchAvailable: Bool {
        vecSearchAllowed && searchTopologyLock.withLock { $0.dbOpen && $0.vecIndexEnabled }
    }

    // Queue work and the nested DB-state lock closures must be formed outside
    // MainActor isolation before Dispatch runs them on SQLite's lanes.
    @concurrent
    nonisolated func searchVecCandidates(
        queryVector: [Float],
        limit: Int,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        extraFilter: SQLFilterClause? = nil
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
        if let extraFilter, !extraFilter.isEmpty {
            filters.append(contentsOf: extraFilter.predicates)
            bindings.append(contentsOf: extraFilter.sqliteBindings)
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
            // Fast path: when this dimension's vec0 table is already initialized and healthy,
            // resolve its active table name and generation directly from lock-protected state
            // without queuing behind the SQLite writer or scanning sqlite_master.
            let fastTarget: (name: String, generation: UUID?)? = {
                guard !cancelled.withLock({ $0 }) else { return nil }
                let generation = self.dbPathLock.withLock { self.snapshotSearchGeneration }
                guard let generation else { return nil }
                return self.searchTopologyLock.withLock { state in
                    guard state.dbOpen,
                          state.vecIndexEnabled,
                          state.vecReadyDimensions.contains(dimension),
                          !state.vecBrokenDimensions.contains(dimension) else { return nil }
                    let name = state.vecActiveTableNames[dimension] ?? self.vecDefaultTableName(for: dimension)
                    return (name, generation)
                }
            }()

            let target: (name: String, generation: UUID?)?
            if let fastTarget {
                target = fastTarget
            } else {
                target = try? await asyncOnDBQueue { () -> (name: String, generation: UUID?)? in
                    guard !cancelled.withLock({ $0 }), let db = self.db,
                          let name = self.prepareVecTableForSearch(dimension: dimension, db: db) else { return nil }
                    return (name, self.dbPathLock.withLock { self.snapshotSearchGeneration })
                }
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
                    clearConsecutiveErrorCount()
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
        installSearchFunctions(on: connection, role: "vector reader")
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
