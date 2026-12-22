// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// A clipboard item as all devices see it: a typed view of a document.
public struct Clip: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case text, richText, link, code, color, image, file
        /// Made by a newer Deck.
        case other
    }

    public struct Content: Hashable, Sendable {
        public var kind: Kind
        /// The uniform type identifier of the original data.
        public var type: String
        /// The text, or the first part of a long one.
        public var text: String
        /// A small picture of what cannot be shown as text.
        public var thumbnail: Data?
        /// Width and height of a picture in pixels.
        public var width: Int
        public var height: Int
        /// Characters of a text, bytes of anything else.
        public var length: Int
        /// The original data, when it is not the text itself.
        public var blob: Blob?
        public var app: App?
        /// The device it was copied on.
        public var device: String

        public init(
            kind: Kind, type: String, text: String, thumbnail: Data? = nil, width: Int = 0, height: Int = 0,
            length: Int? = nil, blob: Blob? = nil, app: App? = nil, device: String = ""
        ) {
            self.kind = kind
            self.type = type
            self.text = text
            self.thumbnail = thumbnail
            self.width = width
            self.height = height
            self.length = length ?? text.count
            self.blob = blob
            self.app = app
            self.device = device
        }
    }

    /// Data that is too large for a record. It is fetched when somebody wants it.
    public struct Blob: Hashable, Sendable {
        public var size: Int
        public var name: String?
        /// Bytes in each part of it in iCloud, chosen by the device that copied it. Every other device takes
        /// this value, so a later Deck may choose another one.
        public var part: Int
        /// Whole-content SHA-256 of the original bytes, when known. Nil for clips written by older versions.
        public var digest: Data?

        /// Length of a SHA-256 content digest in bytes.
        public static let digestLength = 32
        /// With the flag and the length of `Padding`, a full part packs to 16,777,157 bytes, which Padmé
        /// rounds to 16 MiB.
        public static let partSize = 16 * 1024 * 1024 - 64
        static let sizeLimit = 2_000_000_000
        /// One CloudKit request. A 2 GB original written by Deck uses 120 records.
        static let partCounts = 1...200
        /// The parts that this Deck can read. Smaller ones would make too many records, larger ones too much
        /// memory.
        static let partSizes = 1024...(64 * 1024 * 1024)

        public init(size: Int, name: String? = nil, part: Int = Blob.partSize, digest: Data? = nil) {
            self.size = size
            self.name = name
            self.part = part
            self.digest = digest
        }

        /// How many parts it has in iCloud: at least one. Zero when this Deck cannot read them.
        public var parts: Int {
            guard (1...Self.sizeLimit).contains(size), Self.partSizes.contains(part) else { return 0 }
            let count = (size - 1) / part + 1
            return Self.partCounts.contains(count) ? count : 0
        }

        /// The bytes of part `index`.
        func range(of index: Int) -> Range<Int> {
            index * part..<min((index + 1) * part, size)
        }
    }

    /// The app it was copied from.
    public struct App: Hashable, Sendable {
        public var name: String
        public var bundleID: String

        public init(name: String, bundleID: String = "") {
            self.name = name
            self.bundleID = bundleID
        }
    }

    public enum Field {
        public static let content = Document.content
        public static let title: UInt8 = 2
        public static let tag: UInt8 = 3
        public static let used: UInt8 = 4
        /// Text found in a picture.
        public static let recognized: UInt8 = 5
    }

    public let id: String
    public var content: Content
    public var title: String
    public var tag: String?
    /// When it was copied or used last. History is sorted by it.
    public var used: Date
    public var recognized: String

    public init(id: String, content: Content, title: String = "", tag: String? = nil, used: Date, recognized: String = "") {
        self.id = id
        self.content = content
        self.title = title
        self.tag = tag
        self.used = used
        self.recognized = recognized
    }

    public var key: DocumentKey { DocumentKey(.clip, id) }

    /// Nil for a deleted clip, and for content that a newer Deck wrote in a new way.
    public init?(id: String, _ document: Document) {
        guard let field = document.field(Field.content), let content = try? Content(decoding: field.value) else { return nil }
        let milliseconds = document[Field.used].flatMap { try? ByteReader.single($0) } ?? field.stamp.milliseconds
        self.init(
            id: id, content: content, title: document.text(Field.title), tag: document.text(Field.tag).nonEmpty,
            used: Date(timeIntervalSince1970: Double(milliseconds) / 1000), recognized: document.text(Field.recognized))
    }
}

extension Replica.Editor {
    /// - Parameter copied: The person copied it just now. That also brings back a clip which
    ///   was deleted on another device.
    public mutating func write(_ clip: Clip, copied: Bool) throws {
        try set(clip.key, Clip.Field.content, to: clip.content.encoded(), again: copied)
        try rename(clip.key, to: clip.title)
        try move(clip.key, to: clip.tag)
        try use(clip.key, at: clip.used)
        try setText(clip.key, Clip.Field.recognized, clip.recognized)
    }

    public mutating func rename(_ clip: DocumentKey, to title: String) throws {
        try setText(clip, Clip.Field.title, title)
    }

    public mutating func move(_ clip: DocumentKey, to tag: String?) throws {
        try setText(clip, Clip.Field.tag, tag ?? "")
    }

    public mutating func use(_ clip: DocumentKey, at date: Date) throws {
        var writer = ByteWriter(capacity: 8)
        writer.varint(UInt64(max(0, date.timeIntervalSince1970 * 1000)))
        try set(clip, Clip.Field.used, to: writer.data)
    }

    /// An empty text is written only to take back one that was there.
    mutating func setText(_ key: DocumentKey, _ field: UInt8, _ text: String) throws {
        guard try !text.isEmpty || document(key)[field] != nil else { return }
        try set(key, field, to: Data(text.utf8))
    }
}

extension Document {
    func text(_ field: UInt8) -> String {
        self[field].map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

extension ByteReader {
    static func single(_ data: Data) throws(WireError) -> UInt64 {
        var reader = ByteReader(data)
        return try reader.varint()
    }
}
