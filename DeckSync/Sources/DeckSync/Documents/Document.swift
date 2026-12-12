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

    private init(validatedFloor: Stamp, sortedFields: [Field]) {
        self.floor = validatedFloor
        self.fields = sortedFields
    }

    public var isEmpty: Bool { floor == .zero && fields.isEmpty }

    /// A document lives as long as it has its content.
    public var isAlive: Bool { field(Self.content) != nil }

    /// The field that a document of every kind has.
    public static let content: UInt8 = 1

    public func field(_ key: UInt8) -> Field? {
        for f in fields {
            if f.key == key { return f }
            if f.key > key { return nil }
        }
        return nil
    }

    public subscript(_ key: UInt8) -> Data? { field(key)?.value }

    /// The newest stamp in the document.
    public var newest: Stamp {
        fields.reduce(floor) { max($0, $1.stamp) }
    }

    public mutating func set(_ key: UInt8, to value: Data, at stamp: Stamp) {
        guard stamp > floor else { return }
        let incoming = Field(key: key, stamp: stamp, value: value)
        var i = 0
        while i < fields.count && fields[i].key < key { i &+= 1 }
        if i < fields.count && fields[i].key == key {
            fields[i] = Self.newer(fields[i], incoming)
        } else {
            fields.insert(incoming, at: i)
        }
    }

    public mutating func delete(at stamp: Stamp) {
        guard stamp > floor else { return }
        floor = stamp
        if !fields.isEmpty {
            fields.removeAll { $0.stamp <= stamp }
        }
    }

    public func joined(with other: Document) -> Document {
        if self == other { return self }
        let newFloor = max(floor, other.floor)
        let a = fields, b = other.fields
        var merged: [Field] = []
        merged.reserveCapacity(a.count + b.count)
        var i = 0, j = 0
        while i < a.count && j < b.count {
            let fa = a[i], fb = b[j]
            if fa.key < fb.key {
                if fa.stamp > newFloor { merged.append(fa) }
                i &+= 1
            } else if fb.key < fa.key {
                if fb.stamp > newFloor { merged.append(fb) }
                j &+= 1
            } else {
                let winner = Self.newer(fa, fb)
                if winner.stamp > newFloor { merged.append(winner) }
                i &+= 1; j &+= 1
            }
        }
        while i < a.count {
            if a[i].stamp > newFloor { merged.append(a[i]) }
            i &+= 1
        }
        while j < b.count {
            if b[j].stamp > newFloor { merged.append(b[j]) }
            j &+= 1
        }
        return Document(validatedFloor: newFloor, sortedFields: merged)
    }

    /// Whether the other document knows everything that this one does.
    public func isIncluded(in other: Document) -> Bool {
        guard floor <= other.floor else { return false }
        let otherFloor = other.floor
        let b = other.fields
        var j = 0
        for fa in fields {
            if fa.stamp <= otherFloor { continue }
            while j < b.count && b[j].key < fa.key { j &+= 1 }
            guard j < b.count && b[j].key == fa.key else { return false }
            if Self.newer(fa, b[j]) != b[j] { return false }
            j &+= 1
        }
        return true
    }

    /// Two values with one stamp exist only after a device was restored from a backup and
    /// went on with the clock of the backup. All devices then have to choose the same one.
    private static func newer(_ a: Field, _ b: Field) -> Field {
        if a.stamp != b.stamp { return a.stamp > b.stamp ? a : b }
        return a.value.lexicographicallyPrecedes(b.value) ? b : a
    }
}
