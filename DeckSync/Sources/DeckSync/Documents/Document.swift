// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// The unit of sync: a map from field to value, where the newest write of each field wins,
/// and a floor, below which everything was deleted.
///
/// Documents form a lattice. `joined(with:)` gives the same result in any order and any
/// number of times, so a document may come over several channels, twice, and late. Fields
/// that this version does not know are kept. Spec/Replica.tla has the same algebra.
public struct Document: Hashable, Sendable {
    public struct Field: Hashable, Sendable {
        public let key: UInt8
        public let stamp: Stamp
        public let value: Data
    }

    /// The stamp of the last delete.
    public private(set) var floor: Stamp
    /// Sorted by key. Every stamp is above the floor.
    public private(set) var fields: [Field]

    public init() {
        floor = .zero
        fields = []
    }

    public init(floor: Stamp, fields: [Field]) {
        var newest: [UInt8: Field] = [:]
        for field in fields where field.stamp > floor {
            newest[field.key] = newest[field.key].map { Self.newer($0, field) } ?? field
        }
        self.floor = floor
        self.fields = newest.values.sorted { $0.key < $1.key }
    }

    public var isEmpty: Bool { floor == .zero && fields.isEmpty }

    /// A document lives as long as it has its content.
    public var isAlive: Bool { field(Self.content) != nil }

    /// The field that a document of every kind has.
    public static let content: UInt8 = 1

    public func field(_ key: UInt8) -> Field? {
        fields.first { $0.key == key }
    }

    public subscript(_ key: UInt8) -> Data? { field(key)?.value }

    /// The newest stamp in the document.
    public var newest: Stamp {
        fields.reduce(floor) { max($0, $1.stamp) }
    }

    public mutating func set(_ key: UInt8, to value: Data, at stamp: Stamp) {
        self = joined(with: Document(floor: .zero, fields: [Field(key: key, stamp: stamp, value: value)]))
    }

    public mutating func delete(at stamp: Stamp) {
        self = joined(with: Document(floor: stamp, fields: []))
    }

    public func joined(with other: Document) -> Document {
        if self == other { return self }
        return Document(floor: max(floor, other.floor), fields: fields + other.fields)
    }

    /// Whether the other document knows everything that this one does.
    public func isIncluded(in other: Document) -> Bool {
        joined(with: other) == other
    }

    /// Two values with one stamp exist only after a device was restored from a backup and
    /// went on with the clock of the backup. All devices then have to choose the same one.
    private static func newer(_ a: Field, _ b: Field) -> Field {
        if a.stamp != b.stamp { return a.stamp > b.stamp ? a : b }
        return a.value.lexicographicallyPrecedes(b.value) ? b : a
    }
}
