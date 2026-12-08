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

    mutating func append(_ data: Data) {
        bytes.append(data)
    }

    /// The next complete frame's bytes; nil until it has all arrived.
    mutating func next(limit: Int) throws(DeckClipFrame.Failure) -> Data? {
        guard bytes.prefix(2).elementsEqual(DeckClipFrame.magic.prefix(bytes.count)) else { throw .notAFrame }
        guard bytes.count >= DeckClipFrame.headerSize else { return nil }
        let length = bytes.dropFirst(2).prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard length <= limit else { throw .tooLarge(length) }
        let end = DeckClipFrame.headerSize + length
        guard bytes.count >= end else { return nil }
        let frame = Data(bytes.dropFirst(DeckClipFrame.headerSize).prefix(length))
        bytes = Data(bytes.dropFirst(end))
        return frame
    }
}
