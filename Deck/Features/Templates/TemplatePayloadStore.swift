// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Writes template item payloads and search text to Application Support;
// encrypted and migrated with Security Mode (D09).

import CryptoKit
import Foundation

/// Writes template item payloads to Application Support as a single atomically replaced bundle per item,
/// while remaining read-compatible with legacy 1.4.7 split `.data`/`.preview`/`.meta` files.
final class TemplatePayloadStore {
    static let shared = TemplatePayloadStore()

    private let fileManager = FileManager.default
    private let ioLock = NSLock()
    private let customRootDirectory: URL?

    init(rootDirectory: URL? = nil) {
        self.customRootDirectory = rootDirectory
    }

    private var rootDirectory: URL {
        if let customRootDirectory { return customRootDirectory }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("TemplateItems", isDirectory: true)
    }

    private func bundleURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).bundle", isDirectory: false)
    }

    private func dataURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).data", isDirectory: false)
    }

    private func previewURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).preview", isDirectory: false)
    }

    private func metaURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).meta", isDirectory: false)
    }

    private var pendingMigrationURL: URL {
        rootDirectory.appendingPathComponent("migration.pending", isDirectory: false)
    }

    func hasPendingMigration() -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        return fileManager.fileExists(atPath: pendingMigrationURL.path)
    }

    func clearPendingMigrationMarker() {
        ioLock.lock()
        defer { ioLock.unlock() }
        _ = removeFileVerified(pendingMigrationURL)
    }

    /// Returns true if every existing template file on disk for `indices` is provably a plaintext bundle
    /// with no leftover legacy split files alongside it.
    func allExistingFilesArePlaintext(for indices: [TemplateItemIndex]) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        for idx in indices {
            let bURL = bundleURL(for: idx.id)
            if fileManager.fileExists(atPath: bURL.path) {
                guard let raw = try? Data(contentsOf: bURL), raw.starts(with: Self.plainBundleMagic) else {
                    return false
                }
            }
            // Legacy 1.4.7 split files lack a plaintext magic header, so without a key we cannot prove they are plaintext.
            for legacyURL in [dataURL(for: idx.id), previewURL(for: idx.id), metaURL(for: idx.id)]
                where fileManager.fileExists(atPath: legacyURL.path) {
                return false
            }
        }
        return true
    }

    func hasPayloadOnDisk(for id: UUID) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        return fileManager.fileExists(atPath: bundleURL(for: id).path)
            || fileManager.fileExists(atPath: dataURL(for: id).path)
    }

    private func ensureDirectory() throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootDirectory.path)
    }

    private func writePrivateFile(_ bytes: Data, to fileURL: URL) throws {
        let fd = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw TemplatePayloadStoreError.ioFailed
        }
        var closed = false
        defer {
            if !closed { close(fd) }
        }
        do {
            try bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw TemplatePayloadStoreError.ioFailed
                    }
                    written += n
                }
            }
            guard Darwin.fchmod(fd, 0o600) == 0 else {
                throw TemplatePayloadStoreError.ioFailed
            }
            guard Darwin.close(fd) == 0 else {
                closed = true
                throw TemplatePayloadStoreError.ioFailed
            }
            closed = true
        } catch {
            try? fileManager.removeItem(at: fileURL)
            throw error
        }
    }

    private func writeStagedTemp(_ bytes: Data, for targetURL: URL, tag: String) throws -> URL {
        let tmp = targetURL.appendingPathExtension("tmp.\(tag)")
        try writePrivateFile(bytes, to: tmp)
        return tmp
    }

    private func atomicWrite(_ bytes: Data, to targetURL: URL) throws {
        let tmp = try writeStagedTemp(bytes, for: targetURL, tag: UUID().uuidString)
        guard Darwin.rename(tmp.path, targetURL.path) == 0 else {
            try? fileManager.removeItem(at: tmp)
            throw TemplatePayloadStoreError.ioFailed
        }
    }

    @discardableResult
    private func removeFileVerified(_ url: URL) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return true }
        for attempt in 1...3 {
            do {
                try fileManager.removeItem(at: url)
                return true
            } catch {
                if !fileManager.fileExists(atPath: url.path) {
                    return true
                }
                if attempt == 3 {
                    log.error("TemplatePayloadStore: failed to remove \(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        return !fileManager.fileExists(atPath: url.path)
    }

    @discardableResult
    private func removeLegacyFiles(for id: UUID) -> Bool {
        var allRemoved = true
        for url in [dataURL(for: id), previewURL(for: id), metaURL(for: id)] {
            if !removeFileVerified(url) {
                allRemoved = false
            }
        }
        return allRemoved
    }

    /// Removes any stale `.tmp.*` or `.bak.*` files left behind if a previous process exited mid-operation.
    func cleanupStaleArtifacts() {
        ioLock.lock()
        defer { ioLock.unlock() }

        guard let entries = try? fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }
        for url in entries {
            let name = url.lastPathComponent
            if name.contains(".tmp.") || name.contains(".bak.") {
                _ = removeFileVerified(url)
            }
        }
    }

    /// Magic prefixes distinguishing single-file bundles (plaintext vs encrypted) and legacy per-file encryption (D09).
    private static let plainBundleMagic = Data([0x44, 0x43, 0x4B, 0x42, 0x01]) // "DCKB\x01"
    private static let encryptedBundleMagic = Data([0x44, 0x43, 0x4B, 0x45, 0x01]) // "DCKE\x01"
    private static let legacyEncryptedMagic = Data([0x44, 0x43, 0x4B, 0x54, 0x01]) // "DCKT\x01"

    private static func encodeBundle(data: Data, previewData: Data?, searchText: String) -> Data {
        let normalizedPreview: Data? = (previewData?.isEmpty == false) ? previewData : nil
        let preview = normalizedPreview ?? Data()
        let search = Data(searchText.utf8)
        var out = Data(capacity: 25 + data.count + preview.count + search.count)
        var dataLen = UInt64(data.count).bigEndian
        var previewLen = UInt64(preview.count).bigEndian
        var searchLen = UInt64(search.count).bigEndian
        withUnsafeBytes(of: &dataLen) { out.append(contentsOf: $0) }
        out.append(normalizedPreview != nil ? 1 : 0)
        withUnsafeBytes(of: &previewLen) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &searchLen) { out.append(contentsOf: $0) }
        out.append(data)
        out.append(preview)
        out.append(search)
        return out
    }

    private static func decodeBundle(_ raw: Data) -> (data: Data, previewData: Data?, searchText: String)? {
        guard raw.count >= 25 else { return nil }
        func readUInt64BE(at offset: Int) -> Int? {
            var value: UInt64 = 0
            for i in 0..<8 {
                value = (value << 8) | UInt64(raw[raw.startIndex + offset + i])
            }
            return Int(exactly: value)
        }
        guard let dataLen = readUInt64BE(at: 0),
              let previewLen = readUInt64BE(at: 9),
              let searchLen = readUInt64BE(at: 17) else {
            return nil
        }
        let hasPreview = raw[raw.startIndex + 8]
        guard hasPreview == 0 || hasPreview == 1 else { return nil }
        if hasPreview == 0 && previewLen != 0 { return nil }
        let (sum1, ov1) = dataLen.addingReportingOverflow(previewLen)
        let (sum2, ov2) = sum1.addingReportingOverflow(searchLen)
        let (total, ov3) = sum2.addingReportingOverflow(25)
        guard !ov1, !ov2, !ov3, total == raw.count else { return nil }

        let dataStart = raw.startIndex + 25
        let previewStart = dataStart + dataLen
        let searchStart = previewStart + previewLen
        let data = Data(raw[dataStart..<previewStart])
        let previewData: Data? = hasPreview == 1 ? Data(raw[previewStart..<searchStart]) : nil
        guard let searchText = String(data: raw[searchStart..<raw.endIndex], encoding: .utf8) else {
            return nil
        }
        return (data, previewData, searchText)
    }

    private func encodeBundleForStorage(
        data: Data,
        previewData: Data?,
        searchText: String,
        encrypt: Bool,
        using key: SymmetricKey?
    ) throws -> Data {
        let encoded = Self.encodeBundle(data: data, previewData: previewData, searchText: searchText)
        if encrypt {
            guard let key, let cipher = SecurityService.encryptWithKey(encoded, using: key) else {
                throw TemplatePayloadStoreError.encryptionFailed
            }
            return Self.encryptedBundleMagic + cipher
        }
        return Self.plainBundleMagic + encoded
    }

    private func decodeStoredBundle(
        _ raw: Data,
        using key: SymmetricKey?,
        allowPlaintext: Bool
    ) throws -> (data: Data, previewData: Data?, searchText: String) {
        if raw.starts(with: Self.encryptedBundleMagic) {
            guard let key else { throw TemplatePayloadStoreError.decryptionFailed }
            let cipher = Data(raw.dropFirst(Self.encryptedBundleMagic.count))
            guard let plain = SecurityService.decryptWithKeySilently(cipher, using: key),
                  let decoded = Self.decodeBundle(plain) else {
                throw TemplatePayloadStoreError.decryptionFailed
            }
            return decoded
        }
        if raw.starts(with: Self.plainBundleMagic) {
            guard allowPlaintext else { throw TemplatePayloadStoreError.decryptionFailed }
            let plain = Data(raw.dropFirst(Self.plainBundleMagic.count))
            guard let decoded = Self.decodeBundle(plain) else {
                throw TemplatePayloadStoreError.decryptionFailed
            }
            return decoded
        }
        throw TemplatePayloadStoreError.decryptionFailed
    }

    private func decryptLegacyBytes(_ raw: Data, using key: SymmetricKey) throws -> Data {
        if raw.starts(with: Self.legacyEncryptedMagic) {
            let cipher = Data(raw.dropFirst(Self.legacyEncryptedMagic.count))
            guard let dec = SecurityService.decryptWithKeySilently(cipher, using: key) else {
                throw TemplatePayloadStoreError.decryptionFailed
            }
            return dec
        }
        if let dec = SecurityService.decryptWithKeySilently(raw, using: key) {
            return dec
        }
        return raw
    }

    func encryptedUpgradeCandidates(in indices: [TemplateItemIndex]) -> [TemplateItemIndex] {
        ioLock.lock()
        defer { ioLock.unlock() }
        return indices.filter { index in
            if !index.searchText.isEmpty || fileManager.fileExists(atPath: dataURL(for: index.id).path) {
                return true
            }
            let bundle = bundleURL(for: index.id)
            let legacyFiles = [previewURL(for: index.id), metaURL(for: index.id)].filter {
                fileManager.fileExists(atPath: $0.path)
            }
            if fileManager.fileExists(atPath: bundle.path) {
                return !legacyFiles.isEmpty || fileStarts(with: Self.plainBundleMagic, at: bundle)
            }
            return legacyFiles.contains { !fileStarts(with: Self.legacyEncryptedMagic, at: $0) }
        }
    }

    private func fileStarts(with prefix: Data, at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: prefix.count)) == prefix
    }

    /// Saves a template item's payload, preview, and search metadata as one atomically replaced file.
    func savePayload(for id: UUID, data: Data, previewData: Data?, searchText: String) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        try ensureDirectory()

        let encrypt = DeckUserDefaults.securityModeEnabled
        let key = encrypt ? SecurityService.shared.getOrCreateEncryptionKey() : nil
        if encrypt && key == nil {
            throw TemplatePayloadStoreError.encryptionFailed
        }

        let wire = try encodeBundleForStorage(
            data: data,
            previewData: previewData,
            searchText: searchText,
            encrypt: encrypt,
            using: key
        )
        try atomicWrite(wire, to: bundleURL(for: id))
        _ = removeLegacyFiles(for: id)
    }

    func loadPayload(
        for id: UUID,
        fallbackSearchText: String = "",
        decryptionKey: SymmetricKey? = nil,
        useSecurityModeDefault: Bool = true
    ) -> (data: Data, previewData: Data?, searchText: String)? {
        ioLock.lock()
        defer { ioLock.unlock() }

        let expectsEncrypted = decryptionKey != nil || (useSecurityModeDefault && DeckUserDefaults.securityModeEnabled)
        let key: SymmetricKey? = if let decryptionKey {
            decryptionKey
        } else if useSecurityModeDefault && DeckUserDefaults.securityModeEnabled {
            SecurityService.shared.existingEncryptionKey()
        } else {
            nil
        }
        guard !expectsEncrypted || key != nil else { return nil }

        let bURL = bundleURL(for: id)
        if fileManager.fileExists(atPath: bURL.path) {
            guard let rawBundle = try? Data(contentsOf: bURL),
                  let decoded = try? decodeStoredBundle(rawBundle, using: key, allowPlaintext: !expectsEncrypted) else {
                return nil
            }
            return decoded
        }

        // Compatibility added in 1.4.8 for 1.4.7 split files. Review in 1.5.0.
        // Retain this reader while direct upgrades from 1.4.7 are supported.
        let dURL = dataURL(for: id)
        guard fileManager.fileExists(atPath: dURL.path),
              let rawData = try? Data(contentsOf: dURL),
              !rawData.isEmpty else {
            return nil
        }

        func readLegacyBytes(_ raw: Data) -> Data? {
            if let key {
                return try? decryptLegacyBytes(raw, using: key)
            }
            if raw.starts(with: Self.legacyEncryptedMagic) {
                return nil
            }
            return raw
        }

        guard let data = readLegacyBytes(rawData) else { return nil }

        let pURL = previewURL(for: id)
        var preview: Data?
        if fileManager.fileExists(atPath: pURL.path),
           let rawPrev = try? Data(contentsOf: pURL),
           !rawPrev.isEmpty {
            preview = readLegacyBytes(rawPrev)
        }

        let mURL = metaURL(for: id)
        let searchText: String
        if fileManager.fileExists(atPath: mURL.path),
           let rawMeta = try? Data(contentsOf: mURL),
           let metaBytes = readLegacyBytes(rawMeta) {
            searchText = String(data: metaBytes, encoding: .utf8) ?? fallbackSearchText
        } else {
            searchText = fallbackSearchText
        }

        return (data, preview, searchText)
    }

    /// Migrates all template payloads and searchText metadata to single-file bundles in the target
    /// encryption mode (D09) with crash-safe atomic swaps and full rollback on any failure.
    func migrateAll(encrypt: Bool, using key: SymmetricKey, indices: [TemplateItemIndex]) -> [UUID: String]? {
        ioLock.lock()
        defer { ioLock.unlock() }

        var resolvedSearchTexts: [UUID: String] = [:]
        guard !indices.isEmpty else { return resolvedSearchTexts }

        do {
            try ensureDirectory()
        } catch {
            log.error("TemplatePayloadStore: migration directory check failed: \(error.localizedDescription)")
            return nil
        }

        let runTag = UUID().uuidString
        struct StagedMigration {
            let id: UUID
            let target: URL
            let temp: URL
            let existingRaw: Data?
            let legacyOriginals: [(url: URL, raw: Data)]
        }

        // Phase 1: read, decrypt, re-encode, and stage every bundle as a temp file before mutating live files.
        var staged: [StagedMigration] = []
        do {
            for idx in indices {
                let bURL = bundleURL(for: idx.id)
                let dURL = dataURL(for: idx.id)
                let pURL = previewURL(for: idx.id)
                let mURL = metaURL(for: idx.id)

                let decoded: (data: Data, previewData: Data?, searchText: String)
                let existingRaw: Data?
                var legacyOriginals: [(url: URL, raw: Data)] = []

                if fileManager.fileExists(atPath: bURL.path) {
                    let raw = try Data(contentsOf: bURL)
                    decoded = try decodeStoredBundle(raw, using: key, allowPlaintext: true)
                    existingRaw = raw
                    for legacyURL in [dURL, pURL, mURL] where fileManager.fileExists(atPath: legacyURL.path) {
                        legacyOriginals.append((legacyURL, try Data(contentsOf: legacyURL)))
                    }
                } else if fileManager.fileExists(atPath: dURL.path) {
                    let rawData = try Data(contentsOf: dURL)
                    legacyOriginals.append((dURL, rawData))
                    let plainData = try decryptLegacyBytes(rawData, using: key)

                    var plainPreview: Data?
                    if fileManager.fileExists(atPath: pURL.path) {
                        let rawPrev = try Data(contentsOf: pURL)
                        legacyOriginals.append((pURL, rawPrev))
                        if !rawPrev.isEmpty {
                            plainPreview = try decryptLegacyBytes(rawPrev, using: key)
                        }
                    }

                    let plainSearchText: String
                    if fileManager.fileExists(atPath: mURL.path) {
                        let rawMeta = try Data(contentsOf: mURL)
                        legacyOriginals.append((mURL, rawMeta))
                        let decryptedMeta = try decryptLegacyBytes(rawMeta, using: key)
                        guard let text = String(data: decryptedMeta, encoding: .utf8) else {
                            throw TemplatePayloadStoreError.decryptionFailed
                        }
                        plainSearchText = text
                    } else {
                        plainSearchText = idx.searchText
                    }
                    decoded = (plainData, plainPreview, plainSearchText)
                    existingRaw = nil
                } else {
                    // A missing body must stay unavailable, but the surviving preview and search
                    // metadata still need the same encryption change. Keep them ready for a later retry.
                    let oldPreview = fileManager.fileExists(atPath: pURL.path) ? try Data(contentsOf: pURL) : nil
                    let oldMeta = fileManager.fileExists(atPath: mURL.path) ? try Data(contentsOf: mURL) : nil
                    let preview = try oldPreview.map { try decryptLegacyBytes($0, using: key) }
                    let priorText: String
                    if let oldMeta {
                        let plainMeta = try decryptLegacyBytes(oldMeta, using: key)
                        guard let text = String(data: plainMeta, encoding: .utf8) else {
                            throw TemplatePayloadStoreError.decryptionFailed
                        }
                        priorText = text.isEmpty ? idx.searchText : text
                    } else {
                        priorText = idx.searchText
                    }
                    let meta = oldMeta != nil || !priorText.isEmpty ? Data(priorText.utf8) : nil
                    for (target, plain, original) in [(pURL, preview, oldPreview), (mURL, meta, oldMeta)] {
                        guard let plain else { continue }
                        let wire: Data
                        if encrypt {
                            guard let cipher = SecurityService.encryptWithKey(plain, using: key) else {
                                throw TemplatePayloadStoreError.encryptionFailed
                            }
                            wire = Self.legacyEncryptedMagic + cipher
                        } else {
                            wire = plain
                        }
                        let tmp = try writeStagedTemp(wire, for: target, tag: runTag)
                        staged.append(StagedMigration(id: idx.id, target: target, temp: tmp, existingRaw: original, legacyOriginals: []))
                    }
                    if let meta, !meta.isEmpty {
                        resolvedSearchTexts[idx.id] = priorText
                    }
                    continue
                }

                resolvedSearchTexts[idx.id] = decoded.searchText
                let wire = try encodeBundleForStorage(
                    data: decoded.data,
                    previewData: decoded.previewData,
                    searchText: decoded.searchText,
                    encrypt: encrypt,
                    using: key
                )
                let tmp = try writeStagedTemp(wire, for: bURL, tag: runTag)
                staged.append(
                    StagedMigration(
                        id: idx.id,
                        target: bURL,
                        temp: tmp,
                        existingRaw: existingRaw,
                        legacyOriginals: legacyOriginals
                    )
                )
            }
        } catch {
            log.error("TemplatePayloadStore: failed staging template migration: \(error.localizedDescription)")
            for item in staged {
                _ = removeFileVerified(item.temp)
            }
            return nil
        }
        guard !staged.isEmpty else { return resolvedSearchTexts }

        func rollbackSwapped(_ swappedEntries: [StagedMigration], skipBundleDeletionFor: Set<UUID> = []) -> Bool {
            var allRestored = true
            for entry in swappedEntries.reversed() {
                if let existingRaw = entry.existingRaw {
                    do {
                        try atomicWrite(existingRaw, to: entry.target)
                    } catch {
                        allRestored = false
                        log.error("TemplatePayloadStore: rollback restore failed for \(entry.id): \(error.localizedDescription)")
                    }
                } else if skipBundleDeletionFor.contains(entry.id) {
                    // Keep the newly committed bundle intact rather than leaving zero live copies
                    // when restoring its removed legacy split files failed.
                    allRestored = false
                } else if !removeFileVerified(entry.target) {
                    allRestored = false
                }
            }
            return allRestored
        }

        // Persist a recovery marker BEFORE mutating any live file so a crash before Security Mode
        // publishes its new flag can be reconciled back to the authoritative mode on next launch.
        // Record whether a marker already existed (e.g. startup recovery of mixed-mode state) so
        // failed recovery attempts never clear a pre-existing marker.
        let markerPreexisted = fileManager.fileExists(atPath: pendingMigrationURL.path)
        do {
            try atomicWrite(Data((encrypt ? "encrypt" : "decrypt").utf8), to: pendingMigrationURL)
        } catch {
            log.error("TemplatePayloadStore: failed to write pending migration marker: \(error.localizedDescription)")
            for item in staged {
                _ = removeFileVerified(item.temp)
            }
            return nil
        }

        // Phase 2: atomically swap each staged bundle into place without writing on-disk backup files.
        // Because `existingRaw` is retained in memory (and legacy split files remain untouched until Phase 3),
        // there is no crash window with missing files and no backup files that can be stranded on disk.
        var swapped: [StagedMigration] = []
        do {
            for entry in staged {
                guard Darwin.rename(entry.temp.path, entry.target.path) == 0 else {
                    throw TemplatePayloadStoreError.ioFailed
                }
                swapped.append(entry)
            }
        } catch {
            log.error("TemplatePayloadStore: failed swapping migrated templates: \(error.localizedDescription); rolling back")
            let rollbackOK = rollbackSwapped(swapped)
            for entry in staged {
                _ = removeFileVerified(entry.temp)
            }
            if !markerPreexisted && rollbackOK {
                _ = removeFileVerified(pendingMigrationURL)
            }
            return nil
        }

        // Phase 3: verified cleanup of superseded legacy 1.4.7 split files.
        // When enabling Security Mode, fail closed and roll back if any plaintext legacy file cannot be removed.
        var removedLegacy: [(id: UUID, url: URL, raw: Data)] = []
        var legacyCleanupFailed = false
        for entry in swapped {
            for legacy in entry.legacyOriginals {
                if removeFileVerified(legacy.url) {
                    removedLegacy.append((entry.id, legacy.url, legacy.raw))
                } else {
                    legacyCleanupFailed = true
                }
            }
        }
        if encrypt && legacyCleanupFailed {
            log.error("TemplatePayloadStore: failed to remove legacy plaintext template files; rolling back encryption migration")
            var failedLegacyRestoreIDs = Set<UUID>()
            for legacy in removedLegacy {
                do {
                    try atomicWrite(legacy.raw, to: legacy.url)
                } catch {
                    failedLegacyRestoreIDs.insert(legacy.id)
                    log.error("TemplatePayloadStore: failed to restore legacy file \(legacy.url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let rollbackOK = rollbackSwapped(swapped, skipBundleDeletionFor: failedLegacyRestoreIDs)
            if !markerPreexisted && rollbackOK && failedLegacyRestoreIDs.isEmpty {
                _ = removeFileVerified(pendingMigrationURL)
            }
            return nil
        }
        return resolvedSearchTexts
    }

    @discardableResult
    func deletePayload(for id: UUID) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        let bURL = bundleURL(for: id)
        if fileManager.fileExists(atPath: bURL.path) {
            // Remove obsolete legacy split files BEFORE unlinking the authoritative bundle so a
            // partial deletion failure can never revive outdated legacy content on reload.
            guard removeLegacyFiles(for: id) else { return false }
            return removeFileVerified(bURL)
        }

        // Split-file-only legacy 1.4.7 item: snapshot bytes first so partial deletion rolls back cleanly
        // and a retained index never points to an incomplete payload.
        let legacyURLs = [dataURL(for: id), previewURL(for: id), metaURL(for: id)]
        var snapshots: [(url: URL, raw: Data)] = []
        for url in legacyURLs where fileManager.fileExists(atPath: url.path) {
            guard let raw = try? Data(contentsOf: url) else {
                log.error("TemplatePayloadStore: cannot snapshot \(url.lastPathComponent) before deletion")
                return false
            }
            snapshots.append((url, raw))
        }
        var removed: [(url: URL, raw: Data)] = []
        for entry in snapshots {
            if removeFileVerified(entry.url) {
                removed.append(entry)
            } else {
                for restored in removed {
                    do {
                        try atomicWrite(restored.raw, to: restored.url)
                    } catch {
                        log.error("TemplatePayloadStore: failed restoring \(restored.url.lastPathComponent) after partial delete: \(error.localizedDescription)")
                    }
                }
                return false
            }
        }
        return true
    }
}

enum TemplatePayloadStoreError: Error {
    case encryptionFailed
    case decryptionFailed
    case ioFailed
}
