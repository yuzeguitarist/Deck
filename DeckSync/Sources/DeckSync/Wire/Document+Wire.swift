// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

extension Document {
    private static let version: UInt8 = 1

    public func encoded() -> Data {
        var writer = ByteWriter(capacity: 32 + fields.reduce(0) { $0 + $1.value.count + 24 })
        writer.byte(Self.version)
        writer.stamp(floor)
        writer.varint(UInt64(fields.count))
        for field in fields {
            writer.byte(field.key)
            writer.stamp(field.stamp)
            writer.bytes(field.value)
        }
        return writer.data
    }

    public init(decoding data: Data) throws(WireError) {
        var reader = ByteReader(data)
        let version = try reader.byte()
        guard version == Self.version else { throw .unsupported(version: version) }
        let floor = try reader.stamp()
        let count = try reader.varint()
        guard count <= UInt64(UInt8.max) else { throw .malformed }
        var fields: [Field] = []
        for _ in 0..<count {
            let key = try reader.byte()
            let stamp = try reader.stamp()
            fields.append(Field(key: key, stamp: stamp, value: try reader.bytes()))
        }
        guard reader.isAtEnd else { throw .malformed }
        self.init(floor: floor, fields: fields)
    }
}
