// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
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

    struct ExportBatch: Sendable {
        let rows: [ExportRow]
        let rawRowCount: Int
    }

    enum ExportReadError: LocalizedError {
        case databaseReadFailed
        case rowDecodeFailed(Int64)
        case decryptionFailed(Int64)

        var errorDescription: String? {
            switch self {
            case .databaseReadFailed:
                return NSLocalizedString("导出失败：读取数据库出错。", comment: "Export error: database read failed")
            case .rowDecodeFailed(let id):
                return String(format: NSLocalizedString("导出失败：记录 #%lld 数据损坏，无法读取。", comment: "Export error: row decode failed"), id)
            case .decryptionFailed(let id):
                return String(format: NSLocalizedString("导出失败：无法解密记录 #%lld，请检查密钥状态。", comment: "Export error: decryption failed"), id)
            }
        }
    }

    /// Export-only row mapper that strictly separates EOF from DB/decode/decrypt errors (S03).
    func fetchExportRowsBeforeCursor(
        limit: Int = 10000,
        beforeTimestamp: Int64? = nil,
        beforeId: Int64? = nil
    ) async throws -> ExportBatch {
        let read = Diagnostics.begin(.historyExportRead)
        let fetched: [Row]? = await withReadDBAsync { db, table in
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
        }
        guard let rows = fetched else {
            read?.finish(.databaseFailed)
            throw ExportReadError.databaseReadFailed
        }

        let generatedUniqueIds = generatedUniqueIdsForLegacyExportRows(rows)
        let resolvedGeneratedUniqueIds = await persistGeneratedUniqueIdsForExport(generatedUniqueIds)
        let isEncrypted = rows.contains { (try? $0.get(Col.isEncrypted)) ?? DeckUserDefaults.securityModeEnabled }
        let key = isEncrypted ? await SecurityService.loadKey() : nil
        var exportRows: [ExportRow] = []
        exportRows.reserveCapacity(rows.count)
        do {
            for row in rows {
                exportRows.append(try exportRow(from: row, generatedUniqueIds: resolvedGeneratedUniqueIds, key: key))
            }
        } catch {
            read?.finish(isEncrypted && key == nil ? .keyUnavailable : .unreadable)
            throw error
        }
        read?.finish(rows.isEmpty ? .empty : .success)
        return ExportBatch(rows: exportRows, rawRowCount: rows.count)
    }

    private func exportRow(from row: Row, generatedUniqueIds: [Int64: String], key: SymmetricKey?) throws -> ExportRow {
        let id: Int64
        do {
            id = try row.get(Col.id)
        } catch {
            throw ExportReadError.rowDecodeFailed(-1)
        }
        do {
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

            var isSealed = false
            if isEncrypted {
                guard let key, let sealed = HistoryCipher.isSealed(text: rawSearchText, data: rawData, isMarked: true, with: key) else {
                    throw ExportReadError.decryptionFailed(id)
                }
                isSealed = sealed
            }
            // A sealed row has plain values as well, such as the names of apps up to 1.1.4. One that is sealed has to open (S03).
            func open(_ data: Data) throws -> Data {
                guard isEncrypted, let key else { return data }
                if let plain = SecurityService.decryptWithKeySilently(data, using: key) { return plain }
                guard !isSealed || data.count < 28 else { throw ExportReadError.decryptionFailed(id) }
                return data
            }
            func open(_ text: String) throws -> String {
                guard isEncrypted, HistoryCipher.looksSealed(text), let sealed = Data(base64Encoded: text) else { return text }
                let plain = try open(sealed)
                return plain == sealed ? text : String(decoding: plain, as: UTF8.self)
            }

            let previewData = try rawPreviewData.map(open)
            let data: Data
            if let blobPath {
                if let blobData = BlobStorage.shared.load(path: blobPath, key: key) {
                    data = blobData
                } else if blobPath.hasSuffix(".enc"), FileManager.default.fileExists(atPath: blobPath) {
                    throw ExportReadError.decryptionFailed(id)
                } else if let previewData, !previewData.isEmpty {
                    data = previewData
                } else {
                    data = try open(rawData)
                }
            } else {
                data = try open(rawData)
            }

            let appName = try open(rawAppName)
            let customTitle = try rawCustomTitle.map(open)
            let decryptedAnchorJSON = try rawSourceAnchor.map(open)
            let sourceAnchor = SourceAnchor.fromJSON(decryptedAnchorJSON)
            let searchText = try open(rawSearchText)
            let representationData = try row.get(Col.clipboardRepresentations).map(open)

            return ExportRow(
                id: id,
                uniqueId: uniqueId,
                pasteboardType: type,
                itemType: itemType,
                data: data,
                previewData: previewData,
                representationData: representationData,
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
        } catch let err as ExportReadError {
            throw err
        } catch {
            log.error("Failed to convert row \(id) for export: \(error)")
            throw ExportReadError.rowDecodeFailed(id)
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
