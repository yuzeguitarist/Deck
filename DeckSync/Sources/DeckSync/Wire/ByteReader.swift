// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// Reads what `ByteWriter` wrote. Every length is checked against what is left.
public struct ByteReader {
    private let data: Data
    private var position: Data.Index

    public init(_ data: Data) {
        self.data = data
        position = data.startIndex
    }

    public var isAtEnd: Bool { position == data.endIndex }

    public mutating func byte() throws(WireError) -> UInt8 {
        guard position < data.endIndex else { throw .truncated }
        defer { position += 1 }
        return data[position]
    }

    public mutating func uint64() throws(WireError) -> UInt64 {
        let slice = try take(8)
        var value: UInt64 = 0
        for (index, byte) in slice.enumerated() {
            value |= UInt64(byte) << (8 * index)
        }
        return value
    }

    public mutating func varint() throws(WireError) -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, to: 64, by: 7) {
            let next = try byte()
            let bits = UInt64(next & 0x7F)
            guard shift < 63 || bits <= 1 else { throw .malformed }
            value |= bits << shift
            if next & 0x80 == 0 { return value }
        }
        throw .malformed
    }

    public mutating func bytes() throws(WireError) -> Data {
        let count = try varint()
        guard let count = Int(exactly: count) else { throw .malformed }
        return Data(try take(count))
    }

    mutating func raw(_ count: Int) throws(WireError) -> Data { Data(try take(count)) }

    var left: Int { data.distance(from: position, to: data.endIndex) }

    public mutating func string() throws(WireError) -> String {
        guard let value = String(data: try bytes(), encoding: .utf8) else { throw .malformed }
        return value
    }

    public mutating func stamp() throws(WireError) -> Stamp {
        Stamp(time: try uint64(), device: try uint64())
    }

    private mutating func take(_ count: Int) throws(WireError) -> Data.SubSequence {
        guard count >= 0, count <= data.distance(from: position, to: data.endIndex) else { throw .truncated }
        let end = data.index(position, offsetBy: count)
        defer { position = end }
        return data[position..<end]
    }
}
