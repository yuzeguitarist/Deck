// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

// MARK: - Protocol Messages (DirectConnect v3)

nonisolated enum DirectMessageType: String, Codable, Sendable {
    case challenge
    case challengeResponse
    case authSuccess
    case authFailed
    case data           // AEAD-encrypted data (secure mode)
    case plainData      // plaintext data (non-secure mode, requires user confirmation)
}

nonisolated struct DirectMessage: Codable, Sendable {
    let type: DirectMessageType
    /// Bound into AEAD AAD for `.data` envelopes (`inline`, `stream_start`, `stream_end`).
    let transferId: String?
    let kind: String?
    /// Per-session monotonically increasing envelope sequence number for replay protection.
    let sequence: UInt32?
    let payload: Data

    init(
        type: DirectMessageType,
        payload: Data,
        transferId: String? = nil,
        kind: String? = nil,
        sequence: UInt32? = nil
    ) {
        self.type = type
        self.transferId = transferId
        self.kind = kind
        self.sequence = sequence
        self.payload = payload
    }
}

// MARK: - Mutual PSK Handshake Payloads (v3, N04)

nonisolated struct DirectHandshakeChallenge: Codable, Sendable {
    let protocolVersion: Int
    let minimumSupportedProtocolVersion: Int
    let appVersion: String
    let sessionId: Data      // 16 random bytes
    let serverNonce: Data    // 32 random bytes
}

nonisolated struct DirectHandshakeResponse: Codable, Sendable {
    let protocolVersion: Int
    let minimumSupportedProtocolVersion: Int
    let appVersion: String
    let clientNonce: Data    // 32 random bytes
    let clientProof: Data    // 32-byte HMAC-SHA256
}

nonisolated struct DirectHandshakeAccept: Codable, Sendable {
    let serverProof: Data    // 32-byte HMAC-SHA256
}

// MARK: - Transfer Payloads (v3)

nonisolated struct DirectTransferPayload: LANItemTagPayload {
    let type: String
    let itemType: String
    let data: Data
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    var tagName: String?
    var tagColor: String?
    var tagRole: LANSharedTag.Role?
    let protocolVersion: Int
    let minimumSupportedProtocolVersion: Int
    let appVersion: String
}

nonisolated struct DirectStreamStartPayload: LANItemTagPayload {
    let kind: String            // "stream_start"
    let transferId: String      // UUID string
    let role: String            // "data" | "archive"
    let type: String            // pasteboardType
    let itemType: String        // ClipItemType
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    var tagName: String?
    var tagColor: String?
    var tagRole: LANSharedTag.Role?
    let totalBytes: Int64
    let protocolVersion: Int
    let minimumSupportedProtocolVersion: Int
    let appVersion: String
}

nonisolated struct DirectStreamEndPayload: Codable, Sendable {
    let kind: String            // "stream_end"
    let transferId: String      // UUID string
    let totalChunks: UInt32
    let totalBytes: Int64
    let sha256: Data            // 32-byte SHA-256 of complete plaintext stream (N06 / D08 / N08)
}

// MARK: - Stream Chunk Frame (binary v3)

nonisolated struct StreamChunkFrame: Sendable {
    // "DCK3" (Deck Chunk v3 — intentionally incompatible with 1.4.7 DCK2)
    private static let magic: [UInt8] = [0x44, 0x43, 0x4B, 0x33]
    private static let version: UInt8 = 3
    private static let headerSize = 32

    let transferId: String
    let sequence: UInt32
    let isEncrypted: Bool
    let payload: Data

    static func parse(_ data: Data) -> StreamChunkFrame? {
        guard data.count >= headerSize else { return nil }
        guard data[0] == magic[0],
              data[1] == magic[1],
              data[2] == magic[2],
              data[3] == magic[3] else { return nil }
        guard data[4] == version else { return nil }

        let flags = data[5]
        let encrypted = (flags & 0x01) != 0

        let uuidOffset = 8
        let uuidTuple: uuid_t = (
            data[uuidOffset + 0], data[uuidOffset + 1], data[uuidOffset + 2], data[uuidOffset + 3],
            data[uuidOffset + 4], data[uuidOffset + 5], data[uuidOffset + 6], data[uuidOffset + 7],
            data[uuidOffset + 8], data[uuidOffset + 9], data[uuidOffset + 10], data[uuidOffset + 11],
            data[uuidOffset + 12], data[uuidOffset + 13], data[uuidOffset + 14], data[uuidOffset + 15]
        )
        let transferId = UUID(uuid: uuidTuple).uuidString

        let sequence = readUInt32BE(data, at: 24)
        let payloadLength = Int(readUInt32BE(data, at: 28))
        guard payloadLength >= 0, data.count == headerSize + payloadLength else { return nil }

        let payload = data.subdata(in: headerSize..<(headerSize + payloadLength))
        return StreamChunkFrame(
            transferId: transferId,
            sequence: sequence,
            isEncrypted: encrypted,
            payload: payload
        )
    }

    static func build(transferId: String, sequence: UInt32, isEncrypted: Bool, payload: Data) -> Data {
        var data = Data(capacity: headerSize + payload.count)
        data.append(contentsOf: magic)
        data.append(version)
        data.append(isEncrypted ? 0x01 : 0x00)
        data.append(0x00)
        data.append(0x00)

        let uuid = UUID(uuidString: transferId) ?? UUID()
        var uuidBytes = uuid.uuid
        withUnsafeBytes(of: &uuidBytes) { raw in
            data.append(contentsOf: raw)
        }

        appendUInt32BE(&data, sequence)
        appendUInt32BE(&data, UInt32(payload.count))
        data.append(payload)
        return data
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset + 0]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var v = value.bigEndian
        withUnsafeBytes(of: &v) { raw in
            data.append(contentsOf: raw)
        }
    }
}
