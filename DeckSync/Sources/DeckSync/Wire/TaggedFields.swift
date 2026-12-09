// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A list of numbered values for what changes as a whole. A reader skips numbers that it
/// does not know, so later versions can add some.
struct TaggedWriter {
    private var writer = ByteWriter()

    mutating func put(_ tag: UInt8, _ value: Data?) {
        guard let value, !value.isEmpty else { return }
        writer.byte(tag)
        writer.bytes(value)
    }

    mutating func put(_ tag: UInt8, _ value: String?) {
        put(tag, value.map { Data($0.utf8) })
    }

    mutating func put(_ tag: UInt8, _ value: Int) {
        guard value != 0 else { return }
        var number = ByteWriter(capacity: 10)
        number.varint(UInt64(bitPattern: Int64(value)))
        put(tag, number.data)
    }

    var data: Data { writer.data }
}

struct TaggedReader {
    private var values: [UInt8: Data] = [:]

    init(_ data: Data) throws(WireError) {
        var reader = ByteReader(data)
        while !reader.isAtEnd {
            let tag = try reader.byte()
            values[tag] = try reader.bytes()
        }
    }

    func data(_ tag: UInt8) -> Data? { values[tag] }
    func string(_ tag: UInt8) -> String? { values[tag].map { String(decoding: $0, as: UTF8.self) } }

    func int(_ tag: UInt8) throws(WireError) -> Int {
        guard let data = values[tag] else { return 0 }
        return Int(Int64(bitPattern: try ByteReader.single(data)))
    }
}
