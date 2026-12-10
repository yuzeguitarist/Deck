// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation
import UniformTypeIdentifiers

/// The data of clips from Deck's own history, for other devices.
nonisolated struct HistoryBlobSource: ClipBlobSource {
    struct Content: Sendable {
        /// A file of the clip is given as a file, which is read a slice at a time.
        let original: Original
        /// The uniform type identifier of the data.
        let type: String
        let fileName: String?
    }

    let store: DeckSQLManager

    func blob(for clipID: String) async throws -> Original? {
        guard let record = try await store.historyRecords([clipID]).first else { return nil }
        return try await content(of: record)?.original
    }

    /// Nil when the clip cannot leave this Mac or its data is gone.
    func content(of record: HistoryRecord) async throws -> Content? {
        guard record.canLeave, let payload = try await store.historyPayload(record.uniqueId) else { return nil }
        if record.isFile { return Self.file(String(decoding: payload.data, as: UTF8.self), isImage: record.isImage) }
        guard !payload.data.isEmpty else { return nil }
        return Content(original: .data(record.isImage ? payload.data : payload.blob), type: record.type, fileName: nil)
    }

    /// The one file of a clip, when there is one of up to 2 GB (rejecting symlinks in every path component, N12).
    private static func file(_ paths: String, isImage: Bool) -> Content? {
        let paths = ClipboardItem.parseClipboardFilePaths(paths)
        guard paths.count == 1 else { return nil }
        let normalized = ClipboardItem.normalizeFilePath(paths[0])
        guard !containsUserSymlinkComponent(in: normalized) else { return nil }

        let canonicalPath = canonicalPathForRegularFile(normalized)
        guard let canonicalPath else { return nil }
        let url = URL(fileURLWithPath: canonicalPath)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= CloudBlobs.sizeLimit else { return nil }
        let type = values.contentType ?? .data
        guard !isImage || type.conforms(to: .image) else { return nil }
        return Content(original: .file(url), type: type.identifier, fileName: url.lastPathComponent)
    }

    /// Walks every path component (allowing macOS's standard top-level `/var`, `/tmp`, `/etc` -> `/private/*`
    /// system symlinks) and returns `true` if any component is a symbolic link.
    private static func containsUserSymlinkComponent(in path: String) -> Bool {
        // Standardize BEFORE expanding `/var`/`/tmp`/`/etc` because `URL.standardizedFileURL` on macOS
        // collapses `/private/var/...` back to `/var/...`.
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let expanded: String
        if standardized.hasPrefix("/var/") || standardized.hasPrefix("/tmp/") || standardized.hasPrefix("/etc/") {
            expanded = "/private" + standardized
        } else {
            expanded = standardized
        }
        guard expanded.hasPrefix("/") else { return true }
        let components = expanded.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return true }
        var current = ""
        for component in components {
            current += "/" + component
            var st = stat()
            guard lstat(current, &st) == 0 else { return true }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                return true
            }
        }
        return false
    }

    /// Opens the candidate file with `O_NOFOLLOW`, verifies `S_ISREG`, and returns its kernel-resolved canonical path.
    private static func canonicalPathForRegularFile(_ path: String) -> String? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        let length = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
