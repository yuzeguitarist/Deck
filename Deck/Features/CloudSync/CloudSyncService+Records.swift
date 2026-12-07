// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CloudKit
import Foundation

extension CloudSyncService {
    func createRecord(from item: ClipboardItem) async throws -> (record: CKRecord, tempFileURLs: [URL]) {
        let safeUniqueId = await DeckSQLManager.shared.ensureNonEmptyUniqueId(for: item)
        let recordID = CKRecord.ID(recordName: safeUniqueId)
        let record = CKRecord(recordType: recordType, recordID: recordID)
        var tempFileURLs: [URL] = []

        let fullData: Data
        let typeStringForRecord: String
        if item.pasteboardType == .fileURL {
            let resolved = item.resolvedData() ?? item.data
            guard resolved != item.data, !resolved.isEmpty else {
                throw CloudSyncError.fileURLNotSyncable
            }
            fullData = resolved
            if item.itemType == .image {
                typeStringForRecord = item.imagePasteboardType.rawValue
            } else {
                typeStringForRecord = item.pasteboardType.rawValue
            }
        } else {
            fullData = item.resolvedData() ?? item.data
            typeStringForRecord = item.pasteboardType.rawValue
        }
        
        let dataToStore: Data
        let previewToStore: Data?
        let searchTextToStore: String
        let customTitleToStore: String?
        let sourceAnchorToStore: String?
        let appPathForRecord: String
        let appNameForRecord: String
        let encryptAppMeta: Bool
        
        if DeckUserDefaults.iCloudEncryptionEnabled {
            guard let encryptedData = encryptForCloud(fullData) else {
                throw CloudSyncError.encryptionFailed
            }
            dataToStore = encryptedData
            
            if let preview = item.previewData, !preview.isEmpty {
                if let enc = encryptForCloud(preview) {
                    previewToStore = enc
                } else {
                    await log.warn("iCloud sync: preview encryption failed; omitting preview to avoid plaintext leak")
                    previewToStore = nil
                }
            } else {
                previewToStore = nil
            }
            
            if let searchData = item.searchText.data(using: .utf8) {
                if let encryptedSearch = encryptForCloud(searchData) {
                    searchTextToStore = encryptedSearch.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: searchText encryption failed; omitting to avoid plaintext leak")
                    searchTextToStore = ""
                }
            } else {
                searchTextToStore = ""
            }

            if let customTitle = item.customTitle,
               let titleData = customTitle.data(using: .utf8) {
                if let encryptedTitle = encryptForCloud(titleData) {
                    customTitleToStore = encryptedTitle.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: customTitle encryption failed; omitting to avoid plaintext leak")
                    customTitleToStore = nil
                }
            } else {
                customTitleToStore = nil
            }

            if let anchorString = item.sourceAnchor?.toJSON() {
                guard let anchorData = anchorString.data(using: .utf8),
                      let encryptedAnchor = encryptForCloud(anchorData) else {
                    throw CloudSyncError.encryptionFailed
                }
                sourceAnchorToStore = encryptedAnchor.base64EncodedString()
            } else {
                sourceAnchorToStore = nil
            }

            // appPath / appName: like preview and searchText, cleared with a log entry if encryption fails; never upload plaintext.
            if item.appPath.isEmpty {
                appPathForRecord = ""
            } else if let pathBytes = item.appPath.data(using: .utf8) {
                if let encPath = encryptForCloud(pathBytes) {
                    appPathForRecord = encPath.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: appPath encryption failed; omitting to avoid plaintext leak")
                    appPathForRecord = ""
                }
            } else {
                await log.warn("iCloud sync: appPath is not valid UTF-8; omitting to avoid plaintext leak")
                appPathForRecord = ""
            }

            if item.appName.isEmpty {
                appNameForRecord = ""
            } else if let nameBytes = item.appName.data(using: .utf8) {
                if let encName = encryptForCloud(nameBytes) {
                    appNameForRecord = encName.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: appName encryption failed; omitting to avoid plaintext leak")
                    appNameForRecord = ""
                }
            } else {
                await log.warn("iCloud sync: appName is not valid UTF-8; omitting to avoid plaintext leak")
                appNameForRecord = ""
            }

            // With iCloud encryption on, these two are either empty or Base64 ciphertext; the receiver always decrypts per encryptAppMeta, avoiding a half-encrypted OR flag.
            encryptAppMeta = true
        } else {
            dataToStore = fullData
            previewToStore = item.previewData
            searchTextToStore = item.searchText
            customTitleToStore = item.customTitle
            sourceAnchorToStore = item.sourceAnchor?.toJSON()
            appPathForRecord = item.appPath
            appNameForRecord = item.appName
            encryptAppMeta = false
        }
        
        record["uniqueId"] = safeUniqueId
        record["type"] = typeStringForRecord
        record["itemType"] = item.itemType.rawValue
        record["timestamp"] = item.timestamp
        record["appPath"] = appPathForRecord
        record["appName"] = appNameForRecord
        record["encryptAppMeta"] = encryptAppMeta as NSNumber
        record["searchText"] = searchTextToStore
        record["customTitle"] = customTitleToStore
        if let sourceAnchorToStore {
            record["sourceAnchor"] = sourceAnchorToStore
        }
        record["contentLength"] = item.contentLength
        record["tagId"] = item.tagId
        record["isTemporary"] = item.isTemporary
        record["deviceId"] = deviceId
        record["isEncrypted"] = DeckUserDefaults.iCloudEncryptionEnabled
        
        if dataToStore.count > 100_000 {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
            try dataToStore.write(to: tempURL)
            record["dataAsset"] = CKAsset(fileURL: tempURL)
            tempFileURLs.append(tempURL)
        } else {
            record["data"] = dataToStore
        }
        
        if let preview = previewToStore {
            record["previewData"] = preview
        }
        
        return (record: record, tempFileURLs: tempFileURLs)
    }

    func processRemoteChanges(records: [CKRecord], deletedIDs: [CKRecord.ID]) async {
        // Process deletions first to avoid flicker/duplication.
        for recordID in deletedIDs {
            _ = await DeckDataStore.shared.deleteItemByUniqueId(recordID.recordName, shouldSyncToCloud: false)
        }
        
        for record in records {
            // Skip records from this device to avoid sync loops.
            if let recordDeviceId = record["deviceId"] as? String,
               recordDeviceId == deviceId {
                continue
            }
            
            guard let item = try? createItem(from: record) else {
                continue
            }
            
            if let existing = await DeckDataStore.shared.fetchItem(uniqueId: item.uniqueId, loadFullData: false),
               let existingId = existing.id {
                let shouldMoveToTop = item.timestamp > existing.timestamp
                mergeLocalMetadataIfNeeded(incoming: item, existing: existing)
                item.id = existingId
                if existing.hasRepresentationData {
                    item.setDeferredRepresentationDataLoader {
                        DeckSQLManager.shared.fetchRepresentations(for: existingId)
                    }
                }
                await DeckSQLManager.shared.update(id: existingId, item: item)
                
                await MainActor.run {
                    let dataStore = DeckDataStore.shared
                    if let idx = dataStore.items.firstIndex(where: { $0.uniqueId == item.uniqueId }) {
                        dataStore.items[idx] = item
                        if shouldMoveToTop {
                            dataStore.moveItemToFirst(item)
                        }
                    }
                }
            } else {
                await MainActor.run {
                    DeckDataStore.shared.insertItem(item, shouldSyncToCloud: false)
                }
            }
        }
    }

    /// Keep user-managed metadata when cloud payload is less specific.
    /// Example: remote `tagId = -1` should not wipe a local manual tag.
    private func mergeLocalMetadataIfNeeded(incoming item: ClipboardItem, existing: ClipboardItem) {
        if item.tagId == -1, existing.tagId != -1 {
            item.tagId = existing.tagId
        }
        if item.tagId == DeckTag.importantTagId {
            item.isTemporary = false
        }
    }

    private func createItem(from record: CKRecord) throws -> ClipboardItem {
        let uniqueId = record["uniqueId"] as? String ?? record.recordID.recordName
        let typeString = record["type"] as? String ?? PasteboardType.string.rawValue
        var appPath = record["appPath"] as? String ?? ""
        var appName = record["appName"] as? String ?? ""
        var customTitle = record["customTitle"] as? String
        func int64Value(_ value: Any?) -> Int64? {
            if let value = value as? Int64 { return value }
            if let value = value as? Int { return Int64(value) }
            if let value = value as? NSNumber { return value.int64Value }
            return nil
        }
        func intValue(_ value: Any?) -> Int? {
            if let value = value as? Int { return value }
            if let value = value as? Int64 { return Int(value) }
            if let value = value as? NSNumber { return value.intValue }
            return nil
        }
        let timestamp = int64Value(record["timestamp"]) ?? Int64(Date().timeIntervalSince1970)
        let contentLength = intValue(record["contentLength"]) ?? 0
        let tagId = intValue(record["tagId"]) ?? -1
        let isTemporary = record["isTemporary"] as? Bool ?? false
        let isEncrypted = record["isEncrypted"] as? Bool ?? false
        let encryptAppMeta = record["encryptAppMeta"] as? Bool ?? false
        
        var data: Data
        if let asset = record["dataAsset"] as? CKAsset,
           let assetURL = asset.fileURL {
            let attrs = try FileManager.default.attributesOfItem(atPath: assetURL.path)
            let assetSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if assetSize <= 0 || assetSize > maxIncomingAssetBytes {
                throw CloudSyncError.cloudPayloadTooLarge(assetSize)
            }
            data = try Data(contentsOf: assetURL, options: [.mappedIfSafe])
        } else if let directData = record["data"] as? Data {
            let contentLength = record["contentLength"] as? Int ?? directData.count
            let maxSize = max(contentLength, directData.count)
            if maxSize > maxIncomingDirectBytes {
                throw CloudSyncError.cloudPayloadTooLarge(maxSize)
            }
            data = directData
        } else {
            throw CloudSyncError.recordNotFound
        }
        
        var previewData = record["previewData"] as? Data
        if let previewBytes = previewData, previewBytes.count > maxIncomingPreviewBytes {
            previewData = nil
        }
        var searchText = record["searchText"] as? String ?? ""
        if searchText.count > maxIncomingSearchTextChars {
            searchText = isEncrypted ? "" : String(searchText.prefix(maxIncomingSearchTextChars))
        }
        var sourceAnchorString = record["sourceAnchor"] as? String
        
        if isEncrypted {
            guard let decryptedData = decryptFromCloud(data) else {
                throw CloudSyncError.decryptionFailed
            }
            data = decryptedData
            
            previewData = previewData.flatMap { decryptFromCloud($0) }
            if let previewBytes = previewData, previewBytes.count > maxIncomingPreviewBytes {
                previewData = nil
            }
            
            if !searchText.isEmpty,
               let searchData = Data(base64Encoded: searchText),
               let decryptedSearch = decryptFromCloud(searchData),
               let decryptedString = String(data: decryptedSearch, encoding: .utf8) {
                if decryptedString.count > maxIncomingSearchTextChars {
                    searchText = String(decryptedString.prefix(maxIncomingSearchTextChars))
                } else {
                    searchText = decryptedString
                }
            }

            if let encodedTitle = customTitle,
               let titleData = Data(base64Encoded: encodedTitle),
               let decryptedTitle = decryptFromCloud(titleData),
               let decodedTitle = String(data: decryptedTitle, encoding: .utf8) {
                customTitle = decodedTitle
            }

            if let encodedAnchor = sourceAnchorString,
               let anchorData = Data(base64Encoded: encodedAnchor),
               let decryptedAnchor = decryptFromCloud(anchorData),
               let decoded = String(data: decryptedAnchor, encoding: .utf8) {
                sourceAnchorString = decoded
            }
        }

        if isEncrypted, encryptAppMeta {
            if let pathB64 = Data(base64Encoded: appPath),
               let decPath = decryptFromCloud(pathB64),
               let s = String(data: decPath, encoding: .utf8) {
                appPath = s
            }
            if let nameB64 = Data(base64Encoded: appName),
               let decName = decryptFromCloud(nameB64),
               let s = String(data: decName, encoding: .utf8) {
                appName = s
            }
        }

        let sourceAnchor = SourceAnchor.fromJSON(sourceAnchorString)
        
        return ClipboardItem(
            pasteboardType: PasteboardType(rawValue: typeString),
            data: data,
            previewData: previewData,
            timestamp: timestamp,
            appPath: appPath,
            appName: appName,
            customTitle: customTitle,
            sourceAnchor: sourceAnchor,
            searchText: searchText,
            contentLength: contentLength,
            tagId: tagId,
            isTemporary: isTemporary,
            id: nil,
            uniqueId: uniqueId,
            blobPath: nil
        )
    }

    // MARK: - Encryption
    
    private func encryptForCloud(_ data: Data) -> Data? {
        return SecurityService.shared.encrypt(data)
    }

    private func decryptFromCloud(_ data: Data) -> Data? {
        return SecurityService.shared.decrypt(data)
    }
}
