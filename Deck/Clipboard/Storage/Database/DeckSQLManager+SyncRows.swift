// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import struct DeckSync.ClipPayload
import Foundation
@preconcurrency import SQLite

// Rows of the history as iCloud sync reads and writes them.
extension DeckSQLManager {
    // MARK: Reading

    /// The paths of a file clip.
    private nonisolated static let filePaths = Expression<Data?>(literal: "CASE WHEN type = 'public.file-url' THEN data END")

    private nonisolated static let recordColumns: [any Expressible] = [
        Col.id, Col.uniqueId, Col.type, Col.itemType, Col.ts, Col.appPath, Col.appName, Col.customTitle, Col.searchText, Col.length,
        Col.tagId, Col.isTemporary, Col.isEncrypted, Col.hasClipboardRepresentations, Col.receivedFromLan, filePaths
    ]

    @concurrent nonisolated func historyRecords(_ uniqueIds: [String]) async throws -> [HistoryRecord] {
        let rows = try await syncRows(uniqueIds, columns: Self.recordColumns)
        return try await decodeRecords(rows)
    }

    nonisolated struct IconSource: Sendable {
        let row: Int64
        let id: String
        let path: String
        let timestamp: Int64
    }

    // The local subset of HistoryRecord.canLeave. Never open text, file paths or payloads for this pass.
    private nonisolated static let iconSources = """
        FROM ClipboardHistory
        WHERE unique_id != '' AND app_path LIKE '/%.app' AND received_from_lan = 0
          AND is_temporary = 0 AND tag_id != ? AND type != 'com.deck.unsupported'
          AND item_type != 'file' AND (type != 'public.file-url' OR item_type = 'image')
        """

    @concurrent nonisolated func latestIconSources() async throws -> [IconSource] {
        try await syncRead { db, _ in
            let query = try db.prepare("""
                SELECT id, unique_id, app_path, timestamp FROM (
                    SELECT id, unique_id, app_path, timestamp,
                           row_number() OVER (PARTITION BY app_path ORDER BY timestamp DESC, id DESC) AS position
                    \(Self.iconSources)
                ) WHERE position = 1 ORDER BY timestamp, id
                """).bind(HistoryRecord.sensitiveTagId)
            var result: [IconSource] = []
            while let row = try query.failableNext() {
                if let number = row[0] as? Int64, let id = row[1] as? String, let path = row[2] as? String, let timestamp = row[3] as? Int64 {
                    result.append(IconSource(row: number, id: id, path: path, timestamp: timestamp))
                }
            }
            return result
        }
    }

    /// Only look farther down the same app's index if the replica ruled out its newest row.
    @concurrent nonisolated func olderIconSource(than source: IconSource) async throws -> IconSource? {
        try await syncRead { db, _ in
            let query = try db.prepare("""
                SELECT id, unique_id, timestamp \(Self.iconSources)
                  AND app_path = ? AND (timestamp, id) < (?, ?)
                ORDER BY timestamp DESC, id DESC LIMIT 1
                """).bind(HistoryRecord.sensitiveTagId, source.path, source.timestamp, source.row)
            guard let row = try query.failableNext(), let number = row[0] as? Int64,
                  let id = row[1] as? String, let timestamp = row[2] as? Int64 else { return nil }
            return IconSource(row: number, id: id, path: source.path, timestamp: timestamp)
        }
    }

    /// The clip might have been removed or made private while its icon loaded.
    @concurrent nonisolated func stillSharesIcon(_ source: IconSource) async throws -> Bool {
        try await syncRead { db, _ in
            let query = try db.prepare("SELECT 1 \(Self.iconSources) AND id = ? AND unique_id = ? AND app_path = ?")
            return try query.bind(HistoryRecord.sensitiveTagId, source.row, source.id, source.path).step()
        }
    }

    /// The next rows of the history, newest first.
    @concurrent nonisolated func historyRecords(
        before cursor: RowCursor?, limit: Int
    ) async throws -> (records: [HistoryRecord], next: RowCursor?) {
        let rows = try await syncRead { db, table in
            var query = table.select(Self.recordColumns).order(Col.ts.desc, Col.id.desc).limit(limit)
            if let cursor { query = query.filter(cursor.olderRows) }
            return try Array(db.prepareRowIterator(query))
        }
        let next = rows.count == limit ? self.cursor(from: rows.last) : nil
        return (try await decodeRecords(rows), next)
    }

    /// Clips received before the device profile or by older versions can lack both source fields.
    @concurrent nonisolated func missingSyncSources() async throws -> [String] {
        let rows = try await syncRead { db, table in
            let query = table.select(Col.uniqueId, Col.appName, Col.isEncrypted)
                .filter(Col.appPath == "" && (Col.appName == "" || Col.isEncrypted) && Col.uniqueId != "" && !Col.receivedFromLan)
                .filter(!Col.isTemporary && Col.tagId != HistoryRecord.sensitiveTagId)
            return try Array(db.prepareRowIterator(query))
        }
        let key = try await syncKey(for: rows)
        return try rows.compactMap { row in
            let name = try openForSync(row.get(Col.appName), isEncrypted: row.get(Col.isEncrypted), key: key)
            return name.isEmpty ? try row.get(Col.uniqueId) : nil
        }
    }

    /// What the history has for these clips.
    @concurrent nonisolated func historyStates(_ uniqueIds: [String]) async throws -> [String: HistoryRowState] {
        let pictureText = Expression<String>(literal: "CASE WHEN item_type = 'image' THEN search_text ELSE '' END")
        let version = Expression<String?>(literal: "(SELECT version FROM SyncOriginals WHERE history_id = ClipboardHistory.id)")
        let rows = try await syncRows(uniqueIds, columns: [
            Col.id, Col.uniqueId, Col.ts, Col.customTitle, Col.tagId, Col.isTemporary, Col.isEncrypted, Col.type, Col.itemType,
            Col.hasClipboardRepresentations, pictureText, Col.appName, Col.appPath, Col.receivedFromLan, version
        ])
        let key = try await syncKey(for: rows)
        return try rows.reduce(into: [:]) { states, row in
            let isEncrypted = try row.get(Col.isEncrypted)
            let path = try row.get(Col.appPath)
            var source: SyncSource?
            if (path.isEmpty || SyncSource.isDevicePath(path)), try !row.get(Col.receivedFromLan) {
                let name = try openForSync(row.get(Col.appName), isEncrypted: isEncrypted, key: key)
                let current = SyncSource(name: name, path: path)
                if current.canReplace { source = current }
            }
            states[try row.get(Col.uniqueId)] = HistoryRowState(
                id: try row.get(Col.id), timestamp: try row.get(Col.ts),
                title: try openForSync(try row.get(Col.customTitle) ?? "", isEncrypted: isEncrypted, key: key),
                tagId: try row.get(Col.tagId), isTemporary: try row.get(Col.isTemporary),
                isFile: try row.get(Col.type) == PasteboardType.fileURL.rawValue,
                isImage: try row.get(Col.itemType) == ClipItemType.image.rawValue,
                recognized: try openForSync(try row.get(pictureText), isEncrypted: isEncrypted, key: key),
                hasArchive: try row.get(Col.hasClipboardRepresentations), source: source, originalVersion: try row.get(version))
        }
    }

    /// The data of a clip. Nil when the history no longer has it. Throws while the files of the history
    /// are replaced because the person turned its protection on or off.
    @concurrent nonisolated func historyPayload(_ uniqueId: String) async throws -> ClipPayload? {
        let rows = try await syncRows([uniqueId], columns: [Col.uniqueId, Col.data, Col.blobPath, Col.clipboardRepresentations, Col.isEncrypted])
        guard let row = rows.first else { return nil }
        let key = try await syncKey(for: rows)
        let isEncrypted = try row.get(Col.isEncrypted)
        func open(_ data: Data) throws -> Data {
            guard isEncrypted, !data.isEmpty else { return data }
            guard let key else { throw SyncError.locked }
            return SecurityService.decryptWithKeySilently(data, using: key) ?? data
        }
        let archive = try row.get(Col.clipboardRepresentations).map(open)
        if let path = try row.get(Col.blobPath) {
            if let data = BlobStorage.loadForBackgroundThumbnail(path: path, key: key) { return ClipPayload(data: data, archive: archive) }
            let now = try await syncRows([uniqueId], columns: [Col.uniqueId, Col.blobPath]).first?.get(Col.blobPath)
            if encryptionMigrationInProgress || now != path { throw SyncError.locked }
            return nil
        }
        return ClipPayload(data: try open(try row.get(Col.data)), archive: archive)
    }

    private nonisolated func syncRead<T: Sendable>(_ work: @escaping @Sendable (Connection, Table) throws -> T) async throws -> T {
        guard let result = await withReadDBAsync(work) else { throw SyncError.databaseUnavailable }
        return result
    }

    private nonisolated func syncRows(_ uniqueIds: [String], columns: [any Expressible]) async throws -> [Row] {
        var rows: [Row] = []
        for ids in uniqueIds.chunked(into: 500) {
            rows += try await syncRead { db, table in
                // The partial index needs the first condition.
                try Array(db.prepareRowIterator(table.select(columns).filter(Col.uniqueId != "" && ids.contains(Col.uniqueId))))
            }
        }
        return rows
    }

    private nonisolated func syncKey(for rows: [Row]) async throws -> SymmetricKey? {
        guard try rows.contains(where: { try $0.get(Col.isEncrypted) }) else { return nil }
        guard let key = await SecurityService.loadKey() else { throw SyncError.locked }
        return key
    }

    private nonisolated func openForSync(_ text: String, isEncrypted: Bool, key: SymmetricKey?) throws -> String {
        // Old rows may have plain text although they are marked as encrypted.
        guard isEncrypted, let sealed = Data(base64Encoded: text), sealed.count >= 28 else { return text }
        guard let key else { throw SyncError.locked }
        return SecurityService.decryptWithKeySilently(sealed, using: key).flatMap { String(data: $0, encoding: .utf8) } ?? text
    }

    private nonisolated func decodeRecords(_ rows: [Row]) async throws -> [HistoryRecord] {
        let key = try await syncKey(for: rows)
        let received = ReceivedFiles(storage: getStorageDirectory())
        return try rows.map { row in
            let isEncrypted = try row.get(Col.isEncrypted)
            func open(_ text: String) throws -> String { try openForSync(text, isEncrypted: isEncrypted, key: key) }
            let uniqueId = try row.get(Col.uniqueId)
            var paths: [String] = []
            if var data = try row.get(Self.filePaths) {
                if isEncrypted, !data.isEmpty {
                    guard let key else { throw SyncError.locked }
                    data = SecurityService.decryptWithKeySilently(data, using: key) ?? data
                }
                paths = ClipboardItem.parseClipboardFilePaths(String(decoding: data, as: UTF8.self))
            }
            return HistoryRecord(
                id: try row.get(Col.id), uniqueId: uniqueId, type: try row.get(Col.type), itemType: try row.get(Col.itemType),
                timestamp: try row.get(Col.ts), appPath: try row.get(Col.appPath), appName: try open(try row.get(Col.appName)),
                title: try open(try row.get(Col.customTitle) ?? ""), text: try open(try row.get(Col.searchText)),
                length: try row.get(Col.length), tagId: try row.get(Col.tagId), isTemporary: try row.get(Col.isTemporary),
                hasArchive: try row.get(Col.hasClipboardRepresentations),
                isReceived: paths.count == 1 && received.isFile(ClipboardItem.normalizeFilePath(paths[0]), of: uniqueId),
                receivedFromLAN: (try? row.get(Col.receivedFromLan)) ?? false)
        }
    }

    // MARK: Writing

    /// What to write for a clip that another device changed.
    struct SyncWrite {
        enum Action {
            case insert(ClipboardItem, original: String? = nil)
            case replace(ClipboardItem, original: String, metadata: SyncRowUpdate)
            case update(SyncRowUpdate)
            case delete
            /// Records the row as used, so that it is sent again.
            case giveBack
            case nothing
        }

        let uniqueId: String
        let action: Action
        /// Nil leaves the receive queue untouched for local source repairs.
        let waits: Bool?
    }

    private nonisolated struct PreparedSyncWrite: Sendable {
        enum Action: Sendable {
            case insert(InsertPayload, original: String?)
            case replace(InsertPayload, original: String, metadata: [Setter])
            /// The text is the new search text, when there is one.
            case update([Setter], isEncrypted: Bool, text: String?)
            case delete
            case giveBack
            case nothing
        }

        let uniqueId: String
        let action: Action
        let waits: Bool?
    }

    nonisolated struct SyncResult: Sendable {
        var saved: [Int64] = []
        var replaced: Set<Int64> = []
        var deleted: [Int64] = []
        fileprivate(set) var embeddings: [(id: Int64, text: String)] = []
        fileprivate(set) var blobPaths: [String] = []
        fileprivate(set) var storageDirectory: URL?
        /// Deleted file clips, whose received files go.
        fileprivate(set) var files: [String] = []
    }

    /// Writes changes of other devices and how far they go, in one transaction that is not recorded.
    /// A clip that the person changed at the same moment waits until other devices know of it.
    /// Writes nothing and throws when the history is no longer at `start`, for example because it has
    /// moved to another folder since the changes were read.
    func applySync(_ writes: [SyncWrite], from start: SyncPlace, to sequence: Int) async throws -> SyncResult {
        let items = writes.compactMap { write -> ClipboardItem? in
            switch write.action {
            case .insert(let item, _), .replace(let item, _, _): item
            default: nil
            }
        }
        let lease = items.contains { needsBlobLease(for: $0) } ? await BlobStorage.acquireStagingLease() : nil
        defer { withExtendedLifetime(lease) {} }

        var prepared: [PreparedSyncWrite] = []
        prepared.reserveCapacity(writes.count)
        for write in writes {
            let cipher = await SecurityService.prepareKey()
            let action: PreparedSyncWrite.Action? = switch write.action {
            case .insert(let item, let version):
                if let cipher, let payload = await prepareInsertPayload(for: item, lease: lease, cipher: cipher) {
                    .insert(payload, original: version)
                } else { nil }
            case .replace(let item, let version, let update):
                if let cipher, let metadata = setters(for: update, cipher: cipher),
                   let payload = await prepareInsertPayload(for: item, lease: lease, cipher: cipher, blobStorageID: "\(item.uniqueId)-\(version)") {
                    .replace(payload, original: version, metadata: metadata)
                } else { nil }
            case .update(let update): cipher.flatMap { cipher in
                setters(for: update, cipher: cipher).map { .update($0, isEncrypted: cipher.isEncrypting, text: update.text) }
            }
            case .delete: .delete
            case .giveBack: .giveBack
            case .nothing: .nothing
            }
            // What cannot be encrypted now is tried again later.
            prepared.append(PreparedSyncWrite(uniqueId: write.uniqueId, action: action ?? .nothing, waits: write.waits.map { $0 || action == nil }))
        }

        let result = try await writeSync(prepared, from: start, to: sequence, lease: lease)
        invalidateSearchCache(ids: result.saved + result.deleted)
        for embedding in result.embeddings { scheduleSemanticEmbeddingUpdate(id: embedding.id, searchText: embedding.text) }
        if let directory = result.storageDirectory, !result.blobPaths.isEmpty {
            Task(priority: .utility) { _ = await BlobStorage.shared.removeUnreferenced(paths: result.blobPaths, in: directory) }
        }
        return result
    }

    private func setters(for update: SyncRowUpdate, cipher: HistoryCipher) -> [Setter]? {
        var setters: [Setter] = []
        if let source = update.source {
            guard let name = cipher.seal(source.name) else { return nil }
            setters.append(Col.appName <- name)
            setters.append(Col.appPath <- source.path)
        }
        if let timestamp = update.timestamp { setters.append(Col.ts <- timestamp) }
        if let tagId = update.tagId { setters.append(Col.tagId <- tagId) }
        if let title = update.title {
            let normalized = ClipboardItem.normalizedCustomTitle(title)
            let stored = normalized.flatMap { cipher.seal($0) }
            guard normalized == nil || stored != nil else { return nil }
            setters.append(Col.customTitle <- stored)
        }
        if let text = update.text {
            guard let stored = cipher.seal(text) else { return nil }
            setters.append(Col.searchText <- stored)
        }
        if let archive = update.archive {
            guard let stored = cipher.seal(archive) else { return nil }
            setters.append(Col.clipboardRepresentations <- stored)
        }
        return setters
    }

    private nonisolated func writeSync(
        _ writes: [PreparedSyncWrite], from start: SyncPlace, to sequence: Int, lease: BlobStorage.LifecycleLease?
    ) async throws -> SyncResult {
        try await syncWork { db in
            guard let table = self.table, Self.database(db, matches: lease) else { throw SyncError.databaseUnavailable }
            var result = SyncResult()
            try db.transaction(.immediate) {
                guard let place = try db.prepare("SELECT replica, sequence FROM SyncControl").failableNext(),
                      place[0] as? String == start.replica, place[1] as? Int64 == Int64(start.sequence) else { throw SyncError.databaseUnavailable }
                try Self.keepingToThisMac(db) {
                    for write in writes {
                        let written = try self.write(write, table: table, db: db, result: &result)
                        guard let waits = write.waits else { continue }
                        let isDone = written && !waits
                        try db.run(
                            isDone ? "DELETE FROM SyncWaiting WHERE unique_id = ?" : "INSERT OR IGNORE INTO SyncWaiting(unique_id) VALUES (?)",
                            write.uniqueId)
                    }
                    try db.run("UPDATE SyncControl SET sequence = ?", sequence)
                }
            }
            if !result.blobPaths.isEmpty { result.storageDirectory = Self.databaseStorageDirectory(db) }
            Self.removeReceivedFiles(of: result.files, using: db)
            return result
        }
    }

    /// Returns false when the row is not as it was when the change was read.
    private nonisolated func write(_ write: PreparedSyncWrite, table: Table, db: Connection, result: inout SyncResult) throws -> Bool {
        if case .nothing = write.action { return true }
        let isChanged = try db.scalar("SELECT EXISTS (SELECT 1 FROM SyncOutbox WHERE unique_id = ?)", write.uniqueId) as? Int64 != 0
        guard !isChanged else { return false }
        let row = table.filter(Col.uniqueId != "" && Col.uniqueId == write.uniqueId)
        let found = try db.pluck(row.select(Col.id, Col.blobPath, Col.isTemporary, Col.tagId, Col.type))
        if let found, HistoryRecord.staysHere(isTemporary: try found.get(Col.isTemporary), tagId: try found.get(Col.tagId)) { return true }
        switch write.action {
        case .nothing: return true
        case .insert(let payload, let version):
            guard found == nil, payload.isEncrypted == DeckUserDefaults.securityModeEnabled else { return false }
            let id = try insertPreparedPayload(payload, using: db).rowId
            if let version { try db.run("INSERT INTO SyncOriginals(history_id, version) VALUES (?, ?)", id, version) }
            result.saved.append(id)
            result.embeddings.append((id, payload.searchTextPlain))
        case .replace(let payload, let version, let metadata):
            guard let found, payload.isEncrypted == DeckUserDefaults.securityModeEnabled else { return false }
            let content = [
                Col.type <- payload.pasteboardType, Col.itemType <- payload.itemType, Col.data <- payload.data,
                Col.previewData <- payload.previewData, Col.clipboardRepresentations <- payload.representationData,
                Col.searchText <- payload.searchText, Col.length <- payload.contentLength, Col.blobPath <- payload.blobPath
            ]
            guard try db.run(row.filter(Col.isEncrypted == payload.isEncrypted).update(metadata + content)) > 0 else { return false }
            let id = try found.get(Col.id)
            try db.run("INSERT OR REPLACE INTO SyncOriginals(history_id, version) VALUES (?, ?)", id, version)
            if let path = try found.get(Col.blobPath), path != payload.blobPath { result.blobPaths.append(path) }
            if try found.get(Col.type) == PasteboardType.fileURL.rawValue, payload.pasteboardType != PasteboardType.fileURL.rawValue {
                result.files.append(write.uniqueId)
            }
            result.replaced.insert(id)
            result.saved.append(id)
            result.embeddings.append((id, payload.searchTextPlain))
        case .update(let setters, let isEncrypted, let text):
            guard let found else { return false }
            guard try db.run(row.filter(Col.isEncrypted == isEncrypted).update(setters)) > 0 else { return false }
            let id = try found.get(Col.id)
            result.saved.append(id)
            // Semantic search reads the text again, as after text recognition on this Mac.
            if let text { result.embeddings.append((id, text)) }
        case .giveBack:
            guard found != nil else { return true }
            try db.run("INSERT INTO SyncOutbox(unique_id, op) VALUES (?, ?)", write.uniqueId, SyncOperation.use.rawValue)
        case .delete:
            guard let found else { return true }
            _ = try db.run(row.delete())
            result.deleted.append(try found.get(Col.id))
            if let path = try found.get(Col.blobPath) { result.blobPaths.append(path) }
            if try found.get(Col.type) == PasteboardType.fileURL.rawValue { result.files.append(write.uniqueId) }
        }
        return true
    }
}
