// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct TransferPayload: Codable, Sendable {
    let type: String           // pasteboardType
    let itemType: String       // ClipItemType
    let data: Data             // Actual data (may be encrypted)
    let searchText: String
    let isEncrypted: Bool

    // Optional metadata (backward-compatible).
    let contentLength: Int?
    let timestamp: Int64?
    let appName: String?
    let tagName: String?
    let tagColor: String?
}

nonisolated struct GroupItemPayload: Codable, Sendable {
    let type: String           // pasteboardType
    let itemType: String       // ClipItemType
    let data: Data
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
}

nonisolated struct GroupTransferPayload: Codable, Sendable {
    let groupName: String
    let groupColor: String     // Group color (hex)
    let items: [GroupItemPayload]
    let isEncrypted: Bool
}
