// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock

/// Delete and undo take their turns in key order, including while a removal is animating.
/// Closing the panel ends the undo session but does not cancel an accepted deletion.
@MainActor @Observable
final class PanelHistoryEdits {
    struct Batch {
        let snapshot: DeckSQLManager.DeletedClips
        let selection: [(id: Int64, uniqueId: String)]
        let window: HistoryWindow<ClipboardItem>.Edges?
    }

    // Product budget for the entire open panel, shared by database images and original blobs.
    var history = DeletionHistory<Batch>(byteLimit: 32 * 1024 * 1024)
    @ObservationIgnored private var active = OSAllocatedUnfairLock(initialState: true)
    @ObservationIgnored private(set) var tail: Task<Void, Never>?
    @ObservationIgnored private var pending = 0

    /// Storage recovery may reopen the database independently of a panel reset.
    func prepare(for generation: UInt64) {
        if let last = history.last, last.snapshot.generation != generation { discardUndo() }
    }

    func discardUndo() {
        active.withLock { $0 = false }
        active = OSAllocatedUnfairLock(initialState: true)
        history.clear()
    }

    typealias IsCurrent = @Sendable () -> Bool

    @discardableResult
    func submit(_ edit: @escaping @MainActor (@escaping IsCurrent) async -> Void) -> Task<Void, Never> {
        let previous = tail
        let session = active
        pending += 1
        UnfinishedWork.begin()
        let task = Task {
            await previous?.value
            await edit { session.withLock { $0 } }
            pending -= 1
            if pending == 0 { tail = nil }
            UnfinishedWork.end()
        }
        tail = task
        return task
    }
}
