// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Layer-2 directional AEAD envelope encrypting both payload bytes and sensitive metadata (`searchText`, tags, appName) (N23).
nonisolated struct MultipeerEncryptedEnvelope: Codable, Sendable {
    let v: Int
    let kind: String          // "item" | "group" | "resource_manifest"
    let transferId: String
    let sequence: UInt32
    let ciphertext: Data
}

nonisolated struct MultipeerResourceManifestPayload: Codable, Sendable {
    let transferId: String
    let role: String          // "data" | "archive"
    let pasteboardType: String
    let itemType: String
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    let isEncrypted: Bool
    let tagName: String?
    let tagColor: String?
    let protocolVersion: Int
}

nonisolated struct TransferPayload: Codable, Sendable {
    let type: String           // pasteboardType
    let itemType: String       // ClipItemType
    let data: Data
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    let tagName: String?
    let tagColor: String?
    let protocolVersion: Int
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
    let protocolVersion: Int
}
