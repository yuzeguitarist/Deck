// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

extension DeckSQLManager {
    struct ExportRow: Sendable {
        let id: Int64
        let uniqueId: String
        let pasteboardType: String
        let itemType: String
        let data: Data
        let previewData: Data?
        let representationData: Data?
        let timestamp: Int64
        let appPath: String
        let appName: String
        let customTitle: String?
        let sourceAnchor: SourceAnchor?
        let searchText: String
        let contentLength: Int
        let tagId: Int
        let isTemporary: Bool
        let receivedFromLAN: Bool
        let blobPath: String?
    }

    /// Export-only row mapper.
    ///
    /// This intentionally avoids constructing `ClipboardItem`: its initializer
    /// re-detects item type and runs SmartTextService heuristics, which is useful
    /// for capture/UI but pure overhead when rows already contain persisted
    /// metadata. Export still loads full payload bytes (including blobs) and
    /// decrypts only the fields that can be encrypted on disk.
    func fetchExportRowsBeforeCursor(
        limit: Int = 10000,
        beforeTimestamp: Int64? = nil,
        beforeId: Int64? = nil
    ) async -> [ExportRow] {
        let rows: [Row] = await withReadDBAsync { db, table in
            var query = table.select(
                Col.id,
                Col.uniqueId,
                Col.type,
                Col.itemType,
                Col.data,
                Col.previewData,
                Col.ts,
                Col.appPath,
                Col.appName,
                Col.customTitle,
                Col.sourceAnchor,
                Col.searchText,
                Col.length,
                Col.tagId,
                Col.blobPath,
                Col.isTemporary,
                Col.isEncrypted,
                Col.receivedFromLan,
                Col.clipboardRepresentations
            )
            if let beforeTimestamp, let beforeId {
                let cursorFilter = (Col.ts < beforeTimestamp) || (Col.ts == beforeTimestamp && Col.id < beforeId)
                query = query.filter(cursorFilter)
            }
            query = query.order(Col.ts.desc, Col.id.desc).limit(limit)
            return Array(try db.prepare(query))
        } ?? []

        let generatedUniqueIds = generatedUniqueIdsForLegacyExportRows(rows)
        let resolvedGeneratedUniqueIds = await persistGeneratedUniqueIdsForExport(generatedUniqueIds)
        return rows.compactMap { exportRow(from: $0, generatedUniqueIds: resolvedGeneratedUniqueIds) }
    }

    private func exportRow(from row: Row, generatedUniqueIds: [Int64: String]) -> ExportRow? {
        do {
            let id = try row.get(Col.id)
            let storedUniqueId = try row.get(Col.uniqueId)
            let uniqueId: String
            if storedUniqueId.isEmpty {
                uniqueId = generatedUniqueIds[id] ?? stablePendingUniqueId(for: id)
            } else {
                uniqueId = storedUniqueId
            }

            let type = try row.get(Col.type)
            let itemType = try row.get(Col.itemType)
            let rawData = try row.get(Col.data)
            let rawPreviewData = try row.get(Col.previewData)
            let timestamp = try row.get(Col.ts)
            let appPath = try row.get(Col.appPath)
            let rawAppName = try row.get(Col.appName)
            let rawCustomTitle = (try? row.get(Col.customTitle)) ?? nil
            let rawSourceAnchor = (try? row.get(Col.sourceAnchor)) ?? nil
            let rawSearchText = try row.get(Col.searchText)
            let contentLength = try row.get(Col.length)
            let tagId = try row.get(Col.tagId)
            let blobPath = try row.get(Col.blobPath)
            let rawIsTemporary = (try? row.get(Col.isTemporary)) ?? false
            let isEncrypted = (try? row.get(Col.isEncrypted)) ?? DeckUserDefaults.securityModeEnabled
            let receivedFromLAN = (try? row.get(Col.receivedFromLan)) ?? false
            let isTemporary = tagId == DeckTag.importantTagId ? false : rawIsTemporary

            let previewData = rawPreviewData.map { decryptData($0, force: isEncrypted) }
            let data: Data
            if let blobPath, let blobData = BlobStorage.shared.load(path: blobPath) {
                data = blobData
            } else if blobPath != nil, let previewData, !previewData.isEmpty {
                // Preserve the previous export fallback: if a referenced blob is
                // unavailable, the ClipboardItem path exported its lightweight
                // inline preview instead of crashing the whole export.
                data = previewData
            } else {
                data = decryptData(rawData, force: isEncrypted)
            }

            let appName = decryptString(rawAppName, force: isEncrypted)
            let customTitle = rawCustomTitle.map { decryptString($0, force: isEncrypted) }
            let sourceAnchor = SourceAnchor.fromJSON(rawSourceAnchor.map { decryptString($0, force: isEncrypted) })
            let searchText = decryptString(rawSearchText, force: isEncrypted)

            return ExportRow(
                id: id,
                uniqueId: uniqueId,
                pasteboardType: type,
                itemType: itemType,
                data: data,
                previewData: previewData,
                representationData: (try row.get(Col.clipboardRepresentations)).map { decryptData($0, force: isEncrypted) },
                timestamp: timestamp,
                appPath: appPath,
                appName: appName,
                customTitle: customTitle,
                sourceAnchor: sourceAnchor,
                searchText: searchText,
                contentLength: contentLength,
                tagId: tagId,
                isTemporary: isTemporary,
                receivedFromLAN: receivedFromLAN,
                blobPath: blobPath
            )
        } catch {
            log.error("Failed to convert row for export: \(error)")
            return nil
        }
    }

    private nonisolated func generatedUniqueIdsForLegacyExportRows(_ rows: [Row]) -> [Int64: String] {
        var uniqueIdsByRowId: [Int64: String] = [:]
        uniqueIdsByRowId.reserveCapacity(rows.count)

        for row in rows {
            guard let id = try? row.get(Col.id),
                  let storedUniqueId = try? row.get(Col.uniqueId),
                  storedUniqueId.isEmpty else {
                continue
            }
            uniqueIdsByRowId[id] = stablePendingUniqueId(for: id)
        }

        return uniqueIdsByRowId
    }

    private nonisolated func persistGeneratedUniqueIdsForExport(_ uniqueIdsByRowId: [Int64: String]) async -> [Int64: String] {
        guard !uniqueIdsByRowId.isEmpty else { return [:] }

        let result = await withDBAsync {
            guard let db = self.db else {
                return uniqueIdsByRowId
            }

            let updateSQL = "UPDATE ClipboardHistory SET unique_id = ? WHERE id = ? AND unique_id = ''"
            let selectSQL = "SELECT unique_id FROM ClipboardHistory WHERE id = ? LIMIT 1"
            let updateStmt = try db.prepare(updateSQL)
            var resolvedUniqueIds = uniqueIdsByRowId
            var removablePendingUniqueIds: [Int64: String] = [:]
            removablePendingUniqueIds.reserveCapacity(uniqueIdsByRowId.count)

            try db.transaction {
                for (id, generatedUniqueId) in uniqueIdsByRowId.sorted(by: { $0.key < $1.key }) {
                    try updateStmt.run(generatedUniqueId, id)
                    if Int(db.changes) > 0 {
                        resolvedUniqueIds[id] = generatedUniqueId
                        removablePendingUniqueIds[id] = generatedUniqueId
                        continue
                    }

                    // If another maintenance path won the race after the export
                    // read saw an empty unique_id, export the committed DB value
                    // instead of a stale pending UUID.
                    let selectStmt = try db.prepare(selectSQL).bind(id)
                    if let row = try selectStmt.failableNext(),
                       let existingUniqueId = row[0] as? String,
                       !existingUniqueId.isEmpty {
                        resolvedUniqueIds[id] = existingUniqueId
                        removablePendingUniqueIds[id] = generatedUniqueId
                    }
                }
            }

            self.removePendingUniqueIdsIfMatching(removablePendingUniqueIds)
            return resolvedUniqueIds
        }

        return result ?? uniqueIdsByRowId
    }
}
