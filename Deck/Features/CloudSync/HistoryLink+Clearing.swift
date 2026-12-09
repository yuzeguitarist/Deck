// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync

// The person cleared the history.
extension HistoryLink {
    private static let clearingBatch = 100

    /// Deletes every clip of the replica that the history does not have and that was last changed
    /// before the history was cleared, also one that upkeep took from this Mac before, so that
    /// other devices lose it as well. A clip that another device copied after the clearing stays,
    /// even when the history has not received it yet.
    func deleteClipsMissingFromHistory(changedBefore milliseconds: UInt64) async throws {
        var sequence = 0
        while true {
            guard !isStopped else { throw CancellationError() }
            let changes = try await replica.changes(after: sequence, limit: Self.clearingBatch)
            guard let last = changes.last else { return }
            sequence = last.sequence
            let alive = changes.filter {
                $0.key.kind == .clip && $0.document.isAlive && $0.document.newest.milliseconds < milliseconds
            }.map(\.key)
            let kept = try await store.historyStates(alive.map(\.id))
            let missing = alive.filter { kept[$0.id] == nil }
            guard !missing.isEmpty else { continue }
            try await replica.edit { editor in
                for key in missing { try editor.delete(key) }
            }
        }
    }
}
