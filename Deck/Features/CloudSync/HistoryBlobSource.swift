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

    /// The one file of a clip, when there is one of up to 2 GB (rejecting symlinks, N12).
    private static func file(_ paths: String, isImage: Bool) -> Content? {
        let paths = ClipboardItem.parseClipboardFilePaths(paths)
        guard paths.count == 1 else { return nil }
        let rawURL = URL(fileURLWithPath: ClipboardItem.normalizeFilePath(paths[0]))
        if (try? rawURL.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            return nil
        }
        let url = rawURL.resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= CloudBlobs.sizeLimit else { return nil }
        let type = values.contentType ?? .data
        guard !isImage || type.conforms(to: .image) else { return nil }
        return Content(original: .file(url), type: type.identifier, fileName: url.lastPathComponent)
    }
}
