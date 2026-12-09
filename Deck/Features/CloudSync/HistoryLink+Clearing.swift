// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

// The person cleared the history.
extension HistoryLink {
    private static let clearingBatch = 100

    /// Deletes every clip of the replica that the history does not have and that was last changed
    /// before the history was cleared, also one that upkeep took from this Mac before, so that
    /// other devices lose it as well. A clip that the replica has with a change from after the
    /// clearing stays, even when the history has not received it yet.
    ///
    /// The deletes are stamped with the time of the clearing, or just after the newest stamp that
    /// this Mac has written or seen if that is later. A copy from after the clearing that the
    /// replica does not have yet keeps its clip only when it is stamped later than the deletes, so
    /// not when the clock of this Mac had passed it already. Keeping every such copy would need
    /// deletes whose floor is the time of the clearing, which the replica cannot write: it stamps
    /// every delete with its clock.
    ///
    /// The time of the clearing comes from the clock of this Mac and the stamps from the clocks of
    /// all devices, so this assumes clocks that roughly agree. A change after the clearing on a
    /// clock that is behind can count as one before it, and a change before it on a clock that is
    /// ahead as one after it.
    func deleteClipsMissingFromHistory(changedBefore milliseconds: UInt64) async throws {
        let clearing = Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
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
            try await replica.edit(at: clearing) { editor in
                for key in missing { try editor.delete(key) }
            }
        }
    }
}
