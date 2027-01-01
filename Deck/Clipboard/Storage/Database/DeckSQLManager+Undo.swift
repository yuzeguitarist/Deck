// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    nonisolated struct PanelDeletion: Sendable {
        let generation: UInt64
        let identities: [Int64: String]
        let paths: [String]
    }

    /// A private SQLite image, never a file. The rows retain their actual column order, including
    /// on upgraded histories, and their original bytes even when encrypted or loaded only as previews.
    nonisolated struct DeletedClips: Sendable {
        let generation: UInt64
        let encrypted: Bool
        let rows: Data
        let blobs: [Int64: BlobStorage.DeletedBlob]
        let tags: [Int: String]
        let states: [DeletionState]
        let bytes: Int
    }

    nonisolated enum PanelDeletionResult: Sendable {
        case deleted(DeletedClips?, DeletionResult)
        case needsPermanentConfirmation
    }

    private nonisolated enum UndoUnavailable: Error {
        case exceedsBudget
        case missingBlob
    }

    /// A nil budget means that the person confirmed deleting without an undo copy.
    nonisolated func deleteFromPanel(_ request: PanelDeletion, budget: Int?) async -> PanelDeletionResult? {
        guard !request.identities.isEmpty else { return nil }
        let tagIdentities = await DeckUserDefaults.tagIdentities
        let result = await withDBAsync { () throws -> PanelDeletionResult? in
            guard let db = self.db, let table = self.table, let directory = Self.databaseStorageDirectory(db),
                  request.generation == self.currentStorageGeneration, !self.encryptionMigrationInProgress else { return nil }
            // Only integer row numbers go into the SQL. A selection of any size takes one transaction.
            let ids = request.identities.keys.map(String.init).joined(separator: ",")
            let condition = "id IN (\(ids))"
            let selected = table.filter(Expression<Bool>(literal: condition))
            var snapshot: DeletedClips?
            var tags: [Int: String] = [:]
            var pending: [Int64: String] = [:]
            var needsConfirmation = false
            if budget != nil { try db.execute("ATTACH DATABASE ':memory:' AS removal") }
            defer { if budget != nil { try? db.execute("DETACH DATABASE removal") } }
            do {
                let deletion = try self.deleteRows(selected, using: db, isUpkeep: false, beforeDeleting: {
                    let rows = try db.prepareRowIterator(selected.select(Col.id, Col.uniqueId, Col.tagId, Col.isTemporary))
                    var states: [DeletionState] = []
                    while let row = try rows.failableNext() {
                        let state = try self.deletionState(row)
                        guard !state.uniqueId.isEmpty, request.identities[state.id] == state.uniqueId else { throw CancellationError() }
                        if try row.get(Col.uniqueId).isEmpty { pending[state.id] = state.uniqueId }
                        tags[state.tagId] = tagIdentities.global(for: state.tagId)
                        states.append(state)
                    }
                    guard states.count == request.identities.count else { throw CancellationError() }
                    guard let budget else { return states.count }
                    // A file path alone cannot bring back a file that Deck is about to remove.
                    let files = try Self.fileClipIDs(selected, using: db)
                    let received = ReceivedFiles(storage: directory.path)
                    let lan = URL(fileURLWithPath: LANReceivedCleanup.receivedRootPath(underStorageDirectory: directory.path))
                        .resolvingSymlinksInPath().standardizedFileURL
                    guard !files.contains(where: { FileManager.default.fileExists(atPath: received.folder(of: $0).path) }),
                          !request.paths.contains(where: { LANReceivedCleanup.artifact($0, under: lan) != nil }) else {
                        needsConfirmation = true
                        throw CancellationError()
                    }
                    do {
                        snapshot = try Self.saveDeletion(in: db, condition: condition, request: request, pending: pending, tags: tags,
                                                         states: states, directory: directory, budget: budget)
                    } catch where error is UndoUnavailable || sqlite3_errcode(db.handle) == SQLITE_FULL {
                        // Even SQLITE_FULL on the in-memory pager may roll the transaction back itself.
                        needsConfirmation = true
                        throw error
                    }
                    return states.count
                })
                self.invalidateSearchCache(ids: Array(request.identities.keys))
                return .deleted(snapshot, deletion)
            } catch where needsConfirmation {
                return .needsPermanentConfirmation
            } catch is CancellationError {
                return nil
            }
        } ?? nil
        return result
    }

    private static nonisolated func saveDeletion(
        in db: Connection, condition: String, request: PanelDeletion, pending: [Int64: String],
        tags: [Int: String], states: [DeletionState], directory: URL, budget: Int
    ) throws -> DeletedClips {
        guard let page = try db.scalar("PRAGMA removal.page_size") as? Int64, page > 0 else { throw CancellationError() }
        guard budget >= page else { throw UndoUnavailable.exceedsBudget }
        // Bound the copy before taking it. This includes the schema, all metadata and the search embedding.
        try db.execute("""
            PRAGMA removal.max_page_count = \(budget / Int(page));
            CREATE TABLE removal.clips AS SELECT * FROM main.ClipboardHistory WHERE \(condition);
            CREATE TABLE removal.embeddings AS SELECT * FROM main.ClipboardHistory_embedding WHERE \(condition);
            """)
        // The visible identity can already be assigned while its background write is still queued.
        for (id, identity) in pending {
            try db.run("UPDATE removal.clips SET unique_id = ? WHERE id = ?", identity, id)
        }
        var size: Int64 = 0
        guard let buffer = sqlite3_serialize(db.handle, "removal", &size, 0) else { throw CancellationError() }
        let rows = Data(bytesNoCopy: buffer, count: Int(size), deallocator: .custom { pointer, _ in sqlite3_free(pointer) })
        guard !rows.isEmpty, rows.count <= budget else { throw UndoUnavailable.exceedsBudget }
        var bytes = rows.count
        var blobs: [Int64: BlobStorage.DeletedBlob] = [:]
        let paths = try db.prepare("SELECT id, blob_path FROM removal.clips WHERE blob_path IS NOT NULL")
        while let row = try paths.failableNext() {
            guard let id = row[0] as? Int64, let path = row[1] as? String, let identity = request.identities[id],
                  let blob = BlobStorage.DeletedBlob(path: path, uniqueId: identity, in: directory, remaining: budget - bytes)
            else { throw UndoUnavailable.missingBlob }
            bytes += blob.data.count
            blobs[id] = blob
        }
        return DeletedClips(generation: request.generation, encrypted: DeckUserDefaults.securityModeEnabled,
                            rows: rows, blobs: blobs, tags: tags, states: states, bytes: bytes)
    }

    /// Live rows win. The insert triggers rebuild full text search and tell sync about the restoration.
    nonisolated func restoreDeletion(_ snapshot: DeletedClips, canRestore: @escaping @Sendable () -> Bool) async -> [Int64]? {
        let storage = BlobStorage.shared
        var lease: BlobStorage.LifecycleLease?
        var reservations: BlobStorage.ImportNameReservations?
        if !snapshot.blobs.isEmpty {
            guard let held = await BlobStorage.acquireExclusiveLease() else { return nil }
            lease = held
            reservations = BlobStorage.importNameReservations(
                for: Set(snapshot.blobs.values.map(\.filename)), in: held.storageDirectory
            )
        }
        defer { withExtendedLifetime(lease) {} }
        let tagIdentities = await DeckUserDefaults.tagIdentities
        return await withDBAsync { [lease, reservations] () throws -> [Int64]? in
            guard let db = self.db, canRestore(), Self.database(db, matches: lease),
                  snapshot.generation == self.currentStorageGeneration, !self.encryptionMigrationInProgress,
                  snapshot.encrypted == DeckUserDefaults.securityModeEnabled else { return nil }
            try db.execute("ATTACH DATABASE ':memory:' AS removal")
            defer { try? db.execute("DETACH DATABASE removal") }
            // SQLite owns this working copy, including on failure. The original remains retryable until commit.
            let size = Int64(snapshot.rows.count)
            guard let copy = sqlite3_malloc64(UInt64(size))?.assumingMemoryBound(to: UInt8.self) else { return nil }
            snapshot.rows.copyBytes(to: copy, count: snapshot.rows.count)
            guard sqlite3_deserialize(db.handle, "removal", copy, size, size,
                                      UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_RESIZEABLE)) == SQLITE_OK else { return nil }
            var created: [URL] = []
            var restored: [Int64] = []
            do {
                try db.transaction(.immediate) {
                    try db.execute("""
                        DELETE FROM removal.clips AS old WHERE EXISTS (
                            SELECT 1 FROM main.ClipboardHistory WHERE id = old.id
                        ) OR EXISTS (
                            SELECT 1 FROM main.ClipboardHistory WHERE unique_id <> '' AND unique_id = old.unique_id
                        )
                        """)
                    let ids = try db.prepareRowIterator("SELECT id FROM removal.clips")
                    while let row = try ids.failableNext() { restored.append(try row.get(Col.id)) }
                    // A deleted tag's local number may have been reassigned while the clip was gone.
                    for (id, identity) in snapshot.tags where tagIdentities.global(for: id) != identity {
                        try db.run("UPDATE removal.clips SET tag_id = -1 WHERE tag_id = ?", id)
                    }
                    for id in restored {
                        guard let blob = snapshot.blobs[id] else { continue }
                        guard let lease, let reservations, let published = storage.restore(blob, lease: lease, reservations: reservations)
                        else { throw CancellationError() }
                        if published.created { created.append(URL(fileURLWithPath: published.path)) }
                        try db.run("UPDATE removal.clips SET blob_path = ? WHERE id = ?", published.path, id)
                    }
                    try db.execute("INSERT INTO main.ClipboardHistory SELECT * FROM removal.clips")
                    guard db.changes == restored.count else { throw CancellationError() }
                    try db.execute("""
                        INSERT INTO main.ClipboardHistory_embedding
                            SELECT * FROM removal.embeddings WHERE id IN (SELECT id FROM removal.clips);
                        """)
                    guard canRestore(), snapshot.generation == self.currentStorageGeneration else { throw CancellationError() }
                }
            } catch {
                for url in created { try? FileManager.default.removeItem(at: url) }
                if error is CancellationError { return nil }
                throw error
            }
            self.invalidateSearchCache(ids: restored)
            return restored
        } ?? nil
    }
}
