// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
// Lifecycle management for LAN-received file trees under Application Support/.../Deck/LANReceived/

import Foundation

nonisolated enum LANReceivedCleanup {
    static let folderComponent = "LANReceived"
    /// Default retention for extracted LAN receive directories (days).
    static let defaultRetentionDays = 30

    static func receivedRootPath(underStorageDirectory storagePath: String) -> String {
        (storagePath as NSString).appendingPathComponent(folderComponent)
    }

    /// Remove per-transfer subdirectories under LANReceived whose newest content is older than the cutoff.
    static func cleanupExpiredDirectories(storagePath: String, olderThanDays: Int = defaultRetentionDays) {
        let root = receivedRootPath(underStorageDirectory: storagePath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { return }

        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
        let cutoff = Date().addingTimeInterval(-Double(olderThanDays) * 86400)
        let fm = FileManager.default

        for name in names {
            let full = (root as NSString).appendingPathComponent(name)
            var subIsDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &subIsDir), subIsDir.boolValue else { continue }
            guard let refDate = referenceModificationDate(shallowRoot: full), refDate < cutoff else { continue }
            do {
                try fm.removeItem(atPath: full)
                Task { @MainActor in
                    await log.info("LANReceivedCleanup: removed expired directory \(name)")
                }
            } catch {
                Task { @MainActor in
                    await log.warn("LANReceivedCleanup: failed to remove \(full): \(error.localizedDescription)")
                }
            }
        }
    }

    /// Remove extraction staging directories left behind by crashes or older failed receive attempts.
    ///
    /// Normal receive failures delete their staging folder immediately. This startup cleanup is a
    /// second line of defense for interrupted transactional receives.
    static func cleanupStaleStagingDirectories(storagePath: String) {
        let root = receivedRootPath(underStorageDirectory: storagePath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { return }

        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root) else { return }
        for name in names where name.hasPrefix(LANFileArchiver.extractionStagingPrefix) {
            let full = (root as NSString).appendingPathComponent(name)
            var subIsDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &subIsDir), subIsDir.boolValue else { continue }
            do {
                try fm.removeItem(atPath: full)
                Task { @MainActor in
                    await log.info("LANReceivedCleanup: removed stale staging directory \(name)")
                }
            } catch {
                Task { @MainActor in
                    await log.warn("LANReceivedCleanup: failed to remove stale staging directory \(full): \(error.localizedDescription)")
                }
            }
        }
    }

    /// After deleting a clipboard item, remove on-disk files that live under LANReceived and prune empty parents.
    static func removeArtifactsForDeletedClipboardItem(paths: [String]) {
        let fm = FileManager.default
        let marker = "/" + folderComponent + "/"
        for raw in paths {
            let norm = (raw as NSString).standardizingPath
            guard norm.contains(marker) else { continue }
            guard fm.fileExists(atPath: norm) else { continue }
            do {
                try fm.removeItem(atPath: norm)
            } catch {
                Task { @MainActor in
                    await log.debug("LANReceivedCleanup: could not remove \(norm): \(error.localizedDescription)")
                }
            }
            pruneEmptyParents(fromDeletedPath: norm)
        }
    }

    // MARK: - Private

    /// Newest modification date among the directory and its immediate children (cheap vs full recursion).
    private static func referenceModificationDate(shallowRoot path: String) -> Date? {
        let fm = FileManager.default
        guard let dirAttrs = try? fm.attributesOfItem(atPath: path),
              let dirDate = dirAttrs[.modificationDate] as? Date else { return nil }
        var maxDate = dirDate
        guard let kids = try? fm.contentsOfDirectory(atPath: path) else { return maxDate }
        for kid in kids.prefix(512) {
            let p = (path as NSString).appendingPathComponent(kid)
            guard let a = try? fm.attributesOfItem(atPath: p),
                  let md = a[.modificationDate] as? Date else { continue }
            if md > maxDate { maxDate = md }
        }
        return maxDate
    }

    private static func pruneEmptyParents(fromDeletedPath removedPath: String) {
        let fm = FileManager.default
        var current = (removedPath as NSString).deletingLastPathComponent
        while !current.isEmpty {
            let leaf = (current as NSString).lastPathComponent
            if leaf == folderComponent { break }
            let contents = (try? fm.contentsOfDirectory(atPath: current)) ?? []
            if contents.isEmpty {
                try? fm.removeItem(atPath: current)
            } else {
                break
            }
            current = (current as NSString).deletingLastPathComponent
        }
    }
}
