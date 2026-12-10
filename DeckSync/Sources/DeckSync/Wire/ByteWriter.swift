// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// Writes the binary format of DeckSync. Numbers are little-endian, lengths are varints.
public struct ByteWriter {
    public private(set) var data: Data

    public init(capacity: Int = 256) {
        data = Data()
        data.reserveCapacity(capacity)
    }

    public mutating func byte(_ value: UInt8) {
        data.append(value)
    }

    public mutating func uint64(_ value: UInt64) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    public mutating func varint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            data.append(UInt8(truncatingIfNeeded: rest) | 0x80)
            rest >>= 7
        }
        data.append(UInt8(rest))
    }

    public mutating func bytes(_ value: Data) {
        varint(UInt64(value.count))
        data.append(value)
    }

    /// Without a length. The reader has to know it.
    mutating func raw(_ value: Data) {
        data.append(value)
    }

    public mutating func string(_ value: String) {
        bytes(Data(value.utf8))
    }

    public mutating func stamp(_ value: Stamp) {
        uint64(value.time)
        uint64(value.device)
    }
}
