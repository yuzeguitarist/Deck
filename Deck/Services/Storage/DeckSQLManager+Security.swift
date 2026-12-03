// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3
import Darwin
import Accelerate
import CryptoKit
import os.lock

// MARK: - Encryption Helpers
//  Security-mode encryption/decryption:
//  - Encrypted columns: data, search_text, app_name, custom_title, embedding
//  - Cipher: SecurityService (AES-256-GCM, key in Keychain)
//  - On encryption failure return nil and notify the user rather than write plaintext

extension DeckSQLManager {
    /// Encrypts binary data (data and embedding columns).
    /// - Returns: Encrypted data in security mode, original data otherwise; nil on failure.
    func encryptData(_ data: Data) -> Data? {
        guard DeckUserDefaults.securityModeEnabled else { return data }
        guard let encrypted = SecurityService.shared.encrypt(data) else {
            log.error("Security mode enabled but data encryption failed; rejecting plaintext write")
            notifyEncryptionFailureIfNeeded()
            return nil
        }
        return encrypted
    }
    
    /// Decrypts binary data (data and embedding columns).
    /// - Returns: Decrypted data in security mode, original data otherwise.
    func decryptData(_ data: Data, force: Bool = false) -> Data {
        guard force || DeckUserDefaults.securityModeEnabled else { return data }
        // This is intentionally tolerant: several read paths call it while the
        // database can contain mixed plaintext/encrypted rows (startup,
        // security-mode migration windows, legacy rows). A failed probe falls
        // back to the original payload, so it should not be logged as ERROR.
        return SecurityService.shared.decryptSilently(data) ?? data
    }
    
    /// Encrypts a string (search_text, app_name, custom_title columns).
    /// - Returns: Base64-encoded ciphertext in security mode, original string otherwise; nil on failure.
    func encryptString(_ string: String) -> String? {
        guard DeckUserDefaults.securityModeEnabled else { return string }
        guard let data = string.data(using: .utf8) else {
            log.error("Security mode enabled but string encoding failed; rejecting plaintext write")
            notifyEncryptionFailureIfNeeded()
            return nil
        }
        guard let encrypted = SecurityService.shared.encrypt(data) else {
            log.error("Security mode enabled but string encryption failed; rejecting plaintext write")
            notifyEncryptionFailureIfNeeded()
            return nil
        }
        return encrypted.base64EncodedString()
    }
    
    /// Decrypts a string (search_text, app_name, custom_title columns).
    /// - Returns: Decrypted string in security mode, original string otherwise.
    func decryptString(_ string: String, force: Bool = false) -> String {
        guard force || DeckUserDefaults.securityModeEnabled else { return string }
        guard let data = Data(base64Encoded: string),
              let decrypted = SecurityService.shared.decryptSilently(data),
              let result = String(data: decrypted, encoding: .utf8) else { return string }
        return result
    }

    private func isEncryptedPayload(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        return SecurityService.shared.decryptSilently(data) != nil
    }

    private func isEncryptedStringPayload(_ string: String) -> Bool {
        guard let decoded = Data(base64Encoded: string),
              let decrypted = SecurityService.shared.decryptSilently(decoded),
              String(data: decrypted, encoding: .utf8) != nil else { return false }
        return true
    }

    private func encryptDataIfNeeded(_ data: Data) -> Data? {
        if isEncryptedPayload(data) {
            return data
        }
        return SecurityService.shared.encrypt(data)
    }

    private func decryptStringSilently(_ string: String) -> String {
        guard let data = Data(base64Encoded: string),
              let decrypted = SecurityService.shared.decryptSilently(data),
              let result = String(data: decrypted, encoding: .utf8) else { return string }
        return result
    }

    private func encryptStringIfNeeded(_ string: String) -> String? {
        if isEncryptedStringPayload(string) {
            return string
        }
        guard let data = string.data(using: .utf8),
              let encrypted = SecurityService.shared.encrypt(data) else { return nil }
        return encrypted.base64EncodedString()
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

    nonisolated func notifyEncryptionFailureIfNeeded() {
        let shouldNotify = syncOnErrorStateQueue {
            if hasNotifiedEncryptionFailure {
                return false
            }
            hasNotifiedEncryptionFailure = true
            return true
        }
        guard shouldNotify else { return }
        notifyUserOfDBError(
            NSLocalizedString("安全模式加密失败，请重新认证或关闭安全模式后重试", comment: "Security mode encryption failed"),
            isCritical: true
        )
    }

    // MARK: - Search Cache Helpers

    /// Returns the cached search entry, decrypting and caching on a miss.
    /// Also used in security mode, but cleared on focus loss / session switch to limit plaintext residency.
    /// - Returns: Decrypted, lowercased cache entry
    func getCachedSearchEntry(
        id: Int64,
        rawSearchText: String,
        appName: String,
        rawCustomTitle: String?,
        isSecurityMode: Bool
    ) -> SearchCacheEntry {
        let cacheKey = NSNumber(value: id)

        if let cached = searchTextCache.object(forKey: cacheKey) {
            return cached
        }

        let resolvedSearchText: String
        let resolvedAppName: String
        let resolvedCustomTitle: String
        if isSecurityMode {
            resolvedSearchText = decryptString(rawSearchText, force: true)
            resolvedAppName = decryptString(appName, force: true)
            resolvedCustomTitle = rawCustomTitle.map { decryptString($0, force: true) } ?? ""
        } else {
            resolvedSearchText = rawSearchText
            resolvedAppName = appName
            resolvedCustomTitle = rawCustomTitle ?? ""
        }

        let entry = SearchCacheEntry(
            searchText: resolvedSearchText.lowercased(),
            appName: resolvedAppName.lowercased(),
            customTitle: resolvedCustomTitle.lowercased()
        )

        searchTextCache.setObject(entry, forKey: cacheKey, cost: entry.estimatedCost)
        return entry
    }

    /// Build a lightweight, decrypted search snapshot for off-main fuzzy/mixed ranking.
    ///
    /// In security mode, rows store `search_text`, `app_name`, and `custom_title`
    /// encrypted, so ranking raw SQL rows would compare against Base64 ciphertext and
    /// make fuzzy/mixed search look empty. This mirrors `rowToClipboardItem`'s
    /// lightweight-field decryption without materializing payload blobs.
    func searchSnapshot(from row: Row) -> SearchSnapshot? {
        do {
            let id = try row.get(Col.id)
            let timestamp = try row.get(Col.ts)
            let uniqueId = try row.get(Col.uniqueId)
            let rawSearchText = try row.get(Col.searchText)
            let rawAppName = try row.get(Col.appName)
            let rawCustomTitle = (try? row.get(Col.customTitle)) ?? nil
            let storedIsEncrypted = try? row.get(Col.isEncrypted)
            let shouldDecrypt = storedIsEncrypted ?? DeckUserDefaults.securityModeEnabled

            let searchText = decryptString(rawSearchText, force: shouldDecrypt)
            let appName = decryptString(rawAppName, force: shouldDecrypt)
            let customTitle = rawCustomTitle
                .map { decryptString($0, force: shouldDecrypt).trimmingCharacters(in: .whitespacesAndNewlines) }

            return SearchSnapshot(
                uniqueId: uniqueId,
                rowId: id,
                timestamp: timestamp,
                title: customTitle ?? "",
                text: searchText,
                appName: appName
            )
        } catch {
            log.error("Failed to build search snapshot: \(error)")
            return nil
        }
    }

    func searchSnapshots(from rows: [Row]) -> [SearchSnapshot] {
        rows.compactMap { searchSnapshot(from: $0) }
    }

    /// Invalidates cached search entries for `ids`, or all entries when nil.
    nonisolated func invalidateSearchCache(ids: [Int64]? = nil) {
        if let ids = ids {
            for id in ids {
                searchTextCache.removeObject(forKey: NSNumber(value: id))
            }
            log.debug("Invalidated search cache for \(ids.count) items")
        } else {
            searchTextCache.removeAllObjects()
            log.debug("Cleared all search cache")
        }
    }

    func clearSearchCache() {
        invalidateSearchCache()
        dbReadQueue.async { [weak self] in
            self?.completedLiteralSearch = nil
        }
    }

    /// Drop pages the writer faulted during semantic search or a keyword/fuzzy
    /// full-table scan, then put the 128MB ceiling back.
    func bounceWriterMap() async {
        try? await asyncOnDBQueue {
            guard let db = self.db else { return }
            _ = try? db.run("PRAGMA mmap_size = 0")
            _ = try? db.run("PRAGMA mmap_size = 134217728")
            _ = try? db.run("PRAGMA shrink_memory")
        }
    }

    func shrinkMemory() async {
        _ = await withDBAsyncBackground {
            guard let db = self.db else { return false }
            try db.run("PRAGMA shrink_memory")
            return true
        }
        // Drop the reader's faulted map after a query, then restore the same
        // 128MB ceiling. Steady-state mmap limit is unchanged.
        try? await asyncOnDBReadQueue {
            guard let readerDb = self.readerDb else { return }
            _ = try? readerDb.run("PRAGMA mmap_size = 0")
            _ = try? readerDb.run("PRAGMA mmap_size = 134217728")
            _ = try? readerDb.run("PRAGMA shrink_memory")
        }
        await releaseVectorReader()
    }
}
