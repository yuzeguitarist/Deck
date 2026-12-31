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

nonisolated struct MultipeerResourceManifestPayload: LANItemTagPayload {
    let transferId: String
    let role: String          // "data" | "archive"
    let pasteboardType: String
    let itemType: String
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    let isEncrypted: Bool
    var tagName: String?
    var tagColor: String?
    var tagRole: LANSharedTag.Role?
    let protocolVersion: Int
}

nonisolated struct TransferPayload: LANItemTagPayload {
    let type: String           // pasteboardType
    let itemType: String       // ClipItemType
    let data: Data
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    var tagName: String?
    var tagColor: String?
    var tagRole: LANSharedTag.Role?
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
    private let groupName: String
    private let groupColor: String
    private let tagRole: LANSharedTag.Role?
    let items: [GroupItemPayload]
    let protocolVersion: Int

    init(tag: LANSharedTag, items: [GroupItemPayload], protocolVersion: Int) {
        groupName = tag.name
        groupColor = tag.colorHex
        tagRole = tag.role
        self.items = items
        self.protocolVersion = protocolVersion
    }

    var tag: LANSharedTag { LANSharedTag(name: groupName, colorHex: groupColor, role: tagRole) }
}
