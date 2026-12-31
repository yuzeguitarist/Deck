// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

//  Lightweight helper to offload large binary payloads to filesystem
//  Supports encryption in security mode

import CryptoKit
import Foundation
import os.lock

final class BlobStorage: Sendable {
    static let shared = BlobStorage()

    /// Avoid double-write (.atomic) for large blobs to reduce disk IO & energy use.

    /// Serialize blob filesystem IO to avoid write amplification and reduce peak memory.
    private nonisolated let ioQueue = DispatchQueue(label: "deck.blob.io", qos: .utility)
    // A writer may hold a shared lease while queued on ioQueue.
    private nonisolated let cleanupQueue = DispatchQueue(label: "deck.blob.cleanup", qos: .utility)

    private struct DirectoryState: Sendable {
        var preparedBasePath: String?
    }
    private nonisolated let directoryState = OSAllocatedUnfairLock(initialState: DirectoryState(preparedBasePath: nil))

    // Keep the lock beside Blobs so replacing the directory does not replace the lock inode.
    nonisolated final class LifecycleLease: Sendable {
        let storageDirectory: URL
        private let descriptor: Int32

        private init(storageDirectory: URL, descriptor: Int32) {
            self.storageDirectory = storageDirectory
            self.descriptor = descriptor
        }

        deinit { Darwin.close(descriptor) }

        static func acquire(in storageDirectory: URL, operation: Int32) -> LifecycleLease? {
            let lockPath = storageDirectory.appendingPathComponent(".blob-lifecycle.lock").path
            let descriptor = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { return nil }
            while flock(descriptor, operation) != 0 {
                if errno == EINTR { continue }
                Darwin.close(descriptor)
                return nil
            }
            return LifecycleLease(storageDirectory: storageDirectory, descriptor: descriptor)
        }
    }

    static nonisolated func acquireStagingLease(in storageDirectory: URL? = nil) async -> LifecycleLease? {
        await acquireLease(in: storageDirectory, operation: LOCK_SH)
    }

    static nonisolated func acquireImportLease() async -> LifecycleLease? {
        await acquireLease(in: nil, operation: LOCK_EX)
    }

    static nonisolated func acquireExclusiveLease(in storageDirectory: URL? = nil) async -> LifecycleLease? {
        await acquireLease(in: storageDirectory, operation: LOCK_EX)
    }

    private static nonisolated func acquireLease(in storageDirectory: URL?, operation: Int32) async -> LifecycleLease? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let directory = storageDirectory ?? URL(
                    fileURLWithPath: DeckSQLManager.shared.getStorageDirectory(), isDirectory: true
                )
                continuation.resume(returning: LifecycleLease.acquire(in: directory, operation: operation))
            }
        }
    }

    private init() {}

    private nonisolated var baseDirectory: URL {
        // Use the same storage path as the database
        let storagePath = DeckSQLManager.shared.getStorageDirectory()
        return URL(fileURLWithPath: storagePath).appendingPathComponent("Blobs", isDirectory: true)
    }
    
    private nonisolated func ensureDirectory(_ dir: URL) {
        let errorMessages: [String] = directoryState.withLock { state in
            var messages: [String] = []
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir)
            if state.preparedBasePath == dir.path, exists, isDir.boolValue { return messages }
            if exists, !isDir.boolValue {
                do { try FileManager.default.removeItem(at: dir) }
                catch {
                    messages.append("Blob base path exists but is not a directory, and removal failed: \(error)")
                    return messages
                }
            }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                messages.append("Failed to create blob directory: \(error)")
                return messages
            }
            state.preparedBasePath = dir.path
            return messages
        }
        if !errorMessages.isEmpty {
            for message in errorMessages {
                Task { @MainActor in
                    await log.error(message)
                }
            }
        }
    }

    private static nonisolated func sanitizeFilename(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }

    private func isPathInBaseDirectory(_ path: String) -> Bool {
        let basePath = baseDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let targetPath = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        return targetPath == basePath || targetPath.hasPrefix(basePath + "/")
    }
    
    /// Stores data, encrypted if there is a key.
    /// - Returns: The stored path, or nil on failure.
    private nonisolated func store(data: Data, uniqueId: String, key: SymmetricKey?, lease: LifecycleLease) -> String? {
        let directory = lease.storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
        ensureDirectory(directory)
        
        let dataToStore: Data
        
        if let key {
            guard let encrypted = SecurityService.encryptWithKey(data, using: key) else {
                log.error("Failed to encrypt blob data for \(uniqueId)")
                return nil
            }
            dataToStore = encrypted
        } else {
            dataToStore = data
        }
        
        // Encrypted blobs are marked with an .enc suffix.
        guard let filename = Self.blobFilename(uniqueId: uniqueId, encrypt: key != nil) else { return nil }
        let url = directory.appendingPathComponent(filename)
        
        let existed = FileManager.default.fileExists(atPath: url.path)
        do {
            // Always atomic: the row may already reference this path, and a torn
            // overwrite would leave it pointing at a truncated file.
            try dataToStore.write(to: url, options: .atomic)
            if existed {
                HistoryThumbnailStore.remove(blobNames: [filename])
            }
            return url.path
        } catch {
            log.error("Failed to persist blob: \(error)")
            return nil
        }
    }
    
    nonisolated func storeAsync(data: Data, uniqueId: String, key: SymmetricKey?, lease: LifecycleLease) async -> String? {
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                let path = self.store(data: data, uniqueId: uniqueId, key: key, lease: lease)
                continuation.resume(returning: path)
            }
        }
    }

    // An import can supply an existing ID with different content. Publish the new file
    // without replacing bytes a live row may still need if SQLite rolls back.
    nonisolated struct ImportNameReservations: Sendable {
        let caseSensitive: Bool
        let occupied: Set<String>?
        let volumeSupportsHardLinks: Bool?

        func canCreateCanonicalFile(named filename: String) -> Bool {
            occupied?.contains(BlobStorage.comparisonName(filename, caseSensitive: caseSensitive)) == false
        }
    }

    static nonisolated func blobFilename(uniqueId: String, encrypt: Bool) -> String? {
        let name = sanitizeFilename(uniqueId)
        guard !name.isEmpty else { return nil }
        return name + (encrypt ? ".enc" : "")
    }

    static nonisolated func importNameReservations(
        for filenames: Set<String>, in storageDirectory: URL
    ) async -> ImportNameReservations {
        guard !filenames.isEmpty else {
            return ImportNameReservations(caseSensitive: false, occupied: [], volumeSupportsHardLinks: nil)
        }
        return await Task.detached(priority: .utility) {
            let directory = storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
            let volumeKeys: Set<URLResourceKey> = [.volumeSupportsCaseSensitiveNamesKey, .volumeSupportsHardLinksKey]
            let volume = (try? directory.resourceValues(forKeys: volumeKeys))
                ?? (try? storageDirectory.resourceValues(forKeys: volumeKeys))
            let caseSensitive = volume?.volumeSupportsCaseSensitiveNames == true
            let candidates = Set(filenames.map { comparisonName($0, caseSensitive: caseSensitive) })
            let occupied = try? DeckSQLManager.referencedBlobNames(
                in: storageDirectory, caseSensitive: caseSensitive, matching: candidates
            )
            return ImportNameReservations(
                caseSensitive: caseSensitive,
                occupied: occupied,
                volumeSupportsHardLinks: volume?.volumeSupportsHardLinks
            )
        }.value
    }

    nonisolated func storeForImport(
        data: Data, uniqueId: String, key: SymmetricKey?, lease: LifecycleLease, reservations: ImportNameReservations
    ) async -> (path: String, created: Bool)? {
        guard let filename = Self.blobFilename(uniqueId: uniqueId, encrypt: key != nil) else { return nil }
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume(returning: self.publishBlob(
                    data: data, filename: filename, key: key, lease: lease, reservations: reservations
                ))
            }
        }
    }

    private nonisolated func publishBlob(
        data: Data, filename: String, key: SymmetricKey?, lease: LifecycleLease, reservations: ImportNameReservations
    ) -> (path: String, created: Bool)? {
        let directory = lease.storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
        ensureDirectory(directory)
        let extensionSuffix = filename.hasSuffix(".enc") ? ".enc" : ""
        let canonical = directory.appendingPathComponent(filename)
        let hasIdenticalBlob = importBlobMatches(data, at: canonical, key: key)
        if hasIdenticalBlob == true { return (canonical.path, false) }

        guard let storedData = key.map({ SecurityService.encryptWithKey(data, using: $0) }) ?? data else { return nil }
        let alternate: URL
        if reservations.volumeSupportsHardLinks == false {
            alternate = directory.appendingPathComponent("import-\(UUID().uuidString)" + extensionSuffix)
        } else {
            let staged = directory.appendingPathComponent(".import-\(UUID().uuidString)")
            guard writeNewBlob(storedData, to: staged) else { return nil }
            defer { try? FileManager.default.removeItem(at: staged) }

            // An absent file can still be referenced by a row outside this transaction.
            var canLink = true
            if hasIdenticalBlob == nil, reservations.canCreateCanonicalFile(named: filename) {
                if Darwin.link(staged.path, canonical.path) == 0 { return (canonical.path, true) }
                let linkError = errno
                if linkError == EEXIST {
                    if importBlobMatches(data, at: canonical, key: key) == true {
                        return (canonical.path, false)
                    }
                } else {
                    guard Self.canWriteWithoutImportLink(after: linkError) else { return nil }
                    canLink = false
                }
            }

            alternate = directory.appendingPathComponent("import-\(UUID().uuidString)" + extensionSuffix)
            if canLink {
                if Darwin.link(staged.path, alternate.path) == 0 { return (alternate.path, true) }
                guard Self.canWriteWithoutImportLink(after: errno) else { return nil }
            }
        }

        // The fallback needs an exclusive create as well, even on volumes without hard links.
        guard writeNewBlob(storedData, to: alternate) else { return nil }
        return (alternate.path, true)
    }

    private nonisolated static func canWriteWithoutImportLink(after error: Int32) -> Bool {
        switch error {
        case ENOTSUP, EOPNOTSUPP, ENOSYS, EPERM, EXDEV: return true
        default: return false
        }
    }

    /// Keeps the bytes as stored, including the seal. A deleted name may already belong to a new copy.
    nonisolated struct DeletedBlob: Sendable {
        let data: Data
        let filename: String

        init?(path: String, uniqueId: String, in directory: URL, remaining: Int) {
            let root = directory.appendingPathComponent("Blobs", isDirectory: true)
            let file = URL(fileURLWithPath: path).standardizedFileURL
            guard let name = BlobStorage.blobFilename(uniqueId: uniqueId, encrypt: path.hasSuffix(".enc")),
                  file.deletingLastPathComponent().resolvingSymlinksInPath() == root.resolvingSymlinksInPath(),
                  (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else { return nil }
            let descriptor = Darwin.open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0, info.st_size <= remaining,
                  let bytes = try? handle.read(upToCount: Int(info.st_size) + 1), bytes.count == info.st_size else { return nil }
            data = bytes
            filename = name
        }
    }

    nonisolated func restore(
        _ blob: DeletedBlob, lease: LifecycleLease, reservations: ImportNameReservations
    ) -> (path: String, created: Bool)? {
        let directory = lease.storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
        ensureDirectory(directory)
        guard (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else { return nil }
        // The snapshot already contains the bytes as stored, including any encryption.
        return publishBlob(data: blob.data, filename: blob.filename, key: nil, lease: lease, reservations: reservations)
    }

    private nonisolated func writeNewBlob(_ data: Data, to url: URL) -> Bool {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            return true
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    /// A missing file can use the canonical path. Read a plaintext match in bounded chunks.
    private nonisolated func importBlobMatches(_ data: Data, at url: URL, key: SymmetricKey?) -> Bool? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return errno == ENOENT ? nil : false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }

        do {
            if let key {
                // The combined AES-GCM format contains a 12-byte nonce and 16-byte tag.
                let encodedSize = data.count + 28
                guard info.st_size == encodedSize,
                      let encoded = try handle.read(upToCount: encodedSize + 1),
                      encoded.count == encodedSize else { return false }
                return SecurityService.decryptWithKeySilently(encoded, using: key) == data
            }

            guard info.st_size == data.count else { return false }
            var index = data.startIndex
            while index < data.endIndex {
                let count = min(256 * 1024, data.endIndex - index)
                guard let bytes = try handle.read(upToCount: count), !bytes.isEmpty else { return false }
                let end = index + bytes.count
                guard data[index..<end] == bytes else { return false }
                index = end
            }
            return try handle.read(upToCount: 1)?.isEmpty ?? true
        } catch {
            return false
        }
    }
    
    /// Loads data, decrypting .enc files automatically.
    /// Items load their data without suspending, so they take the key that is in the memory.
    func load(path: String, key: SymmetricKey? = SecurityService.historyKey.key) -> Data? {
        guard isPathInBaseDirectory(path) else {
            log.warn("Refusing to load blob outside base directory: \(path)")
            return nil
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]) else {
            return nil
        }
        
        if path.hasSuffix(".enc") {
            guard let decrypted = key.flatMap({ SecurityService.decryptWithKeySilently(data, using: $0) }) else {
                log.error("Failed to decrypt blob at \(path)")
                return nil
            }
            return decrypted
        }
        
        return data
    }

    /// Background-safe variant used by list-row thumbnail generation.
    /// It avoids touching main-actor-isolated services while still supporting encrypted blobs.
    nonisolated static func loadForBackgroundThumbnail(path: String, key: SymmetricKey? = SecurityService.historyKey.key) -> Data? {
        guard isManagedBlobPathForBackgroundLoad(path) else { return nil }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]) else {
            return nil
        }
        if path.hasSuffix(".enc") {
            return key.flatMap { SecurityService.decryptWithKeySilently(data, using: $0) }
        }
        return data
    }

    nonisolated func removeUnreferenced(paths: [String], in storageDirectory: URL) async -> Int {
        guard !paths.isEmpty else { return 0 }
        return await withCheckedContinuation { continuation in
            cleanupQueue.async {
                continuation.resume(returning: Self.removeUnreferencedPaths(paths, in: storageDirectory))
            }
        }
    }

    nonisolated func clearUnreferenced(in storageDirectory: URL) async {
        await withCheckedContinuation { continuation in
            cleanupQueue.async {
                _ = Self.removeUnreferencedPaths(nil, in: storageDirectory)
                continuation.resume()
            }
        }
    }

    private nonisolated static func removeUnreferencedPaths(_ requestedPaths: [String]?, in storageDirectory: URL) -> Int {
        guard let lease = LifecycleLease.acquire(in: storageDirectory, operation: LOCK_EX) else { return 0 }
        defer { withExtendedLifetime(lease) {} }

        let root = storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
        guard let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              rootValues.isDirectory == true, rootValues.isSymbolicLink == false else { return 0 }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let caseSensitive = supportsCaseSensitiveNames(at: base)
        let fileManager = FileManager.default
        let paths: [String]
        let allReferences: Set<String>?
        if let requestedPaths {
            paths = requestedPaths
            allReferences = nil
        } else {
            do {
                let referenced = try DeckSQLManager.referencedBlobNames(in: storageDirectory, caseSensitive: caseSensitive)
                if referenced.isEmpty {
                    try fileManager.removeItem(at: root)
                    HistoryThumbnailStore.removeAll()
                    log.info("Cleared all blob files at \(root.path)")
                    return 0
                }
                paths = try fileManager.contentsOfDirectory(atPath: base.path).map {
                    base.appendingPathComponent($0).path
                }
                allReferences = referenced
            } catch {
                log.warn("Could not clear unreferenced blobs: \(error.localizedDescription)")
                return 0
            }
        }

        var candidates: [String: URL] = [:]
        // Every blob asked about, by its name, also one whose file is gone already: its thumbnails go too.
        var requested: [String: String] = [:]
        for path in paths where !path.isEmpty {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.deletingLastPathComponent().resolvingSymlinksInPath().path == base.path else { continue }
            let name = comparisonName(url.lastPathComponent, caseSensitive: caseSensitive)
            requested[name] = url.lastPathComponent
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false else { continue }
            candidates[name] = url
        }
        guard !requested.isEmpty else { return 0 }

        let referenced: Set<String>
        do {
            referenced = try allReferences ?? DeckSQLManager.referencedBlobNames(
                in: storageDirectory, caseSensitive: caseSensitive, matching: Set(requested.keys)
            )
        } catch {
            log.warn("Could not read blob references; keeping deleted items' files: \(error.localizedDescription)")
            return 0
        }

        var removed = 0
        for (name, url) in candidates where !referenced.contains(name) {
            do {
                try fileManager.removeItem(at: url)
                removed += 1
            } catch {
                log.warn("Could not remove unreferenced blob: \(error.localizedDescription)")
            }
        }
        // Thumbnails go with their blobs.
        if allReferences != nil {
            HistoryThumbnailStore.keep(blobNames: referenced) { comparisonName($0, caseSensitive: caseSensitive) }
        } else {
            HistoryThumbnailStore.remove(blobNames: requested.filter { !referenced.contains($0.key) }.map(\.value))
        }
        return removed
    }

    nonisolated static func supportsCaseSensitiveNames(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == true
    }

    nonisolated static func comparisonName(_ name: String, caseSensitive: Bool) -> String {
        caseSensitive ? name : name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    nonisolated static func resolvedBlobAliasName(at url: URL, in blobDirectory: URL) -> String? {
        var info = stat()
        let isLink = url.withUnsafeFileSystemRepresentation { path in
            guard let path, lstat(path, &info) == 0 else { return false }
            return info.st_mode & S_IFMT == S_IFLNK
        }
        guard isLink else { return nil }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.deletingLastPathComponent().path == blobDirectory.path else { return nil }
        return resolved.lastPathComponent
    }

    private nonisolated static func isManagedBlobPathForBackgroundLoad(_ path: String) -> Bool {
        let standardizedDirectory = URL(fileURLWithPath: path)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
        return standardizedDirectory.lastPathComponent == "Blobs"
    }

    nonisolated struct BlobMigrationResult: Sendable {
        let succeeded: Bool
        let writtenPaths: [String]
        let oldPathsToDelete: [String]
    }

    /// Migrates blob encryption state: true encrypts all plaintext blobs, false decrypts all encrypted ones.
    /// Does NOT delete old blob files immediately so callers can roll back cleanly if SQLite or template
    /// migration fails; callers must remove `oldPathsToDelete` on commit or `writtenPaths` on rollback.
    func migrateEncryption(encrypt: Bool, using migrationKey: SymmetricKey, lease: LifecycleLease) async -> BlobMigrationResult {
        HistoryThumbnailStore.removeAll()
        let dir = lease.storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
        return await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: dir.path) else {
                return BlobMigrationResult(succeeded: true, writtenPaths: [], oldPathsToDelete: [])
            }

            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
                return BlobMigrationResult(succeeded: false, writtenPaths: [], oldPathsToDelete: [])
            }

            var writtenPaths: [String] = []
            var oldPathsToDelete: [String] = []
            var hasError = false

            for filename in files {
                let filePath = (dir.path as NSString).appendingPathComponent(filename)
                let isEncrypted = filename.hasSuffix(".enc")

                if encrypt == isEncrypted { continue }

                guard let data = try? Data(contentsOf: URL(fileURLWithPath: filePath), options: [.mappedIfSafe]) else {
                    hasError = true
                    break
                }

                let newData: Data
                let newFilename: String

                if encrypt {
                    guard let encrypted = SecurityService.encryptWithKey(data, using: migrationKey) else {
                        hasError = true
                        break
                    }
                    newData = encrypted
                    newFilename = "\(filename).enc"
                } else {
                    guard let decrypted = SecurityService.decryptWithKey(data, using: migrationKey) else {
                        hasError = true
                        break
                    }
                    newData = decrypted
                    newFilename = String(filename.dropLast(4))  // drop .enc
                }

                let newPath = (dir.path as NSString).appendingPathComponent(newFilename)

                do {
                    try newData.write(to: URL(fileURLWithPath: newPath), options: .atomic)
                    writtenPaths.append(newPath)
                    oldPathsToDelete.append(filePath)
                } catch {
                    hasError = true
                    await log.error("Failed to migrate blob \(filename): \(error)")
                    break
                }
            }

            if hasError {
                var cleanupFailed = 0
                for path in writtenPaths {
                    if !Self.removeFileWithRetry(atPath: path) {
                        cleanupFailed += 1
                    }
                }
                if cleanupFailed > 0 {
                    await log.error("Blob migration rollback failed to remove \(cleanupFailed) staged files")
                }
                return BlobMigrationResult(succeeded: false, writtenPaths: [], oldPathsToDelete: [])
            }

            await log.info("Blob encryption migration staged: \(writtenPaths.count) files ready")
            return BlobMigrationResult(succeeded: true, writtenPaths: writtenPaths, oldPathsToDelete: oldPathsToDelete)
        }.value
    }

    @discardableResult
    nonisolated func removeMigratedPaths(_ paths: [String]) async -> Bool {
        guard !paths.isEmpty else { return true }
        return await Task.detached(priority: .utility) {
            var allRemoved = true
            for path in paths {
                if !Self.removeFileWithRetry(atPath: path) {
                    allRemoved = false
                    await log.error("Failed to remove migrated blob file: \(URL(fileURLWithPath: path).lastPathComponent)")
                }
            }
            return allRemoved
        }.value
    }

    private nonisolated static func removeFileWithRetry(atPath path: String) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return true }
        for attempt in 0..<2 {
            do {
                try fm.removeItem(atPath: path)
                return true
            } catch {
                if !fm.fileExists(atPath: path) { return true }
                if attempt == 0 {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
        }
        return !fm.fileExists(atPath: path)
    }
}
