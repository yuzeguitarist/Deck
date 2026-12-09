// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

// The person cleared the history.
extension HistoryLink {
    private static let clearingBatch = 100

    /// Deletes every clip that the history knew of when it was cleared and does not have now, also
    /// one that upkeep took from this Mac before, so that other devices lose it as well. Those are
    /// the clips whose last change in the replica is at or before the place that the history had
    /// followed it to, and those after it that this Mac wrote last: the history sent them and had
    /// not read them back yet. A clip that another device changed after the place stays, even when
    /// the history has not received it yet. Which clips go depends only on the order in which the
    /// replica got their changes and on who made the last one, not on any clock. The clearing
    /// stands for the deletes of the rows that it took, which are not sent.
    ///
    /// The deletes are stamped with the time of the clearing, or just after the newest stamp that
    /// this Mac has written or seen if that is later. A copy from after the clearing that the
    /// replica does not have yet keeps its clip only when it is stamped later than the deletes, so
    /// not when the clock of this Mac had passed it already. Keeping every such copy would need
    /// deletes whose floor is the time of the clearing, which the replica cannot write: it stamps
    /// every delete with its clock.
    func deleteClipsMissingFromHistory(clearedAt clearing: SyncClearing) async throws {
        // A place in another replica says nothing about this one.
        guard clearing.replica == identity else { return }
        let time = Date(timeIntervalSince1970: TimeInterval(clearing.milliseconds) / 1000)
        var sequence = 0
        while true {
            guard !isStopped else { throw CancellationError() }
            let changes = try await replica.changes(after: sequence, limit: Self.clearingBatch)
            guard let last = changes.last else { return }
            sequence = last.sequence
            let known = changes.filter {
                $0.key.kind == .clip && $0.document.isAlive
                    && ($0.sequence <= clearing.sequence || $0.document.newest.device == replica.device)
            }.map(\.key)
            let kept = try await store.historyStates(known.map(\.id))
            let missing = known.filter { kept[$0.id] == nil }
            guard !missing.isEmpty else { continue }
            try await replica.edit(at: time) { editor in
                for key in missing { try editor.delete(key) }
            }
        }
    }
}
