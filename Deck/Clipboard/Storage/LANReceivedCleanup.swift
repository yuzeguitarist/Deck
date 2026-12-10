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

    /// After deleting a clipboard item, remove on-disk files that live strictly inside Deck's
    /// `<storage>/LANReceived/` directory (never matching arbitrary user folders named `LANReceived`)
    /// and prune empty parents up to `LANReceived` (N12).
    static func removeArtifactsForDeletedClipboardItem(
        paths: [String],
        storagePath: String? = nil
    ) {
        let fm = FileManager.default
        let resolvedStorage = storagePath ?? DeckSQLManager.shared.getStorageDirectory()
        let rootURL = URL(fileURLWithPath: receivedRootPath(underStorageDirectory: resolvedStorage), isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"

        for raw in paths {
            let candidateURL = URL(fileURLWithPath: raw).standardizedFileURL
            let resolvedParent = candidateURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            let resolvedCandidate = resolvedParent.appendingPathComponent(candidateURL.lastPathComponent).standardizedFileURL
            guard resolvedCandidate.path.hasPrefix(rootPrefix),
                  resolvedCandidate.path != rootURL.path else {
                continue
            }
            guard fm.fileExists(atPath: resolvedCandidate.path) else { continue }
            do {
                try fm.removeItem(atPath: resolvedCandidate.path)
            } catch {
                Task { @MainActor in
                    await log.debug("LANReceivedCleanup: could not remove \(resolvedCandidate.lastPathComponent): \(error.localizedDescription)")
                }
            }
            pruneEmptyParents(fromDeletedPath: resolvedCandidate.path, stoppingAt: rootURL.path)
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

    private static func pruneEmptyParents(fromDeletedPath removedPath: String, stoppingAt rootPath: String) {
        let fm = FileManager.default
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var current = (removedPath as NSString).deletingLastPathComponent
        while !current.isEmpty, current != rootPath, current.hasPrefix(rootPrefix) {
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
