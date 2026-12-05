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
    // MARK: - Lightweight Statistics Queries (avoid loading large blobs)

    func count(since timestamp: Int64) async -> Int {
        return await withReadDBAsync { db, table in
            let query = table.filter(Col.ts >= timestamp)
            return try db.scalar(query.count)
        } ?? 0
    }

    /// Fetch timestamps since the given unix timestamp (seconds).
    /// Only selects the `ts` column to keep memory stable.
    func fetchTimestamps(since timestamp: Int64) async -> [Int64] {
        guard !Task.isCancelled else { return [] }
        return await withReadDBAsync { db, table in
            let query = table
                .select(Col.ts)
                .filter(Col.ts >= timestamp)
                .order(Col.ts.desc)

            var results: [Int64] = []
            for row in try db.prepare(query) {
                results.append(try row.get(Col.ts))

                // Allow cooperative cancellation for very large datasets.
                if results.count % 2000 == 0, Task.isCancelled { break }
            }
            return results
        } ?? []
    }

    nonisolated func stablePendingUniqueId(for id: Int64) -> String {
        syncOnDBQueue {
            if let pending = pendingUniqueIdBackfill[id] {
                return pending
            }
            let newId = UUID().uuidString
            pendingUniqueIdBackfill[id] = newId
            return newId
        }
    }

    private nonisolated func existingPendingUniqueIds(for ids: [Int64]) -> [Int64: String] {
        syncOnDBQueue {
            var result: [Int64: String] = [:]
            result.reserveCapacity(ids.count)
            for id in ids {
                if let pending = pendingUniqueIdBackfill[id] {
                    result[id] = pending
                }
            }
            return result
        }
    }

    private nonisolated func removePendingUniqueIdIfMatching(id: Int64, uniqueId: String) {
        removePendingUniqueIdsIfMatching([id: uniqueId])
    }

    nonisolated func removePendingUniqueIdsIfMatching(_ uniqueIdsByRowId: [Int64: String]) {
        guard !uniqueIdsByRowId.isEmpty else { return }
        syncOnDBQueue {
            for (id, uniqueId) in uniqueIdsByRowId {
                guard pendingUniqueIdBackfill[id] == uniqueId else { continue }
                pendingUniqueIdBackfill.removeValue(forKey: id)
            }
        }
    }

    func backfillUniqueIdIfNeeded(id: Int64, uniqueId: String) {
        Task { [weak self] in
            guard let self else { return }
            let didUpdate = await self.withDBAsync {
                guard let db = self.db, let table = self.table else { return false }
                let query = table.filter(Col.id == id && Col.uniqueId == "")
                return try db.run(query.update(Col.uniqueId <- uniqueId)) > 0
            } ?? false

            if didUpdate {
                self.removePendingUniqueIdIfMatching(id: id, uniqueId: uniqueId)
            }
        }
    }

    nonisolated func scheduleReadPathMetadataBackfillIfNeeded() {
        let shouldSchedule = syncOnDBQueue { () -> Bool in
            guard !readPathMetadataBackfillScheduled else { return false }
            readPathMetadataBackfillScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        enqueueReadPathMetadataBackfillTask()
    }

    private nonisolated func enqueueReadPathMetadataBackfillTask() {
        Task.detached(priority: .utility) { [weak self] in
            await self?.performReadPathMetadataBackfill()
        }
    }

    private nonisolated func performReadPathMetadataBackfill() async {
        let batchSize = 200
        let maxUniqueRowsPerRun = 5_000
        var totalUniqueBackfilled = 0
        var shouldScheduleNextRun = false
        defer {
            let shouldSchedule = syncOnDBQueue { () -> Bool in
                readPathMetadataBackfillScheduled = false
                guard shouldScheduleNextRun else { return false }
                readPathMetadataBackfillScheduled = true
                return true
            }
            if shouldSchedule {
                enqueueReadPathMetadataBackfillTask()
            }
        }

        while !Task.isCancelled && totalUniqueBackfilled < maxUniqueRowsPerRun {
            let remainingLimit = max(1, min(batchSize, maxUniqueRowsPerRun - totalUniqueBackfilled))
            let updated = await withDBAsyncBackground {
                guard let db = self.db else { return 0 }
                let selectSQL = """
                    SELECT id
                    FROM ClipboardHistory
                    WHERE unique_id = ''
                    ORDER BY id ASC
                    LIMIT ?
                """
                let stmt = try db.prepare(selectSQL).bind(remainingLimit)
                var ids: [Int64] = []
                ids.reserveCapacity(batchSize)
                while let row = try stmt.failableNext() {
                    if let id = self.bindingToInt64(row[0]) {
                        ids.append(id)
                    }
                }
                guard !ids.isEmpty else { return 0 }

                let updateSQL = "UPDATE ClipboardHistory SET unique_id = ? WHERE id = ? AND unique_id = ''"
                let updateStmt = try db.prepare(updateSQL)
                let pendingUniqueIds = self.existingPendingUniqueIds(for: ids)
                var committedPendingUniqueIds: [Int64: String] = [:]
                committedPendingUniqueIds.reserveCapacity(pendingUniqueIds.count)
                var updated = 0
                try db.transaction {
                    for id in ids {
                        let pendingUniqueId = pendingUniqueIds[id]
                        let uniqueId = pendingUniqueId ?? UUID().uuidString
                        try updateStmt.run(uniqueId, id)
                        let changes = Int(db.changes)
                        if changes > 0 {
                            updated += changes
                            if let pendingUniqueId {
                                committedPendingUniqueIds[id] = pendingUniqueId
                            }
                        }
                    }
                }
                self.removePendingUniqueIdsIfMatching(committedPendingUniqueIds)
                return updated
            } ?? 0

            guard updated > 0 else { break }
            totalUniqueBackfilled += updated
            await Task.yield()
        }

        let fixedTemporary = await withDBAsyncBackground {
            guard let db = self.db else { return 0 }
            let sql = """
                UPDATE ClipboardHistory
                SET is_temporary = 0
                WHERE tag_id = ? AND is_temporary = 1
            """
            try db.run(sql, DeckTag.importantTagId)
            return Int(db.changes)
        } ?? 0

        shouldScheduleNextRun = !Task.isCancelled && totalUniqueBackfilled >= maxUniqueRowsPerRun

        if totalUniqueBackfilled > 0 || fixedTemporary > 0 {
            await log.info("Read-path metadata backfill completed: unique_id=\(totalUniqueBackfilled), temporary=\(fixedTemporary)")
        }
    }
    
    // Validate the same fields before recording search order as when building a list item.
    // Keep the preview as a SQLite blob until the row is actually displayed.
    nonisolated struct ClipboardRowFields: Sendable {
        let type: String
        let timestamp: Int64
        let id: Int64
        let appName: String
        let appPath: String
        let preview: Blob?
        let searchText: String
        let length: Int
        let tagId: Int
        let blobPath: String?
        let uniqueId: String
        let itemType: String

        init(_ row: Row) throws {
            type = try row.get(Col.type)
            timestamp = try row.get(Col.ts)
            id = try row.get(Col.id)
            appName = try row.get(Col.appName)
            appPath = try row.get(Col.appPath)
            preview = try row.get(SQLite.Expression<Blob?>(Col.previewData))
            searchText = try row.get(Col.searchText)
            length = try row.get(Col.length)
            tagId = try row.get(Col.tagId)
            blobPath = try row.get(Col.blobPath)
            uniqueId = try row.get(Col.uniqueId)
            itemType = try row.get(Col.itemType)
        }
    }

    private nonisolated struct DecodedClipboardRow: Sendable {
        let fields: ClipboardRowFields
        let pasteboardType: PasteboardType
        let itemType: ClipItemType?
        let data: Data
        let dataIsFull: Bool
        let previewData: Data?
        let searchText: String
        let textSample: ClipboardItem.DeferredTextSample?
        let preparedText: Bool
        let appName: String
        let customTitle: String?
        let sourceAnchor: String?
        let representations: Data?
        let hasRepresentations: Bool
        let isTemporary: Bool
        let receivedFromLAN: Bool
        let shouldDecrypt: Bool
        let storedIsEncrypted: Bool?
    }

    private nonisolated func decodeClipboardRow(
        _ row: Row, isEncrypted: Bool? = nil, loadFullData: Bool, securityMode: Bool,
        prepareText: Bool = false, decrypt: (Data) -> Data?
    ) -> DecodedClipboardRow? {
        do {
            let fields = try ClipboardRowFields(row)
            let pasteboardType = PasteboardType(fields.type)
            let rawData: Data
            do {
                rawData = try row.get(Col.data)
            } catch {
                // List mode selects listModeProjectedDataExpr (CASE ... AS data)
                rawData = (try? row.get(listModeProjectedDataExpr)) ?? Data()
            }
            let rawCustomTitle = (try? row.get(Col.customTitle)) ?? nil
            let rawSourceAnchor = (try? row.get(Col.sourceAnchor)) ?? nil
            let length = fields.length
            let tagId = fields.tagId
            let blobPath = fields.blobPath
            let rawIsTemporary = (try? row.get(Col.isTemporary)) ?? false
            let receivedFromLAN = (try? row.get(Col.receivedFromLan)) ?? false
            let storedIsEncrypted = try? row.get(Col.isEncrypted)
            let isTemporary = tagId == DeckTag.importantTagId ? false : rawIsTemporary

            let shouldDecrypt = isEncrypted ?? storedIsEncrypted ?? securityMode
            let decryptsFields = shouldDecrypt || securityMode
            func decodeData(_ data: Data) -> Data {
                decryptsFields ? (decrypt(data) ?? data) : data
            }
            func decodeString(_ string: String) -> String {
                guard decryptsFields, let data = Data(base64Encoded: string), let plaintext = decrypt(data),
                      let decoded = String(data: plaintext, encoding: .utf8) else { return string }
                return decoded
            }
            let previewData = fields.preview.map { decodeData(Data.fromDatatypeValue($0)) }
            let searchText = decodeString(fields.searchText)

            // IMPORTANT:
            // The history panel loads items with `loadFullData == false` (pagination).
            // Previously we decrypted & inlined the full `data` blob for every item regardless,
            // which caused memory to grow with scroll distance and spiked CPU during fast scrolling.
            // Here we keep only lightweight inline payloads and lazily fetch full data on demand.

            var inlineData = Data()
            var dataIsFull = loadFullData

            // Keep small payloads inline to avoid extra DB fetch for common items,
            // but never keep large payloads inline when loadFullData == false.
            let maxInlineBytesForNonImage: Int = 32 * 1024
            // File URL payloads are typically small (newline-separated paths), but keep a higher
            // ceiling to avoid breaking paste for multi-select file copies.
            let maxInlineBytesForFile: Int = 256 * 1024
            // If an image has no preview (e.g. very small images), keep a slightly larger inline
            // budget so the UI can still render a thumbnail without fetching.
            let maxInlineBytesForImageWithoutPreview: Int = 256 * 1024

            let itemType = ClipItemType(rawValue: fields.itemType)
            // With list-query data projection (large content returns X''), rawData is empty but content_length is still the original length.
            // Without special handling this would be misread as dataIsFull=true and block lazy loading of the real data.
            let projectedEmptyData = (!loadFullData && blobPath == nil && rawData.isEmpty && length > 0)

            if blobPath != nil {
                dataIsFull = false
                inlineData = previewData ?? Data()
            } else if loadFullData {
                inlineData = decodeData(rawData)
                dataIsFull = true
            } else if projectedEmptyData {
                // List-mode query projected `data` to an empty blob to avoid loading large payloads.
                // Keep preview for images; otherwise keep empty and rely on lazy-load when needed.
                if itemType == .image, let preview = previewData, !preview.isEmpty {
                    if pasteboardType == .fileURL {
                        // `public.file-url` data must be the URL string; a thumbnail cannot stand in or filePaths parsing fails (blank panel, cannot paste).
                        inlineData = decodeData(rawData)
                        dataIsFull = !rawData.isEmpty
                    } else {
                        inlineData = preview
                        dataIsFull = false
                    }
                } else {
                    inlineData = Data()
                    dataIsFull = false
                }
            } else if itemType == .image, let preview = previewData, !preview.isEmpty {
                // Image list mode: keep only the thumbnail inline, but fileURL still uses the path string as data; the thumbnail goes only via previewData.
                if pasteboardType == .fileURL {
                    inlineData = decodeData(rawData)
                    dataIsFull = true
                } else {
                    inlineData = preview
                    dataIsFull = false
                }
            } else {
                // Non-image list mode: inline only very small payloads; otherwise lazy-load.
                let maxInlineBytes = (itemType == .file) ? maxInlineBytesForFile : maxInlineBytesForNonImage

                if rawData.count <= maxInlineBytes || (itemType == .image && rawData.count <= maxInlineBytesForImageWithoutPreview) {
                    inlineData = decodeData(rawData)
                    dataIsFull = true
                } else {
                    inlineData = Data()
                    dataIsFull = false
                }
            }
            // A different byte count proves the payload cannot share the full search text.
            // File URLs and rows needing type inference keep the existing item-based preparation.
            let preparedText: Bool
            let textSample: ClipboardItem.DeferredTextSample?
            if prepareText, pasteboardType != .fileURL, let itemType,
               searchText.utf8.count > ClipboardItem.deferredSearchTextThreshold,
               inlineData.count != searchText.utf8.count {
                preparedText = true
                textSample = ClipboardItem.prepareDeferredText(.init(
                    text: searchText, resolveURL: pasteboardType == .string || itemType == .url,
                    imageOCRFilePrefix: itemType == .image ? "" : nil
                ))
            } else {
                preparedText = false
                textSample = nil
            }
            let listText = textSample.flatMap { inlineData.count == $0.head.utf8.count ? nil : $0.head } ?? searchText

            let representations = ((try? row.get(Col.clipboardRepresentations)) ?? nil).map(decodeData)
            return DecodedClipboardRow(
                fields: fields, pasteboardType: pasteboardType, itemType: itemType,
                data: inlineData, dataIsFull: dataIsFull, previewData: previewData,
                searchText: listText, textSample: textSample, preparedText: preparedText,
                appName: decodeString(fields.appName), customTitle: rawCustomTitle.map(decodeString),
                sourceAnchor: rawSourceAnchor.map(decodeString), representations: representations,
                hasRepresentations: representations == nil && (try? row.get(Col.hasClipboardRepresentations)) == true,
                isTemporary: isTemporary, receivedFromLAN: receivedFromLAN,
                shouldDecrypt: shouldDecrypt, storedIsEncrypted: storedIsEncrypted
            )
        } catch {
            log.error("Failed to convert row to ClipboardItem: \(error)")
            return nil
        }
    }

    func rowToClipboardItem(
        _ row: Row, isEncrypted: Bool? = nil, loadFullData: Bool = true,
        prepareListText: ((ClipboardItem, ClipboardItem.DeferredTextInput, @escaping () -> String?) -> Void)? = nil
    ) -> ClipboardItem? {
        guard let decoded = decodeClipboardRow(
            row, isEncrypted: isEncrypted, loadFullData: loadFullData,
            securityMode: DeckUserDefaults.securityModeEnabled,
            decrypt: { SecurityService.shared.decryptSilently($0) }
        ) else { return nil }
        return makeClipboardItem(decoded, loadFullData: loadFullData, prepareListText: prepareListText)
    }

    private func makeClipboardItem(
        _ decoded: DecodedClipboardRow, loadFullData: Bool = false,
        prepareListText: ((ClipboardItem, ClipboardItem.DeferredTextInput, @escaping () -> String?) -> Void)? = nil
    ) -> ClipboardItem {
        let fields = decoded.fields
        let id = fields.id
        let timestamp = fields.timestamp
        let resolvedUniqueId = fields.uniqueId.isEmpty ? stablePendingUniqueId(for: id) : fields.uniqueId
        let blobPath = fields.blobPath
        let shouldDecrypt = decoded.shouldDecrypt
        let fullBlob = loadFullData ? blobPath.flatMap { BlobStorage.shared.load(path: $0) } : nil
        let dataIsFull = fullBlob != nil || decoded.dataIsFull
        let item = ClipboardItem(
            pasteboardType: decoded.pasteboardType,
            data: fullBlob ?? decoded.data,
            previewData: decoded.previewData,
            timestamp: timestamp,
            appPath: fields.appPath,
            appName: decoded.appName,
            customTitle: decoded.customTitle,
            sourceAnchor: SourceAnchor.fromJSON(decoded.sourceAnchor),
            searchText: decoded.searchText,
            contentLength: fields.length,
            tagId: fields.tagId,
            isTemporary: decoded.isTemporary,
            receivedFromLAN: decoded.receivedFromLAN,
            id: id,
            uniqueId: resolvedUniqueId,
            blobPath: blobPath,
            dataIsFull: dataIsFull,
            itemType: decoded.itemType,
            representationData: decoded.representations
        )
        if !loadFullData, item.itemType == .image, item.pasteboardType != .fileURL,
           decoded.storedIsEncrypted == false, !shouldDecrypt,
           let previewData = decoded.previewData, !previewData.isEmpty, previewData.count <= 256 * 1024 {
            item.plaintextPreviewStorageGeneration = currentStorageGeneration
        }
        if decoded.representations == nil, decoded.hasRepresentations {
            item.setDeferredRepresentationDataLoader { [weak self] in
                self?.fetchRepresentations(for: id)
            }
        }

        let textInput = loadFullData || decoded.preparedText ? nil : item.deferredTextInput()
        if decoded.textSample != nil || textInput != nil {
            let expectedItem = (uniqueId: resolvedUniqueId, timestamp: timestamp, generation: currentStorageGeneration)
            let loadText: () -> String? = { [weak self] in
                self?.fetchSearchText(for: id, isEncrypted: shouldDecrypt, expectedItem: expectedItem)
            }
            if let sample = decoded.textSample {
                item.installDeferredText(sample, loader: loadText)
            } else if let textInput {
                if let prepareListText {
                    prepareListText(item, textInput, loadText)
                } else if let sample = ClipboardItem.prepareDeferredText(textInput) {
                    item.installDeferredText(sample, loader: loadText)
                }
            }
        }

        if !dataIsFull, blobPath == nil {
            item.setDeferredDataLoader { [weak self] in
                self?.fetchData(for: id, isEncrypted: shouldDecrypt)
            }
            if decoded.itemType == .image {
                let storage = dbPathLock.withLock { (path: currentDBPath, generation: snapshotSearchGeneration) }
                item.setHistoryImageDataLoader { [weak self] in
                    await self?.fetchHistoryImageData(for: id, uniqueId: resolvedUniqueId, timestamp: timestamp,
                                                      path: storage.path, generation: storage.generation)
                }
            }
        }

        return item
    }

    func mapRowsToClipboardItems(_ rows: [Row], loadFullData: Bool = false) async -> [ClipboardItem] {
        guard !Task.isCancelled else { return [] }
        return rows.compactMap { rowToClipboardItem($0, loadFullData: loadFullData) }
    }

    func fetchCapturedImageHistoryItem(
        id: Int64, uniqueId: String, storageGeneration: UInt64
    ) async -> ClipboardItem? {
        while !Task.isCancelled, currentStorageGeneration == storageGeneration {
            let securityMode = DeckUserDefaults.securityModeEnabled
            let row = await withReadDBAsync { @Sendable db, table -> Row? in
                guard self.currentStorageGeneration == storageGeneration else { return nil }
                // Keep the just-captured formats ready for an immediate paste.
                let query = self.listModeBaseQuery(table: table, includeRepresentations: true)
                    .filter(Col.id == id && Col.uniqueId == uniqueId)
                return try db.pluck(query)
            } ?? nil
            guard let row, currentStorageGeneration == storageGeneration else { return nil }
            if DeckUserDefaults.securityModeEnabled != securityMode { continue }
            if encryptionMigrationInProgress {
                return rowToClipboardItem(row, loadFullData: false)
            }

            // A capture can finish even after the panel's presentation is dismissed.
            let needsDecryption = securityMode || (try? row.get(Col.isEncrypted)) == true
            let key = needsDecryption ? await SecurityService.loadSearchKey() : nil
            guard currentStorageGeneration == storageGeneration else { return nil }
            let captured: DecodedClipboardRow?
            if canDecodeCapturedImageInline(row) {
                captured = decodeHistoryPresentationRow(row, securityMode: securityMode, key: key)
            } else {
                captured = await decodePresentationRows([row][...], securityMode: securityMode, key: key).first
            }
            guard currentStorageGeneration == storageGeneration else { return nil }
            // Encryption migration can replace the blob path while decoding is suspended.
            if DeckUserDefaults.securityModeEnabled != securityMode || encryptionMigrationInProgress { continue }
            guard let captured else { return nil }
            return makeClipboardItem(captured)
        }
        return nil
    }

    private nonisolated func canDecodeCapturedImageInline(_ row: Row) -> Bool {
        // Avoid a scheduling hop when the presentation payload is small.
        let inlineLimit = 64 * 1024
        guard (try? row.get(Col.type)) != PasteboardType.fileURL.rawValue,
              let data = try? row.get(SQLite.Expression<Blob>(listModeProjectedDataExpr)) else { return false }
        let previewBytes = (try? row.get(SQLite.Expression<Blob?>(Col.previewData)))?.bytes.count ?? 0
        let archiveBytes = (try? row.get(SQLite.Expression<Blob?>(Col.clipboardRepresentations)))?.bytes.count ?? 0
        let binaryBytes = data.bytes.count + previewBytes + archiveBytes
        guard binaryBytes <= inlineLimit else { return false }
        let textBytes = ((try? row.get(Col.searchText))?.utf8.count ?? 0)
            + ((try? row.get(Col.appName))?.utf8.count ?? 0)
            + ((try? row.get(Col.customTitle))?.utf8.count ?? 0)
            + ((try? row.get(Col.sourceAnchor))?.utf8.count ?? 0)
        return binaryBytes + textBytes <= inlineLimit
    }

    func preparePresentationItems(_ rows: [Row]) async -> [ClipboardItem]? {
        guard !Task.isCancelled else { return nil }
        guard !rows.isEmpty else { return [] }
        let securityMode = DeckUserDefaults.securityModeEnabled
        if securityMode || rows.contains(where: { (try? $0.get(Col.isEncrypted)) == true }) {
            let generation = currentStorageGeneration
            let keyScope = encryptedSearchCache.scope
            let key = await SecurityService.shared.loadPresentationKey()
            var items: [ClipboardItem] = []
            items.reserveCapacity(rows.count)
            var batchStart = rows.startIndex
            // Bound temporary plaintext for file rows and legacy rows that need item-based text handling.
            while batchStart < rows.endIndex {
                guard !Task.isCancelled, currentStorageGeneration == generation,
                      encryptedSearchCache.scope == keyScope else { return nil }
                let batchEnd = min(batchStart + 4, rows.endIndex)
                let batch = await decodePresentationRows(rows[batchStart..<batchEnd], securityMode: securityMode, key: key)
                guard !Task.isCancelled, currentStorageGeneration == generation,
                      encryptedSearchCache.scope == keyScope else { return nil }
                for row in batch {
                    items.append(makeClipboardItem(row))
                }
                batchStart = batchEnd
            }
            return DeckUserDefaults.securityModeEnabled == securityMode ? items : nil
        }

        var pending: [(item: ClipboardItem, input: ClipboardItem.DeferredTextInput, load: () -> String?)] = []
        let items = rows.compactMap { row -> ClipboardItem? in
            // This page was already checked for encrypted rows.
            guard let decoded = decodeClipboardRow(row, loadFullData: false, securityMode: false,
                                                    decrypt: { _ in nil }) else { return nil }
            return makeClipboardItem(decoded) { item, input, load in
                pending.append((item, input, load))
            }
        }
        guard !pending.isEmpty else { return items }
        let samples = await Self.prepareListTextSamples(pending.map(\.input))
        guard !Task.isCancelled, DeckUserDefaults.securityModeEnabled == securityMode else { return nil }
        for (request, sample) in zip(pending, samples) {
            if let sample { request.item.installDeferredText(sample, loader: request.load) }
        }
        return items
    }

    @concurrent
    private nonisolated func decodePresentationRows(
        _ rows: ArraySlice<Row>, securityMode: Bool, key: SymmetricKey?
    ) async -> [DecodedClipboardRow] {
        var decoded: [DecodedClipboardRow] = []
        decoded.reserveCapacity(rows.count)
        for row in rows {
            guard !Task.isCancelled else { return [] }
            if let item = decodeHistoryPresentationRow(row, securityMode: securityMode, key: key) {
                decoded.append(item)
            }
        }
        return decoded
    }

    private nonisolated func decodeHistoryPresentationRow(
        _ row: Row, securityMode: Bool, key: SymmetricKey?
    ) -> DecodedClipboardRow? {
        decodeClipboardRow(row, loadFullData: false, securityMode: securityMode, prepareText: true) { data in
            guard let key else { return nil }
            return SecurityService.decryptWithKeySilently(data, using: key)
        }
    }

    @concurrent
    private nonisolated static func prepareListTextSamples(
        _ inputs: [ClipboardItem.DeferredTextInput]
    ) async -> [ClipboardItem.DeferredTextSample?] {
        var samples: [ClipboardItem.DeferredTextSample?] = []
        samples.reserveCapacity(inputs.count)
        for input in inputs {
            guard !Task.isCancelled else { return [] }
            samples.append(ClipboardItem.prepareDeferredText(input))
        }
        return samples
    }
}
