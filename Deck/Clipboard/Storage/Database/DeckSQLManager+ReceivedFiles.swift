// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

// Files of clips from other devices go with their clips.
extension DeckSQLManager {
    /// The ids of the file clips among these rows, read before the rows are deleted.
    static nonisolated func fileClipIDs(_ rows: Table, using db: Connection) throws -> [String] {
        let files = rows.select(Col.uniqueId).filter(Col.type == PasteboardType.fileURL.rawValue && Col.uniqueId != "")
        return try db.prepareRowIterator(files).map { try $0.get(Col.uniqueId) }
    }

    /// Removes the received files of these clips once they were deleted. A clip that the history has again keeps
    /// its file.
    static nonisolated func removeReceivedFiles(of clipIDs: [String], using db: Connection) {
        guard !clipIDs.isEmpty, let storage = databaseStorageDirectory(db) else { return }
        var gone = Set(clipIDs)
        for ids in Array(gone).chunked(into: 500) {
            let rows = Table("ClipboardHistory").select(Col.uniqueId).filter(Col.uniqueId != "" && ids.contains(Col.uniqueId))
            guard let kept = try? db.prepareRowIterator(rows).map({ try $0.get(Col.uniqueId) }) else { return }
            gone.subtract(kept)
        }
        ReceivedFiles(storage: storage.path).remove(gone)
    }

    /// Removes received files that no clip has had for a while: what was left when the app ended at a bad moment,
    /// or when a clip went in a way that leaves its file.
    nonisolated func sweepReceivedFiles() async {
        let found = await withDBAsyncBackground { () throws -> (storage: String, ids: [String])? in
            guard let db = self.db, let table = self.table, let storage = Self.databaseStorageDirectory(db) else { return nil }
            return (storage.path, try Self.fileClipIDs(table, using: db))
        } ?? nil
        guard let found else { return }
        ReceivedFiles(storage: found.storage).sweep(keeping: found.ids)
    }
}
