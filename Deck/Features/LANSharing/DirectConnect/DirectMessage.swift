// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

// MARK: - Protocol Messages

nonisolated enum DirectMessageType: String, Codable {
    case challenge
    case challengeResponse
    case authSuccess
    case authFailed
    case data           // encrypted data (secure mode)
    case plainData      // plaintext data (non-secure mode)
}

nonisolated struct DirectMessage: Codable {
    let type: DirectMessageType
    let payload: Data
}

// MARK: - Transfer Payload

nonisolated struct DirectTransferPayload: Codable, Sendable {
    let type: String
    let itemType: String
    let data: Data
    let searchText: String

    // Optional metadata (backward-compatible).
    let contentLength: Int?
    let timestamp: Int64?
    let appName: String?
    let tagName: String?
    let tagColor: String?
    let protocolVersion: Int?
    let minimumSupportedProtocolVersion: Int?
    let appVersion: String?
}

nonisolated struct DirectStreamStartPayload: Codable, Sendable {
    let kind: String            // "stream_start"
    let transferId: String      // UUID string
    let role: String            // "data" | "archive"
    let type: String            // pasteboardType
    let itemType: String        // ClipItemType
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    let tagName: String?
    let tagColor: String?

    let totalBytes: Int64
    let isEncrypted: Bool
    let protocolVersion: Int?
    let minimumSupportedProtocolVersion: Int?
    let appVersion: String?
}

nonisolated struct DirectStreamEndPayload: Codable, Sendable {
    let kind: String            // "stream_end"
    let transferId: String      // UUID string
}

// MARK: - Stream Chunk Frame (binary)

nonisolated struct StreamChunkFrame: Sendable {

    // "DCK2" (Deck Chunk v2)
    private static let magic: [UInt8] = [0x44, 0x43, 0x4B, 0x32]
    private static let version: UInt8 = 1

    private static let headerSize = 32

    let transferId: String      // UUID string
    let sequence: UInt32
    let isEncrypted: Bool
    let payload: Data

    static func parse(_ data: Data) -> StreamChunkFrame? {
        guard data.count >= headerSize else { return nil }

        // Magic
        guard data[0] == magic[0],
              data[1] == magic[1],
              data[2] == magic[2],
              data[3] == magic[3] else { return nil }

        // Version: accept current and any newer compatible frame that still keeps the same base header.
        let receivedVersion = data[4]
        guard receivedVersion >= version else { return nil }

        let flags = data[5]
        let encrypted = (flags & 0x01) != 0

        // Reserved: data[6], data[7]
        let uuidOffset = 8

        // UUID bytes (16)
        let uuidTuple: uuid_t = (
            data[uuidOffset + 0],
            data[uuidOffset + 1],
            data[uuidOffset + 2],
            data[uuidOffset + 3],
            data[uuidOffset + 4],
            data[uuidOffset + 5],
            data[uuidOffset + 6],
            data[uuidOffset + 7],
            data[uuidOffset + 8],
            data[uuidOffset + 9],
            data[uuidOffset + 10],
            data[uuidOffset + 11],
            data[uuidOffset + 12],
            data[uuidOffset + 13],
            data[uuidOffset + 14],
            data[uuidOffset + 15]
        )
        let transferId = UUID(uuid: uuidTuple).uuidString

        let seqOffset = 24
        let lenOffset = 28

        let sequence = readUInt32BE(data, at: seqOffset)
        let payloadLength = Int(readUInt32BE(data, at: lenOffset))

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

        // Magic + version
        data.append(contentsOf: magic)
        data.append(version)

        // Flags
        data.append(isEncrypted ? 0x01 : 0x00)

        // Reserved
        data.append(0x00)
        data.append(0x00)

        // UUID (16 bytes)
        let uuid = UUID(uuidString: transferId) ?? UUID()
        var uuidBytes = uuid.uuid
        withUnsafeBytes(of: &uuidBytes) { raw in
            data.append(contentsOf: raw)
        }

        // Sequence + length
        appendUInt32BE(&data, sequence)
        appendUInt32BE(&data, UInt32(payload.count))

        // Payload
        data.append(payload)
        return data
    }

    // MARK: - Binary helpers

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset + 0]) << 24
        let b1 = UInt32(data[offset + 1]) << 16
        let b2 = UInt32(data[offset + 2]) << 8
        let b3 = UInt32(data[offset + 3])
        return b0 | b1 | b2 | b3
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var v = value.bigEndian
        withUnsafeBytes(of: &v) { raw in
            data.append(contentsOf: raw)
        }
    }
}
