// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3
import CryptoKit

// MARK: - Encryption Helpers

extension DeckSQLManager {
    /// What the columns of an item hold that security mode encrypts.
    struct SealedColumns {
        let data: Data
        let previewData: Data?
        let representationData: Data?
        let searchText: String
        let appName: String
        let customTitle: String?
        let sourceAnchor: String?
    }

    /// Nil if anything cannot be sealed: then nothing is saved.
    func sealedColumns(
        of item: ClipboardItem, data: Data, previewData: Data?, representationData: Data?, cipher: HistoryCipher
    ) -> SealedColumns? {
        let customTitle = ClipboardItem.normalizedCustomTitle(item.customTitle)
        let sourceAnchor = item.sourceAnchor?.toJSON()
        guard let sealedData = cipher.seal(data), let searchText = cipher.seal(item.searchText), let appName = cipher.seal(item.appName) else {
            log.error("Security mode enabled but encryption failed; rejecting plaintext write")
            return nil
        }
        let sealed = SealedColumns(
            data: sealedData, previewData: previewData.flatMap { cipher.seal($0) },
            representationData: representationData.flatMap { cipher.seal($0) }, searchText: searchText, appName: appName,
            customTitle: customTitle.flatMap { cipher.seal($0) }, sourceAnchor: sourceAnchor.flatMap { cipher.seal($0) }
        )
        guard (sealed.previewData == nil) == (previewData == nil), (sealed.representationData == nil) == (representationData == nil),
              (sealed.customTitle == nil) == (customTitle == nil), (sealed.sourceAnchor == nil) == (sourceAnchor == nil) else { return nil }
        return sealed
    }

    nonisolated func encryptDataForMigration(_ data: Data, using key: SymmetricKey) -> Data? {
        SecurityService.encryptWithKey(data, using: key)
    }

    nonisolated func decryptDataForMigration(_ data: Data, using key: SymmetricKey) -> Data? {
        if data.isEmpty { return data }
        return SecurityService.decryptWithKey(data, using: key)
    }

    nonisolated func encryptStringForMigration(_ string: String, using key: SymmetricKey) -> String? {
        guard let data = string.data(using: .utf8),
              let encrypted = SecurityService.encryptWithKey(data, using: key) else {
            return nil
        }
        return encrypted.base64EncodedString()
    }

    nonisolated func decryptStringForMigration(_ string: String, using key: SymmetricKey) -> String? {
        if string.isEmpty { return "" }
        guard let data = Data(base64Encoded: string),
              let decrypted = SecurityService.decryptWithKey(data, using: key) else {
            return nil
        }
        return String(data: decrypted, encoding: .utf8)
    }

    // MARK: - Search Cache Helpers

    nonisolated var encryptedSearchScope: UInt64? {
        DeckUserDefaults.securityModeEnabled ? encryptedSearchCache.scope : nil
    }

    nonisolated func isEncryptedSearchScopeCurrent(_ scope: UInt64?) -> Bool {
        guard let scope else { return true }
        return scope == encryptedSearchScope
    }

    /// Build a lightweight, decrypted search snapshot for off-main fuzzy/mixed ranking.
    ///
    /// In security mode, rows store `search_text`, `app_name`, and `custom_title`
    /// encrypted, so ranking raw SQL rows would compare against Base64 ciphertext and
    /// make fuzzy/mixed search look empty. This mirrors `items(from:)`'s
    /// lightweight-field decryption without materializing payload blobs.
    func searchSnapshots(from rows: [Row]) async -> [SearchSnapshot] {
        let securityMode = DeckUserDefaults.securityModeEnabled
        func isSealed(_ row: Row) -> Bool { securityMode || (try? row.get(Col.isEncrypted)) == true }
        let key = rows.contains(where: isSealed) ? await SecurityService.loadKey() : nil
        return rows.compactMap { searchSnapshot(from: $0, isSealed: isSealed($0), key: key) }
    }

    private func searchSnapshot(from row: Row, isSealed: Bool, key: SymmetricKey?) -> SearchSnapshot? {
        func open(_ text: String) -> String? { HistoryCipher.open(text, isSealed: isSealed, with: key) }
        do {
            let id = try row.get(Col.id)
            let timestamp = try row.get(Col.ts)
            let uniqueId = try row.get(Col.uniqueId)
            guard let searchText = open(try row.get(Col.searchText)), let appName = open(try row.get(Col.appName)) else { return nil }
            let customTitle = ((try? row.get(Col.customTitle)) ?? nil).flatMap(open)?.trimmingCharacters(in: .whitespacesAndNewlines)

            let appPath = (try? row.get(Col.appPath)) ?? ""
            let itemType = (try? row.get(Col.itemType)) ?? ""
            let pasteboardType = (try? row.get(Col.type)) ?? ""
            let tagId = (try? row.get(Col.tagId)) ?? -1
            let receivedFromLAN = (try? row.get(Col.receivedFromLan)) ?? false

            return SearchSnapshot(
                uniqueId: uniqueId,
                rowId: id,
                timestamp: timestamp,
                title: customTitle ?? "",
                text: searchText,
                appName: appName,
                appPath: appPath,
                itemType: itemType,
                pasteboardType: pasteboardType,
                tagId: tagId,
                receivedFromLAN: receivedFromLAN
            )
        } catch {
            log.error("Failed to build search snapshot: \(error)")
            return nil
        }
    }

    /// Invalidates cached search entries for `ids`, or all entries when nil.
    nonisolated func invalidateSearchCache(ids: [Int64]? = nil) {
        encryptedSearchCache.invalidate(ids: ids)
    }

    func clearSearchCache(revokingEncryptedSearch: Bool = false) {
        encryptedSearchCache.invalidate(revokingScope: revokingEncryptedSearch)
        dbReadQueue.async { [weak self] in
            self?.completedLiteralSearch = nil
            self?.readerDistinctApps = nil
        }
    }

    /// Drop pages the writer faulted during semantic search or a keyword/fuzzy
    /// full-table scan, then put the 128MB ceiling back.
    func bounceWriterMap() async {
        try? await asyncOnDBQueue {
            guard let db = self.db else { return }
            _ = try? db.run("PRAGMA mmap_size = 0")
            _ = try? db.run("PRAGMA mmap_size = 134217728")
            _ = sqlite3_db_release_memory(db.handle)
            _ = try? db.run("PRAGMA shrink_memory")
        }
    }

    func shrinkMemory() async {
        _ = await withDBAsyncBackground {
            guard let db = self.db else { return false }
            _ = sqlite3_db_release_memory(db.handle)
            try db.run("PRAGMA shrink_memory")
            return true
        }
        // Drop the reader's faulted map after a query, then restore the same
        // 128MB ceiling. Steady-state mmap limit is unchanged.
        try? await asyncOnDBReadQueue {
            guard let readerDb = self.readerDb else { return }
            _ = try? readerDb.run("PRAGMA mmap_size = 0")
            _ = try? readerDb.run("PRAGMA mmap_size = 134217728")
            _ = sqlite3_db_release_memory(readerDb.handle)
            _ = try? readerDb.run("PRAGMA shrink_memory")
        }
        await releaseVectorReader()
    }
}
