// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// A document as it is in a record: its kind and id are inside, so that the outside has none.
public enum SealedDocument {
    public static func seal(_ key: DocumentKey, _ document: Document, as name: String, with sealer: Sealer) throws -> Data {
        let body = document.encoded()
        var writer = ByteWriter(capacity: body.count + 80)
        writer.byte(key.kind.rawValue)
        writer.string(key.id)
        writer.bytes(body)
        return try sealer.seal(writer.data, as: name)
    }

    public static func open(_ sealed: Data, as name: String, with sealer: Sealer) throws -> (DocumentKey, Document) {
        var reader = ByteReader(try sealer.open(sealed, as: name))
        let kind = try reader.byte()
        guard let known = DocumentKey.Kind(rawValue: kind) else { throw WireError.unsupported(version: kind) }
        let key = DocumentKey(known, try reader.string())
        guard sealer.name(of: key) == name else { throw SealError.rejected }
        return (key, try Document(decoding: try reader.bytes()))
    }
}
