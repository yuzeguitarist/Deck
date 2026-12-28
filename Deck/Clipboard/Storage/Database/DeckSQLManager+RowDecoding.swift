// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import CryptoKit

extension DeckSQLManager: ClipboardItemStorageHost {
    nonisolated func currentItemStorageBinding() -> ClipboardStorageBinding {
        dbPathLock.withLock {
            if let existing = cachedStorageBinding,
               existing.dbPath == currentDBPath,
               existing.snapshotGeneration == snapshotSearchGeneration,
               existing.storageGeneration == storageGeneration {
                return existing
            }
            let binding = ClipboardStorageBinding(
                host: self,
                dbPath: currentDBPath,
                snapshotGeneration: snapshotSearchGeneration,
                storageGeneration: storageGeneration
            )
            cachedStorageBinding = binding
            return binding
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
        let previewLength: Int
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
            if let len = try? row.get(Col.previewDataLength) {
                preview = nil
                previewLength = len
            } else {
                let rawPreview = try row.get(Col.previewDataBlob)
                preview = rawPreview
                previewLength = rawPreview?.bytes.count ?? 0
            }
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

    /// Nil without the key of an encrypted row. As an item, what is stored would be shown, and encrypted once more when saved.
    private nonisolated func decodeClipboardRow(
        _ row: Row, loadFullData: Bool, securityMode: Bool,
        prepareText: Bool = false, key: SymmetricKey?
    ) -> DecodedClipboardRow? {
        guard key != nil || (try? row.get(Col.isEncrypted)) != true else { return nil }
        func decrypt(_ data: Data) -> Data? {
            key.flatMap { SecurityService.decryptWithKeySilently(data, using: $0) }
        }
        do {
            let fields = try ClipboardRowFields(row)
            let pasteboardType = PasteboardType(fields.type)
            let rawData: Data
            if loadFullData {
                if let data = try? row.get(Col.data) {
                    rawData = data
                } else if let blob = try? row.get(Self.listModeProjectedDataBlobExpr), !blob.bytes.isEmpty {
                    rawData = Data(blob.bytes)
                } else {
                    rawData = Data()
                }
            } else {
                // List mode selects listModeProjectedDataExpr (CASE ... AS data). Read it first
                // to avoid throwing/catching QueryError.noSuchColumn on every single list row.
                if let blob = try? row.get(Self.listModeProjectedDataBlobExpr) {
                    rawData = blob.bytes.isEmpty ? Data() : Data(blob.bytes)
                } else {
                    rawData = (try? row.get(Col.data)) ?? Data()
                }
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

            let shouldDecrypt = storedIsEncrypted ?? securityMode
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

            let itemType = ClipItemType(rawValue: fields.itemType)
            let hasStoredPreview = fields.previewLength > 0
            // With list-query data projection (large content and non-fileURL images return X''),
            // rawData is empty while content_length holds the original length.
            let projectedEmptyData = (!loadFullData && blobPath == nil && rawData.isEmpty && length > 0)

            if blobPath != nil {
                dataIsFull = false
                inlineData = Data()
            } else if loadFullData {
                inlineData = decodeData(rawData)
                dataIsFull = true
            } else if itemType == .image && pasteboardType != .fileURL {
                // Metadata-only sliding window: never retain image bytes or previewData inline on list rows.
                // Visible cards hydrate on demand via `readPreviewData(forItemId:)` / `fetchHistoryImageData`.
                inlineData = Data()
                dataIsFull = false
            } else if projectedEmptyData {
                if itemType == .image && pasteboardType == .fileURL {
                    inlineData = decodeData(rawData)
                    dataIsFull = !rawData.isEmpty
                } else {
                    inlineData = Data()
                    dataIsFull = false
                }
            } else if itemType == .image && pasteboardType == .fileURL {
                inlineData = decodeData(rawData)
                dataIsFull = true
            } else {
                // Non-image list mode: inline only small payloads; otherwise lazy-load.
                let maxInlineBytes = (itemType == .file) ? maxInlineBytesForFile : maxInlineBytesForNonImage

                if rawData.count <= maxInlineBytes {
                    inlineData = decodeData(rawData)
                    dataIsFull = true
                } else {
                    inlineData = Data()
                    dataIsFull = false
                }
            }
            _ = hasStoredPreview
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

            let representations: Data?
            let hasRepresentations: Bool
            if !loadFullData, let hasReps = try? row.get(Col.hasClipboardRepresentations) {
                representations = nil
                hasRepresentations = hasReps
            } else {
                representations = ((try? row.get(Col.clipboardRepresentations)) ?? nil).map(decodeData)
                hasRepresentations = representations == nil && (try? row.get(Col.hasClipboardRepresentations)) == true
            }
            return DecodedClipboardRow(
                fields: fields, pasteboardType: pasteboardType, itemType: itemType,
                data: inlineData, dataIsFull: dataIsFull, previewData: previewData,
                searchText: listText, textSample: textSample, preparedText: preparedText,
                appName: decodeString(fields.appName), customTitle: rawCustomTitle.map(decodeString),
                sourceAnchor: rawSourceAnchor.map(decodeString), representations: representations,
                hasRepresentations: hasRepresentations,
                isTemporary: isTemporary, receivedFromLAN: receivedFromLAN,
                shouldDecrypt: shouldDecrypt, storedIsEncrypted: storedIsEncrypted
            )
        } catch {
            log.error("Failed to convert row to ClipboardItem: \(error)")
            return nil
        }
    }

    /// Nil if some rows are encrypted and Deck may not have the key.
    func items(from rows: [Row], loadFullData: Bool = false) async -> [ClipboardItem]? {
        guard !rows.isEmpty, !Task.isCancelled else { return [] }
        let securityMode = DeckUserDefaults.securityModeEnabled
        var key: SymmetricKey?
        if securityMode || rows.contains(where: { (try? $0.get(Col.isEncrypted)) == true }) {
            key = await SecurityService.loadKey()
            guard key != nil else { return nil }
        }
        return rows.compactMap { row in
            decodeClipboardRow(row, loadFullData: loadFullData, securityMode: securityMode, key: key).map {
                makeClipboardItem($0, loadFullData: loadFullData, key: key)
            }
        }
    }

    private func makeClipboardItem(
        _ decoded: DecodedClipboardRow, loadFullData: Bool = false, key: SymmetricKey? = nil,
        prepareListText: ((ClipboardItem, ClipboardItem.DeferredTextInput, @escaping () -> String?) -> Void)? = nil
    ) -> ClipboardItem {
        let fields = decoded.fields
        let id = fields.id
        let timestamp = fields.timestamp
        let resolvedUniqueId = fields.uniqueId.isEmpty ? stablePendingUniqueId(for: id) : fields.uniqueId
        let blobPath = fields.blobPath
        let shouldDecrypt = decoded.shouldDecrypt
        let fullBlob = loadFullData ? blobPath.flatMap { BlobStorage.shared.load(path: $0, key: key) } : nil
        let dataIsFull = fullBlob != nil || decoded.dataIsFull
        let item = ClipboardItem(
            pasteboardType: decoded.pasteboardType,
            data: fullBlob ?? decoded.data,
            previewData: decoded.previewData,
            hasStoredPreviewData: fields.previewLength > 0,
            timestamp: timestamp,
            appPath: SyncSource(name: decoded.appName, path: fields.appPath).displayPath,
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
        let hasPlaintextPreviewGen = !loadFullData
            && item.itemType == .image
            && item.pasteboardType != .fileURL
            && decoded.storedIsEncrypted == false
            && !shouldDecrypt
            && fields.previewLength > 0
            && fields.previewLength <= 256 * 1024
        let hasDeferredReps = decoded.representations == nil && decoded.hasRepresentations
        let hasDeferredFull = !dataIsFull && blobPath == nil
        if fields.previewLength > 0 || hasPlaintextPreviewGen || hasDeferredReps || hasDeferredFull {
            item.attachStorageBinding(
                currentItemStorageBinding(),
                hasPreview: fields.previewLength > 0,
                hasPlaintextPreviewGeneration: hasPlaintextPreviewGen,
                hasDeferredRepresentations: hasDeferredReps,
                hasDeferredFullData: hasDeferredFull,
                isEncrypted: shouldDecrypt
            )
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

        return item
    }

    func mapRowsToClipboardItems(_ rows: [Row], loadFullData: Bool = false) async -> [ClipboardItem] {
        await items(from: rows, loadFullData: loadFullData) ?? []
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
                return await items(from: [row])?.first
            }

            // A capture can finish even after the panel's presentation is dismissed.
            let needsDecryption = securityMode || (try? row.get(Col.isEncrypted)) == true
            let key = needsDecryption ? await SecurityService.loadKey() : nil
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
              let data = try? row.get(Self.listModeProjectedDataBlobExpr) else { return false }
        let previewBytes = (try? row.get(Col.previewDataLength))
            ?? (try? row.get(Col.previewDataBlob))?.bytes.count
            ?? 0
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
            // Without security mode, some rows may still be encrypted.
            let key = securityMode ? await SecurityService.prepareKey()?.key : await SecurityService.loadKey()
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
                                                    key: nil) else { return nil }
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
        decodeClipboardRow(row, loadFullData: false, securityMode: securityMode, prepareText: true, key: key)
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
