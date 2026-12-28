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

    /// The ids of the file clips among the rows with these numbers.
    nonisolated func fileClipIDs(rows ids: [Int64]) async -> [String] {
        await withDBAsyncBackground { () throws -> [String] in
            guard let db = self.db, let table = self.table else { return [] }
            return try ids.chunked(into: 500).flatMap { try Self.fileClipIDs(table.filter($0.contains(Col.id)), using: db) }
        } ?? []
    }

    /// Removes the received files of these clips, unless the history has them again.
    nonisolated func removeReceivedFiles(of clipIDs: [String]) async {
        guard !clipIDs.isEmpty else { return }
        _ = await withDBAsyncBackground { () throws -> Void in
            guard let db = self.db else { return }
            Self.removeReceivedFiles(of: clipIDs, using: db)
        }
    }

    /// Points file clips at the copies of their files from other devices, after the storage folder was copied from
    /// `oldStorage` to `newStorage`. It works on the copied database file before the history opens it.
    @discardableResult
    static func moveReceivedPaths(inDatabaseAt path: String, from oldStorage: String, to newStorage: String) -> Bool {
        do {
            let db = try Connection(path)
            let table = Table("ClipboardHistory")
            let key = SecurityService.historyKey.key
            try db.transaction(.immediate) {
                let rows = Array(try db.prepare(table.select(Col.id, Col.data, Col.isEncrypted).filter(Col.type == PasteboardType.fileURL.rawValue)))
                for row in rows {
                    let (id, isEncrypted, stored) = (try row.get(Col.id), try row.get(Col.isEncrypted), try row.get(Col.data))
                    if stored.isEmpty { continue }
                    guard let data = isEncrypted ? key.flatMap({ SecurityService.decryptWithKeySilently(stored, using: $0) }) : stored else {
                        throw NSError(domain: "DeckSQL", code: -33, userInfo: [
                            NSLocalizedDescriptionKey: "Unable to decrypt file path row \(id) during storage migration"
                        ])
                    }
                    let paths = ClipboardItem.parseClipboardFilePaths(String(decoding: data, as: UTF8.self)).map(ClipboardItem.normalizeFilePath)
                    let moved = paths.map { ReceivedFiles.moved($0, from: oldStorage, to: newStorage) }
                    guard moved.contains(where: { $0 != nil }) else { continue }
                    let text = Data(zip(paths, moved).map { $1 ?? $0 }.joined(separator: "\n").utf8)
                    guard let new = isEncrypted ? key.flatMap({ SecurityService.encryptWithKey(text, using: $0) }) : text else {
                        throw NSError(domain: "DeckSQL", code: -34, userInfo: [
                            NSLocalizedDescriptionKey: "Unable to re-encrypt file path row \(id) during storage migration"
                        ])
                    }
                    try db.run(table.filter(Col.id == id).update(Col.data <- new))
                }
            }
            return true
        } catch {
            log.error("Failed to move the paths of received files: \(error)")
            return false
        }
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
