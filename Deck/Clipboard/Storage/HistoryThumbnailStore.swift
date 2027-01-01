// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation
import os.lock

/// Card-sized pictures of the images that are stored as blobs, so that a card does not decode a large
/// original every time the panel opens. A file holds exactly the pixels that decoding the original gave
/// (LosslessPicture), and is encrypted when its blob is. It is named after its blob and is removed with
/// it (BlobStorage), with the blobs that storage maintenance finds unused, and with all blobs when a backup
/// replaces them. Writes and removals take turns on one queue, and a write whose blob is gone by then is
/// dropped. The folder is a cache: everything in it can be made again.
nonisolated enum HistoryThumbnailStore {
    /// Above this many bytes of thumbnails the oldest go.
    private static let budget = 160 * 1024 * 1024
    /// Writes and removals, in the order they were asked for.
    private static let queue = DispatchQueue(label: "com.deck.history-thumbnails", qos: .utility)
    /// Files being written, so that one picture is not written twice at once.
    private static let pending = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private static let written = OSAllocatedUnfairLock(initialState: 0)

    /// A history kept in a folder of the user's choice, perhaps on another volume, gets no copies of its
    /// pictures in this Mac's caches.
    private static var isEnabled: Bool {
        #if DEBUG
        if MemOptIsolation.storageRoot != nil { return true }
        #endif
        return !DeckUserDefaults.useCustomStorage
    }

    static var directory: URL? {
        #if DEBUG
        if let root = MemOptIsolation.storageRoot {
            return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("Thumbnails", isDirectory: true)
        }
        #endif
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let identifier = Bundle.main.bundleIdentifier else { return nil }
        return caches.appendingPathComponent(identifier, isDirectory: true).appendingPathComponent("Thumbnails", isDirectory: true)
    }

    private static func fileName(blobPath: String, pixelBounds: CGSize) -> String {
        "\((blobPath as NSString).lastPathComponent)-\(Int(pixelBounds.width))x\(Int(pixelBounds.height))"
    }

    // MARK: - Reading

    @concurrent static func load(blobPath: String, fitting pixelBounds: CGSize) async -> (image: CGImage, sourceSize: CGSize)? {
        guard isEnabled, !Task.isCancelled, let directory else { return nil }
        let url = directory.appendingPathComponent(fileName(blobPath: blobPath, pixelBounds: pixelBounds))
        guard let stored = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        guard let contents = blobPath.hasSuffix(".enc")
            ? await SecurityService.loadKey().flatMap({ SecurityService.decryptWithKeySilently(stored, using: $0) }) : stored else { return nil }
        return LosslessPicture.decode(contents)
    }

    // MARK: - Writing

    /// Keeps a thumbnail that was decoded from the original, later and off the main thread.
    static func save(_ image: CGImage, sourceSize: CGSize, blobPath: String, fitting pixelBounds: CGSize) {
        guard isEnabled, let directory else { return }
        let name = fileName(blobPath: blobPath, pixelBounds: pixelBounds)
        guard pending.withLock({ $0.insert(name).inserted }) else { return }
        let box = UncheckedSendable(image)
        queue.async {
            defer { _ = pending.withLock { $0.remove(name) } }
            let url = directory.appendingPathComponent(name)
            // A blob removed since leaves its removal queued before this, or after it and finds no file.
            guard FileManager.default.fileExists(atPath: blobPath), !FileManager.default.fileExists(atPath: url.path),
                  let contents = LosslessPicture.encode(box.value, sourceSize: sourceSize) else { return }
            guard let stored = blobPath.hasSuffix(".enc")
                ? SecurityService.historyKey.key.flatMap({ SecurityService.encryptWithKey(contents, using: $0) }) : contents else { return }
            if !FileManager.default.fileExists(atPath: directory.path) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            guard (try? stored.write(to: url, options: .atomic)) != nil else { return }
            let count = written.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 || count % 32 == 0 { trim(directory) }
        }
    }

    // MARK: - Removing

    /// The thumbnails of blobs that were removed.
    static func remove(blobNames: [String]) {
        guard !blobNames.isEmpty, let directory else { return }
        let removed = Set(blobNames.map { $0.lowercased() })
        queue.async {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names {
                guard let dash = name.lastIndex(of: "-"),
                      removed.contains(String(name[..<dash]).lowercased()) else { continue }
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    /// Keeps only the thumbnails of the blobs that are still referenced.
    static func keep(blobNames referenced: Set<String>, comparing comparisonName: @escaping @Sendable (String) -> String) {
        guard let directory else { return }
        queue.async {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names {
                guard let dash = name.lastIndex(of: "-") else { continue }
                if !referenced.contains(comparisonName(String(name[..<dash]))) {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
            }
        }
    }

    static func removeAll() {
        guard let directory else { return }
        queue.async {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Removes all cached thumbnails synchronously on the serial queue before callers expose replaced blobs.
    static func removeAllSync() {
        guard let directory else { return }
        queue.sync {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Removes all cached thumbnails on the serial queue and waits until deletion finishes.
    /// - Returns: `true` if no thumbnail files remain on disk.
    @discardableResult
    static func removeAllAndWait() async -> Bool {
        guard let directory else { return true }
        return await withCheckedContinuation { continuation in
            queue.async {
                let removed = removeDirectoryContents(at: directory)
                continuation.resume(returning: removed)
            }
        }
    }

    private static func removeDirectoryContents(at directory: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.removeItem(at: directory)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return true
        } catch let error as POSIXError where error.code == .ENOENT {
            return true
        } catch {
            // Fall back to removing individual files so no plaintext thumbnail survives a directory error.
            var allRemoved = true
            if let names = try? fm.contentsOfDirectory(atPath: directory.path) {
                for name in names {
                    do {
                        try fm.removeItem(at: directory.appendingPathComponent(name))
                    } catch {
                        allRemoved = false
                    }
                }
                _ = try? fm.removeItem(at: directory)
            } else {
                allRemoved = false
            }
            if !allRemoved {
                log.error("HistoryThumbnailStore: failed to remove cached thumbnails: \(error.localizedDescription)")
            }
            return allRemoved
        }
    }

    /// Removes the oldest thumbnails while there are more than the budget allows.
    private static func trim(_ directory: URL) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var files = urls.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.1 }
        guard total > budget else { return }
        files.sort { $0.2 < $1.2 }
        for file in files where total > budget * 3 / 4 {
            try? FileManager.default.removeItem(at: file.0)
            total -= file.1
        }
    }
}
