// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SQLite

extension StorageMaintenanceService {
    @MainActor
    func scanMissingFileURLItems(storageDirectory: URL) async -> [Int64] {
        let fileURLType = NSPasteboard.PasteboardType.fileURL.rawValue
        let batchSize = 500

        var lastSeenID = Int64.max
        var missingIds: [Int64] = []
        missingIds.reserveCapacity(64)

        while true {
            let rows = await DeckSQLManager.shared.search(
                filter: (Col.type == fileURLType) && (Col.id < lastSeenID),
                order: [Col.id.desc],
                limit: batchSize,
                storageDirectory: storageDirectory
            )
            if rows.isEmpty { break }
            if let lastID = try? rows.last?.get(Col.id) {
                lastSeenID = lastID
            }

            let items = await DeckSQLManager.shared.mapRowsToClipboardItems(rows, loadFullData: false)
            // ClipboardItem is main-actor isolated; snapshot lightweight data on MainActor,
            // then do file existence checks off the main thread.
            let snapshots = items.compactMap { item -> (id: Int64, paths: [String])? in
                guard let id = item.id else { return nil }
                let paths = item.normalizedFilePaths
                guard !paths.isEmpty else { return nil }
                return (id, paths)
            }
            let ids = await Task.detached(priority: .utility) {
                snapshots.compactMap { snapshot in
                    let exists = snapshot.paths.contains { FileManager.default.fileExists(atPath: $0) }
                    return exists ? nil : snapshot.id
                }
            }.value
            missingIds.append(contentsOf: ids)

            if rows.count < batchSize { break }

            await Task.yield()
        }

        return missingIds
    }

    func scanBrokenBlobRecords(blobBaseDirectory: URL) async -> [Int64] {
        let records = await DeckSQLManager.shared.fetchBlobRecords(
            storageDirectory: blobBaseDirectory.deletingLastPathComponent()
        )
        guard !records.isEmpty else { return [] }

        var broken: [Int64] = []
        broken.reserveCapacity(32)

        for rec in records {
            let storedURL = URL(fileURLWithPath: rec.blobPath)
            if FileManager.default.fileExists(atPath: storedURL.path) {
                continue
            }

            let filename = storedURL.lastPathComponent
            let expected = blobBaseDirectory.appendingPathComponent(filename)
            if !FileManager.default.fileExists(atPath: expected.path) {
                broken.append(rec.id)
            }
        }
        return broken
    }

    struct CleanupResult: Sendable {
        let removedCount: Int
        let removedBytes: Int64
        let warnings: [String]
    }

    func cleanupOrphanBlobs(blobBaseDirectory: URL) async -> CleanupResult {
        await Task.detached(priority: .utility) {
            let empty = CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
            let storageDirectory = blobBaseDirectory.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: blobBaseDirectory.path),
                  FileManager.default.fileExists(atPath: storageDirectory.appendingPathComponent("Deck.sqlite3").path),
                  let lease = BlobStorage.LifecycleLease.acquire(
                    in: storageDirectory, operation: LOCK_EX | LOCK_NB
                  ) else { return empty }
            defer { withExtendedLifetime(lease) {} }

            guard let rootValues = try? blobBaseDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  rootValues.isDirectory == true, rootValues.isSymbolicLink == false else { return empty }
            let caseSensitive = BlobStorage.supportsCaseSensitiveNames(at: blobBaseDirectory)
            guard let referencedNames = try? DeckSQLManager.referencedBlobNames(
                in: lease.storageDirectory, caseSensitive: caseSensitive
            ) else {
                log.warn("Storage maintenance could not read blob references; skipping orphan cleanup")
                return empty
            }

            var removedCount = 0
            var removedBytes: Int64 = 0
            var warnings: [String] = []

            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey]
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: blobBaseDirectory,
                includingPropertiesForKeys: Array(keys)
            )) ?? []

            for fileURL in contents {
                guard let values = try? fileURL.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink == false else {
                    continue
                }
                let name = fileURL.lastPathComponent
                // A crash can leave a staging file behind. The exclusive lease excludes active writers.
                let hidden = name.hasPrefix(".") || values.isHidden == true
                guard !hidden || Self.isStagedBlobFilename(name) else { continue }
                if referencedNames.contains(BlobStorage.comparisonName(name, caseSensitive: caseSensitive)) { continue }

                let size = Int64(values.fileSize ?? 0)
                do {
                    try FileManager.default.removeItem(at: fileURL)
                    removedCount += 1
                    removedBytes += size
                } catch {
                    warnings.append(String(format: NSLocalizedString("删除孤儿 blob 失败：%@", comment: "Failed to delete orphan blob"), name))
                }
            }
            // So do the thumbnails of blobs that are gone, however they went.
            HistoryThumbnailStore.keep(blobNames: referencedNames) { BlobStorage.comparisonName($0, caseSensitive: caseSensitive) }

            return CleanupResult(removedCount: removedCount, removedBytes: removedBytes, warnings: warnings)
        }.value
    }

    private nonisolated static func isStagedBlobFilename(_ name: String) -> Bool {
        guard let prefix = [".import-", ".restore-"].first(where: name.hasPrefix) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    func cleanupOldLogs() -> CleanupResult {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }
        let logsDir = appSupport.appendingPathComponent("Deck/Logs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: logsDir.path) else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }

        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        return Self.removeFiles(in: logsDir, olderThan: cutoff, allowedExtensions: ["log"])
    }

    func cleanupCachesAndTemps() -> CleanupResult {
        var totalRemoved = 0
        var totalBytes: Int64 = 0
        var warnings: [String] = []

        // Update artifacts cache (safe to wipe)
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let updatesDir = caches.appendingPathComponent("Deck/Updates", isDirectory: true)
            let r = Self.removeAllContents(in: updatesDir)
            totalRemoved += r.removedCount
            totalBytes += r.removedBytes
            warnings.append(contentsOf: r.warnings)
        }

        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let exportTemp = appSupport.appendingPathComponent("Deck/ExportTemp", isDirectory: true)
            let r = Self.removeAllContents(in: exportTemp)
            totalRemoved += r.removedCount
            totalBytes += r.removedBytes
            warnings.append(contentsOf: r.warnings)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DeckDragExport", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-60 * 60) // 1 hour
        let r = Self.removeFiles(in: tempDir, olderThan: cutoff, allowedExtensions: nil)
        totalRemoved += r.removedCount
        totalBytes += r.removedBytes
        warnings.append(contentsOf: r.warnings)

        return CleanupResult(removedCount: totalRemoved, removedBytes: totalBytes, warnings: warnings)
    }

    // MARK: - File Helpers

    static func directorySize(at url: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]
        let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        var total: Int64 = 0
        while let fileURL = enumerator?.nextObject() as? URL {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            if let s = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize {
                total += Int64(s)
            }
        }
        return total
    }

    static func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            ?? (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64)
            ?? 0
    }

    private static func removeFiles(in directory: URL, olderThan cutoff: Date, allowedExtensions: [String]?) -> CleanupResult {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var removedCount = 0
        var removedBytes: Int64 = 0
        var warnings: [String] = []

        for url in contents {
            let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .contentModificationDateKey, .fileSizeKey
            ])
            guard values?.isRegularFile == true else { continue }

            if let allowedExtensions {
                let ext = url.pathExtension.lowercased()
                if !allowedExtensions.contains(ext) { continue }
            }

            let modDate = values?.contentModificationDate ?? Date.distantPast
            guard modDate < cutoff else { continue }

            let size = Int64(values?.fileSize ?? 0)
            do {
                try FileManager.default.removeItem(at: url)
                removedCount += 1
                removedBytes += size
            } catch {
                warnings.append(String(format: NSLocalizedString("删除文件失败：%@", comment: "Failed to remove file"), url.lastPathComponent))
            }
        }

        return CleanupResult(removedCount: removedCount, removedBytes: removedBytes, warnings: warnings)
    }

    private static func removeAllContents(in directory: URL) -> CleanupResult {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var removedCount = 0
        var removedBytes: Int64 = 0
        var warnings: [String] = []

        for url in contents {
            let size = fileSize(at: url)
            do {
                try FileManager.default.removeItem(at: url)
                removedCount += 1
                removedBytes += size
            } catch {
                warnings.append(String(format: NSLocalizedString("清理缓存失败：%@", comment: "Failed to clear cache"), url.lastPathComponent))
            }
        }
        return CleanupResult(removedCount: removedCount, removedBytes: removedBytes, warnings: warnings)
    }
}
