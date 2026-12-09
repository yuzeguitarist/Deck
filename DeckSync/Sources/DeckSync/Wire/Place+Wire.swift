// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension Replica.Place {
    var encoded: Data {
        var writer = ByteWriter(capacity: 24)
        write(to: &writer)
        return writer.data
    }

    init?(encoded: Data) {
        var reader = ByteReader(encoded)
        guard let place = try? Self(from: &reader) else { return nil }
        self = place
    }

    func write(to writer: inout ByteWriter) {
        writer.uint64(run)
        writer.varint(UInt64(last))
        writer.varint(UInt64(upTo))
    }

    init(from reader: inout ByteReader) throws(WireError) {
        let run = try reader.uint64()
        guard let last = Int(exactly: try reader.varint()), let upTo = Int(exactly: try reader.varint()) else { throw .malformed }
        self.init(run: run, last: last, upTo: upTo)
    }
}
