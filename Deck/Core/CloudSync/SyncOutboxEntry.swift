// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// What a trigger of the history database saw. The raw values are in the triggers.
nonisolated enum SyncOperation: String, Sendable {
    /// Copied, now or again.
    case copy
    /// Pasted, which moves the clip to the front.
    case use
    case title
    case tag
    /// Text that was found in a picture.
    case text
    /// Became temporary or sensitive, or stopped being so.
    case share
    case delete
    /// The person cleared the history. Recorded before the deletes of its rows, with a
    /// `SyncClearing` in place of an id.
    case clear
    /// The delete of a row that a clearing took. Only the clearing is sent; the row keeps what other
    /// devices did to the clip waiting until then.
    case cleared
}

/// Where the history stood when the person cleared it.
nonisolated struct SyncClearing: Sendable, Equatable {
    /// The replica that the history followed, or none before it met one.
    let replica: String
    /// How far the history had followed it: every clip that changed in it up to here was known. A
    /// clearing that is still waiting when the history meets another replica takes that one, and
    /// the place where it ended then.
    let sequence: Int
    /// Milliseconds since 1970 on the clock of this Mac.
    let milliseconds: UInt64

    /// Reads "<milliseconds> <sequence> <replica>".
    init?(_ text: String) {
        let parts = text.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let milliseconds = UInt64(parts[0]), let sequence = Int(parts[1]) else { return nil }
        self.init(replica: String(parts[2]), sequence: sequence, milliseconds: milliseconds)
    }

    init(replica: String, sequence: Int, milliseconds: UInt64) {
        self.replica = replica
        self.sequence = sequence
        self.milliseconds = milliseconds
    }

    /// As `init?(_:)` reads it.
    var text: String { "\(milliseconds) \(sequence) \(replica)" }
}

nonisolated struct SyncOutboxRow: Sendable, Equatable {
    let sequence: Int64
    let uniqueId: String
    let operation: SyncOperation
}

/// Everything that happened to one clip. The values are in its row of the history.
nonisolated struct SyncOutboxEntry: Sendable, Equatable {
    let uniqueId: String
    private(set) var operations: Set<SyncOperation>

    /// The last time among the rows that the person cleared the history.
    static func clearing(in rows: [SyncOutboxRow]) -> SyncClearing? {
        rows.last { $0.operation == .clear }.flatMap { SyncClearing($0.uniqueId) }
    }

    /// What was done to a clip before it was deleted no longer matters. A clip whose row a clearing
    /// took and that did not come back is left to the clearing.
    static func folding(_ rows: [SyncOutboxRow]) -> [SyncOutboxEntry] {
        var order: [String] = []
        var operations: [String: Set<SyncOperation>] = [:]
        for row in rows {
            if operations[row.uniqueId] == nil { order.append(row.uniqueId) }
            switch row.operation {
            case .delete, .cleared: operations[row.uniqueId] = [row.operation]
            default:
                operations[row.uniqueId, default: []].subtract([.delete, .cleared])
                operations[row.uniqueId, default: []].insert(row.operation)
            }
        }
        return order.compactMap { id in
            let operations = operations[id] ?? []
            return operations == [.cleared] ? nil : SyncOutboxEntry(uniqueId: id, operations: operations)
        }
    }
}
