// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Writes template item payloads and search text to Application Support;
// encrypted and migrated with Security Mode (D09).

import CryptoKit
import Foundation

/// Writes template item payloads to Application Support; encrypted in secure mode.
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

    private func dataURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).data", isDirectory: false)
    }

    private func previewURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).preview", isDirectory: false)
    }

    private func metaURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).meta", isDirectory: false)
    }

    private func ensureDirectory() throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootDirectory.path)
    }

    private func writeStagedTemp(_ bytes: Data, for targetURL: URL, tag: String) throws -> URL {
        let tmp = targetURL.appendingPathExtension("tmp.\(tag)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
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
            return tmp
        } catch {
            try? fileManager.removeItem(at: tmp)
            throw error
        }
    }

    private func atomicWrite(_ bytes: Data, to targetURL: URL) throws {
        let tmp = try writeStagedTemp(bytes, for: targetURL, tag: UUID().uuidString)
        guard Darwin.rename(tmp.path, targetURL.path) == 0 else {
            try? fileManager.removeItem(at: tmp)
            throw TemplatePayloadStoreError.ioFailed
        }
    }

    /// Magic prefix for encrypted template files so turning Security Mode off fails closed
    /// on decryption errors instead of silently treating ciphertext as plaintext (D09).
    private static let encryptedMagic = Data([0x44, 0x43, 0x4B, 0x54, 0x01]) // "DCKT\x01"

    private func encryptBytes(_ plain: Data, using key: SymmetricKey) throws -> Data {
        guard let enc = SecurityService.encryptWithKey(plain, using: key) else {
            throw TemplatePayloadStoreError.encryptionFailed
        }
        return Self.encryptedMagic + enc
    }

    private func decryptBytes(_ raw: Data, using key: SymmetricKey, strict: Bool) throws -> Data {
        if raw.starts(with: Self.encryptedMagic) {
            let cipher = Data(raw.dropFirst(Self.encryptedMagic.count))
            guard let dec = SecurityService.decryptWithKeySilently(cipher, using: key) else {
                throw TemplatePayloadStoreError.decryptionFailed
            }
            return dec
        }
        if let dec = SecurityService.decryptWithKeySilently(raw, using: key) {
            return dec
        }
        if strict {
            return raw
        }
        return raw
    }

    func hasMetaFile(for id: UUID) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }
        return fileManager.fileExists(atPath: metaURL(for: id).path)
    }

    /// Backfills missing `.meta` files for 1.4.7 -> 1.4.8 upgraded templates before
    /// `UserDefaults.templateItemIndices` redacts `searchText` in Security Mode (D09).
    func backfillMissingMeta(indices: [TemplateItemIndex], encrypt: Bool, using key: SymmetricKey?) -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        guard !indices.isEmpty else { return true }
        if encrypt && key == nil { return false }

        do {
            try ensureDirectory()
        } catch {
            log.error("TemplatePayloadStore: backfill directory check failed: \(error.localizedDescription)")
            return false
        }

        for idx in indices {
            let mURL = metaURL(for: idx.id)
            if fileManager.fileExists(atPath: mURL.path) { continue }
            guard fileManager.fileExists(atPath: dataURL(for: idx.id).path) else { continue }
            do {
                let plain = Data(idx.searchText.utf8)
                let toWrite: Data = if let key, encrypt {
                    try encryptBytes(plain, using: key)
                } else {
                    plain
                }
                try atomicWrite(toWrite, to: mURL)
            } catch {
                log.error("TemplatePayloadStore: failed backfilling meta for \(idx.id): \(error.localizedDescription)")
                return false
            }
        }
        return true
    }

    func savePayload(for id: UUID, data: Data, previewData: Data?, searchText: String) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        try ensureDirectory()

        let encrypt = DeckUserDefaults.securityModeEnabled
        let key = encrypt ? SecurityService.shared.getOrCreateEncryptionKey() : nil
        if encrypt && key == nil {
            throw TemplatePayloadStoreError.encryptionFailed
        }

        func transform(_ plain: Data) throws -> Data {
            guard let key else { return plain }
            return try encryptBytes(plain, using: key)
        }

        let preparedData = try transform(data)
        let preparedMeta = try transform(Data(searchText.utf8))
        let preparedPreview: Data? = if let previewData, !previewData.isEmpty {
            try transform(previewData)
        } else {
            nil
        }

        let runTag = UUID().uuidString
        let dURL = dataURL(for: id)
        let mURL = metaURL(for: id)
        let pURL = previewURL(for: id)

        // Phase 1: write all staged temp siblings before modifying any live file.
        var stagedFiles: [(target: URL, temp: URL?)] = []
        do {
            let tmpData = try writeStagedTemp(preparedData, for: dURL, tag: runTag)
            stagedFiles.append((dURL, tmpData))
            let tmpMeta = try writeStagedTemp(preparedMeta, for: mURL, tag: runTag)
            stagedFiles.append((mURL, tmpMeta))
            if let preparedPreview {
                let tmpPreview = try writeStagedTemp(preparedPreview, for: pURL, tag: runTag)
                stagedFiles.append((pURL, tmpPreview))
            } else if fileManager.fileExists(atPath: pURL.path) {
                stagedFiles.append((pURL, nil))
            }
        } catch {
            for entry in stagedFiles {
                if let temp = entry.temp {
                    try? fileManager.removeItem(at: temp)
                }
            }
            throw error
        }

        // Phase 2: move existing live files aside via same-directory rename, then promote all
        // staged files; roll back every file on any error so data/meta/preview stay consistent.
        var backups: [(target: URL, backup: URL, existed: Bool)] = []
        var promotedTargets: [URL] = []
        do {
            for entry in stagedFiles {
                let backup = entry.target.appendingPathExtension("bak.\(runTag)")
                let existed = fileManager.fileExists(atPath: entry.target.path)
                if existed {
                    guard Darwin.rename(entry.target.path, backup.path) == 0 else {
                        throw TemplatePayloadStoreError.ioFailed
                    }
                }
                backups.append((entry.target, backup, existed))
            }
            for entry in stagedFiles {
                if let temp = entry.temp {
                    guard Darwin.rename(temp.path, entry.target.path) == 0 else {
                        throw TemplatePayloadStoreError.ioFailed
                    }
                    promotedTargets.append(entry.target)
                }
            }
        } catch {
            for target in promotedTargets {
                try? fileManager.removeItem(at: target)
            }
            for entry in backups.reversed() where entry.existed {
                _ = Darwin.rename(entry.backup.path, entry.target.path)
            }
            for entry in stagedFiles {
                if let temp = entry.temp {
                    try? fileManager.removeItem(at: temp)
                }
            }
            throw error
        }

        // Phase 3: remove backups once the full payload set is committed.
        for entry in backups where entry.existed {
            try? fileManager.removeItem(at: entry.backup)
        }
    }

    func loadPayload(
        for id: UUID,
        fallbackSearchText: String = "",
        decryptionKey: SymmetricKey? = nil,
        useSecurityModeDefault: Bool = true
    ) -> (data: Data, previewData: Data?, searchText: String)? {
        ioLock.lock()
        defer { ioLock.unlock() }

        let dURL = dataURL(for: id)
        guard fileManager.fileExists(atPath: dURL.path),
              let rawData = try? Data(contentsOf: dURL),
              !rawData.isEmpty else {
            return nil
        }

        let key: SymmetricKey? = if let decryptionKey {
            decryptionKey
        } else if useSecurityModeDefault && DeckUserDefaults.securityModeEnabled {
            SecurityService.shared.existingEncryptionKey()
        } else {
            nil
        }
        func readBytes(_ raw: Data) -> Data? {
            if let key {
                return try? decryptBytes(raw, using: key, strict: false)
            }
            if raw.starts(with: Self.encryptedMagic) {
                return nil
            }
            return raw
        }

        guard let data = readBytes(rawData) else { return nil }

        let pURL = previewURL(for: id)
        var preview: Data?
        if fileManager.fileExists(atPath: pURL.path),
           let rawPrev = try? Data(contentsOf: pURL),
           !rawPrev.isEmpty {
            preview = readBytes(rawPrev)
        }

        let mURL = metaURL(for: id)
        let searchText: String
        if fileManager.fileExists(atPath: mURL.path),
           let rawMeta = try? Data(contentsOf: mURL),
           let metaBytes = readBytes(rawMeta) {
            searchText = String(data: metaBytes, encoding: .utf8) ?? fallbackSearchText
        } else {
            searchText = fallbackSearchText
        }

        return (data, preview, searchText)
    }

    /// Migrates all template payloads and searchText metadata to the target encryption mode (D09)
    /// with full rollback on any item failure so partial mixed-mode residue is impossible.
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

        // Snapshot originals into backup paths before mutating any file so failure rolls back cleanly.
        var backups: [(original: URL, backup: URL, existed: Bool)] = []
        let runTag = UUID().uuidString

        func stageBackupAndWrite(_ bytes: Data, to targetURL: URL) throws {
            let backupURL = targetURL.appendingPathExtension("bak.\(runTag)")
            let existed = fileManager.fileExists(atPath: targetURL.path)
            if existed {
                try fileManager.copyItem(at: targetURL, to: backupURL)
            }
            backups.append((targetURL, backupURL, existed))
            try atomicWrite(bytes, to: targetURL)
        }

        func rollbackAll() {
            for entry in backups.reversed() {
                if entry.existed {
                    try? fileManager.removeItem(at: entry.original)
                    try? fileManager.moveItem(at: entry.backup, to: entry.original)
                } else {
                    try? fileManager.removeItem(at: entry.original)
                }
            }
        }

        for idx in indices {
            let dURL = dataURL(for: idx.id)
            let pURL = previewURL(for: idx.id)
            let mURL = metaURL(for: idx.id)

            do {
                if fileManager.fileExists(atPath: dURL.path) {
                    let raw = try Data(contentsOf: dURL)
                    let migrated = try migrateBlob(raw, encrypt: encrypt, using: key)
                    try stageBackupAndWrite(migrated, to: dURL)
                }
                if fileManager.fileExists(atPath: pURL.path) {
                    let raw = try Data(contentsOf: pURL)
                    if !raw.isEmpty {
                        let migrated = try migrateBlob(raw, encrypt: encrypt, using: key)
                        try stageBackupAndWrite(migrated, to: pURL)
                    }
                }

                let plainSearchText: String
                if fileManager.fileExists(atPath: mURL.path) {
                    let raw = try Data(contentsOf: mURL)
                    let decrypted = try decryptBytes(raw, using: key, strict: true)
                    guard let decoded = String(data: decrypted, encoding: .utf8) else {
                        throw TemplatePayloadStoreError.decryptionFailed
                    }
                    plainSearchText = decoded
                } else {
                    plainSearchText = idx.searchText
                }
                resolvedSearchTexts[idx.id] = plainSearchText

                let metaPlain = Data(plainSearchText.utf8)
                let metaToWrite: Data = if encrypt {
                    try encryptBytes(metaPlain, using: key)
                } else {
                    metaPlain
                }
                try stageBackupAndWrite(metaToWrite, to: mURL)
            } catch {
                log.error("TemplatePayloadStore: failed to migrate template \(idx.id): \(error.localizedDescription); rolling back")
                rollbackAll()
                return nil
            }
        }

        for entry in backups where entry.existed {
            try? fileManager.removeItem(at: entry.backup)
        }
        return resolvedSearchTexts
    }

    private func migrateBlob(_ raw: Data, encrypt: Bool, using key: SymmetricKey) throws -> Data {
        if encrypt {
            if raw.starts(with: Self.encryptedMagic) {
                // Already tagged encrypted — verify decryptable with current key.
                _ = try decryptBytes(raw, using: key, strict: true)
                return raw
            }
            if let existingPlain = SecurityService.decryptWithKeySilently(raw, using: key) {
                return try encryptBytes(existingPlain, using: key)
            }
            return try encryptBytes(raw, using: key)
        } else {
            return try decryptBytes(raw, using: key, strict: true)
        }
    }

    func deletePayload(for id: UUID) {
        ioLock.lock()
        defer { ioLock.unlock() }

        try? fileManager.removeItem(at: dataURL(for: id))
        try? fileManager.removeItem(at: previewURL(for: id))
        try? fileManager.removeItem(at: metaURL(for: id))
    }
}

enum TemplatePayloadStoreError: Error {
    case encryptionFailed
    case decryptionFailed
    case ioFailed
}
