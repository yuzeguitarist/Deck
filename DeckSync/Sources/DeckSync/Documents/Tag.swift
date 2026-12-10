// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A group that people put clips into.
public struct Tag: Hashable, Sendable, Identifiable {
    /// The tag that every Deck has. It has the same id everywhere.
    public static let important = "important"

    public let id: String
    public var name: String
    /// A place in Deck's palette of 18 colours.
    public var color: Int
    /// Tags are sorted by it. A tag that moves takes a number between its new neighbours.
    public var position: Double

    public init(id: String, name: String, color: Int, position: Double) {
        self.id = id
        self.name = name
        self.color = color
        self.position = position
    }

    public var key: DocumentKey { DocumentKey(.tag, id) }

    private enum Field {
        static let name = Document.content
        static let color: UInt8 = 2
        static let position: UInt8 = 3
    }

    public init?(id: String, _ document: Document) {
        guard document.isAlive else { return nil }
        self.init(
            id: id, name: document.text(Field.name),
            color: Int(clamping: document[Field.color].flatMap { try? ByteReader.single($0) } ?? 0),
            position: document[Field.position].flatMap { Double(String(decoding: $0, as: UTF8.self)) } ?? 0)
    }

    static func write(_ tag: Tag, with editor: inout Replica.Editor) throws {
        var color = ByteWriter(capacity: 2)
        color.varint(UInt64(max(0, tag.color)))
        try editor.set(tag.key, Field.name, to: Data(tag.name.utf8))
        try editor.set(tag.key, Field.color, to: color.data)
        try editor.set(tag.key, Field.position, to: Data(String(tag.position).utf8))
    }
}

extension Replica.Editor {
    public mutating func write(_ tag: Tag) throws {
        try Tag.write(tag, with: &self)
    }
}
