// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

extension DeckSQLManager {
    @concurrent nonisolated func importArchive(from url: URL) async throws -> Int {
        let generation = currentStorageGeneration
        let archive = try DataExportService.Archive.read(from: url)
        guard !archive.entries.isEmpty else { return 0 }
        guard !encryptionMigrationInProgress, let cipher = await SecurityService.prepareKey() else {
            throw ImportError.databaseUnavailable
        }

        var created: [String] = []
        var replaced: [String] = []
        var embeddings: [Int64: String] = [:]
        var storageDirectory: URL?
        do {
            guard let lease = await BlobStorage.acquireExclusiveLease() else { throw ImportError.databaseUnavailable }
            storageDirectory = lease.storageDirectory
            let names = Set(archive.entries.compactMap {
                BlobStorage.blobFilename(uniqueId: $0.uniqueId, encrypt: cipher.isEncrypting)
            })
            let reservations = BlobStorage.importNameReservations(for: names, in: lease.storageDirectory)
            try syncOnDBQueue {
                guard !encryptionMigrationInProgress, cipher.isCurrent, currentStorageGeneration == generation,
                      let db, let table, Self.database(db, matches: lease) else {
                    throw ImportError.databaseUnavailable
                }
                try db.transaction(.immediate) {
                    replaced = try replacedBlobs(archive.entries, db: db, table: table)
                    for entry in archive.entries {
                        try autoreleasepool {
                            let row = try entry.read()
                            let payload = try prepareImportPayload(
                                row, cipher: cipher, lease: lease, reservations: reservations, created: &created
                            )
                            // A matching row changes position, but its metadata transition is still
                            // an update. Sync must observe both the previous and final values.
                            let stored = try insertPreparedPayload(payload, order: .insertionOrder, using: db)
                            if shouldScheduleSemanticEmbedding(for: payload, stored: stored) {
                                embeddings[stored.rowId] = SemanticSearchService.normalizedSemanticText(row.searchText)
                            }
                        }
                    }
                }
            }
        } catch {
            if let storageDirectory, !created.isEmpty {
                _ = await BlobStorage.shared.removeUnreferenced(paths: created, in: storageDirectory)
            }
            if error is SQLite.Result { handleDBError(error) }
            throw error
        }

        invalidateSearchCache()
        if let storageDirectory {
            _ = await BlobStorage.shared.removeUnreferenced(paths: replaced + created, in: storageDirectory)
        }
        if currentStorageGeneration == generation {
            for (id, text) in embeddings {
                scheduleSemanticEmbeddingUpdate(id: id, searchText: text)
            }
        }
        return archive.entries.count
    }

    private nonisolated func replacedBlobs(
        _ entries: [DataExportService.Archive.Entry], db: Connection, table: Table
    ) throws -> [String] {
        var paths: [String] = []
        for chunk in entries.map(\.uniqueId).chunked(into: 500) {
            let matching = table.filter(Col.uniqueId != "" && chunk.contains(Col.uniqueId) && Col.blobPath != nil)
            let rows = try db.prepareRowIterator(matching.select(Col.blobPath))
            while let row = try rows.failableNext() {
                if let path = try row.get(Col.blobPath) { paths.append(path) }
            }
        }
        return paths
    }

    private nonisolated func prepareImportPayload(
        _ row: DataExportService.ExportItem, cipher: HistoryCipher, lease: BlobStorage.LifecycleLease,
        reservations: BlobStorage.ImportNameReservations, created: inout [String]
    ) throws -> InsertPayload {
        let type = PasteboardType(row.type)
        let kind = ClipboardItem.detectItemType(
            pasteboardType: type, searchText: row.searchText, contentLength: row.contentLength,
            filePaths: type == .fileURL ? ClipboardItem.parseClipboardFilePaths(String(decoding: row.data, as: UTF8.self)) : []
        )
        var data = row.data
        var blobPath: String?
        if (kind == .image || type == .deckUnsupported), data.count > Const.largeBlobThreshold,
           let blob = BlobStorage.shared.publishImportBlob(
                data: data, uniqueId: row.uniqueId, key: cipher.key, lease: lease, reservations: reservations
           ) {
            if blob.created { created.append(blob.path) }
            blobPath = blob.path
            data = Data()
        }
        var preview = row.previewData
        if kind == .image, row.data.count > 50 * 1024, preview?.isEmpty ?? true {
            preview = ClipboardItem.generatePreviewThumbnailData(from: row.data)
        }
        guard let sealed = sealedColumns(
            data: data, previewData: preview, representationData: row.representationData,
            searchText: row.searchText, appName: row.appName, customTitle: row.customTitle,
            sourceAnchor: row.sourceAnchor, cipher: cipher
        ) else { throw ImportError.payloadPreparationFailed(row.uniqueId) }
        return InsertPayload(
            uniqueId: row.uniqueId, pasteboardType: row.type, itemType: kind.rawValue,
            data: sealed.data, previewData: sealed.previewData, representationData: sealed.representationData,
            timestamp: row.timestamp, appPath: row.appPath, appName: sealed.appName, customTitle: sealed.customTitle,
            sourceAnchor: sealed.sourceAnchor, searchText: sealed.searchText, contentLength: row.contentLength,
            tagId: row.tagId, blobPath: blobPath, isTemporary: row.isTemporary ?? false, isEncrypted: cipher.isEncrypting,
            receivedFromLAN: row.receivedFromLAN ?? false, searchTextPlain: row.searchText
        )
    }
}
