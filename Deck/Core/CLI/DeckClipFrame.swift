// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Frames between Deck and deckclip: `DE CC`, the length of what follows as four big-endian bytes,
/// then the bytes. The Rust side is deckclip-protocol's `codec`.
nonisolated enum DeckClipFrame {
    static let magic: [UInt8] = [0xDE, 0xCC]
    static let headerSize = 6
    /// The largest frame either side accepts once the other has proved itself.
    static let maxSize = 16 * 1024 * 1024
    /// The largest frame of the handshake.
    static let maxHandshakeSize = 4 * 1024

    enum Failure: Error, Equatable {
        case notAFrame
        case tooLarge(Int)
    }

    /// The header of a frame that carries `length` bytes.
    static func header(length: Int) -> Data {
        var data = Data(magic)
        withUnsafeBytes(of: UInt32(length).bigEndian) { data.append(contentsOf: $0) }
        return data
    }
}

/// Bytes from a socket, taken apart into frames.
nonisolated struct DeckClipFrameBuffer {
    private var bytes = Data()
    private var readOffset = 0

    mutating func append(_ data: Data) {
        if readOffset == bytes.count {
            bytes.removeAll(keepingCapacity: bytes.count <= 65_536)
            readOffset = 0
        }
        bytes.append(data)
    }

    /// The next complete frame's bytes; nil until it has all arrived.
    mutating func next(limit: Int) throws(DeckClipFrame.Failure) -> Data? {
        let available = bytes.count - readOffset
        guard available > 0 else { return nil }
        let baseIndex = bytes.startIndex + readOffset
        if bytes[baseIndex] != DeckClipFrame.magic[0] { throw .notAFrame }
        if available >= 2 && bytes[baseIndex + 1] != DeckClipFrame.magic[1] { throw .notAFrame }
        guard available >= DeckClipFrame.headerSize else { return nil }
        let length = (Int(bytes[baseIndex + 2]) << 24)
            | (Int(bytes[baseIndex + 3]) << 16)
            | (Int(bytes[baseIndex + 4]) << 8)
            | Int(bytes[baseIndex + 5])
        guard length <= limit else { throw .tooLarge(length) }
        let total = DeckClipFrame.headerSize + length
        guard available >= total else { return nil }
        let bodyStart = baseIndex + DeckClipFrame.headerSize
        let frame = Data(bytes[bodyStart..<(bodyStart + length)])
        readOffset += total
        if readOffset == bytes.count {
            bytes.removeAll(keepingCapacity: bytes.count <= 65_536)
            readOffset = 0
        } else if readOffset >= 4096 && readOffset * 2 >= bytes.count {
            bytes.removeSubrange(bytes.startIndex..<(bytes.startIndex + readOffset))
            readOffset = 0
        }
        return frame
    }
}
