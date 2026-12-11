// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

enum Col {
    // Column descriptors are immutable constants; Expression has been Sendable since SQLite.swift 0.16.0.
    nonisolated static let id = Expression<Int64>("id")
    nonisolated static let uniqueId = Expression<String>("unique_id")
    nonisolated static let type = Expression<String>("type")
    nonisolated static let itemType = Expression<String>("item_type")
    nonisolated static let data = Expression<Data>("data")
    nonisolated static let previewData = Expression<Data?>("preview_data")
    nonisolated static let previewDataBlob = Expression<Blob?>(previewData)
    nonisolated static let previewDataLength = Expression<Int>(literal: "COALESCE(length(preview_data), 0)")
    nonisolated static let clipboardRepresentations = Expression<Data?>("clipboard_representations")
    nonisolated static let hasClipboardRepresentations = Expression<Bool>(literal: "clipboard_representations IS NOT NULL")
    nonisolated static let ts = Expression<Int64>("timestamp")
    nonisolated static let appPath = Expression<String>("app_path")
    nonisolated static let appName = Expression<String>("app_name")
    nonisolated static let customTitle = Expression<String?>("custom_title")
    nonisolated static let sourceAnchor = Expression<String?>("source_anchor")
    nonisolated static let searchText = Expression<String>("search_text")
    nonisolated static let length = Expression<Int>("content_length")
    nonisolated static let tagId = Expression<Int>("tag_id")
    nonisolated static let blobPath = Expression<String?>("blob_path")
    nonisolated static let isTemporary = Expression<Bool>("is_temporary")
    nonisolated static let isEncrypted = Expression<Bool>("is_encrypted")
    nonisolated static let receivedFromLan = Expression<Bool>("received_from_lan")
}

enum EmbeddingCol {
    nonisolated static let id = Expression<Int64>("id")
    nonisolated static let textHash = Expression<String>("text_hash")
    nonisolated static let embedding = Expression<Data>("embedding")
}
