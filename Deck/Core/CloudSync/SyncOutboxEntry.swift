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
    /// The person cleared the history. Recorded with an empty id, before the deletes of its rows.
    case clear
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

    /// What was done to a clip before it was deleted no longer matters.
    static func folding(_ rows: [SyncOutboxRow]) -> [SyncOutboxEntry] {
        var order: [String] = []
        var operations: [String: Set<SyncOperation>] = [:]
        for row in rows {
            if operations[row.uniqueId] == nil { order.append(row.uniqueId) }
            if row.operation == .delete {
                operations[row.uniqueId] = [.delete]
            } else {
                operations[row.uniqueId, default: []].remove(.delete)
                operations[row.uniqueId, default: []].insert(row.operation)
            }
        }
        return order.map { SyncOutboxEntry(uniqueId: $0, operations: operations[$0] ?? []) }
    }
}
