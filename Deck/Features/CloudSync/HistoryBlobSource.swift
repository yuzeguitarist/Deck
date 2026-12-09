// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation
import UniformTypeIdentifiers

/// The data of clips from Deck's own history, for other devices.
nonisolated struct HistoryBlobSource: ClipBlobSource {
    struct Content: Sendable {
        let payload: ClipPayload
        /// The uniform type identifier of the data.
        let type: String
        let fileName: String?
    }

    let store: DeckSQLManager

    /// The largest original that leaves this Mac or comes to it. It is held in memory as a whole.
    static let sizeLimit = 45 * 1024 * 1024

    func blob(for clipID: String) async throws -> Data? {
        guard let record = try await store.historyRecords([clipID]).first else { return nil }
        return try await content(of: record)?.payload.blob
    }

    /// Nil when the clip cannot leave this Mac or its data is gone.
    func content(of record: HistoryRecord) async throws -> Content? {
        guard record.canLeave, let payload = try await store.historyPayload(record.uniqueId) else { return nil }
        if record.isFile { return Self.pictureFile(String(decoding: payload.data, as: UTF8.self)) }
        guard !payload.data.isEmpty else { return nil }
        return Content(payload: record.isImage ? ClipPayload(data: payload.data) : payload, type: record.type, fileName: nil)
    }

    /// The one file of a clip, when it is a picture.
    private static func pictureFile(_ paths: String) -> Content? {
        let paths = ClipboardItem.parseClipboardFilePaths(paths)
        guard paths.count == 1 else { return nil }
        let url = URL(fileURLWithPath: ClipboardItem.normalizeFilePath(paths[0])).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= sizeLimit,
              let type = values.contentType, type.conforms(to: .image),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Content(payload: ClipPayload(data: data), type: type.identifier, fileName: url.lastPathComponent)
    }
}
