// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The order in which items in a paste stack are pasted.
///
/// Regardless of order, `PasteStackState.entries.first` (Row #1) is always the next item to paste.
nonisolated enum PasteStackOrder: String, Codable, CaseIterable, Sendable {
    case oldestFirst
    case newestFirst
}

/// A single entry in a paste stack, keyed by a per-slot `UUID` so deliberate duplicate copies remain distinct.
nonisolated struct PasteStackEntry<Payload>: Identifiable {
    let id: UUID
    let payload: Payload
    let contentFingerprint: String
    let isEphemeral: Bool
    let capturedAt: TimeInterval

    init(
        id: UUID = UUID(),
        payload: Payload,
        contentFingerprint: String,
        isEphemeral: Bool = false,
        capturedAt: TimeInterval
    ) {
        self.id = id
        self.payload = payload
        self.contentFingerprint = contentFingerprint
        self.isEphemeral = isEphemeral
        self.capturedAt = capturedAt
    }
}

extension PasteStackEntry: Equatable where Payload: Equatable {}
extension PasteStackEntry: Sendable where Payload: Sendable {}

/// Outcome of attempting to enqueue a newly captured copy into `PasteStackState`.
nonisolated enum PasteStackCaptureResult: Equatable, Sendable {
    case inserted(id: UUID)
    case coalesced(existingID: UUID)
    case full(limit: Int)
}

/// Pure generic state machine for Paste Stack and unified Queue Mode.
///
/// Invariant: `entries[0]` is ALWAYS the next item to paste.
/// - In `.oldestFirst` (FIFO), new items append at the tail.
/// - In `.newestFirst` (LIFO), new items prepend at index `0`.
/// - Toggling order reverses `entries` in place so the user can flip mid-session predictably.
nonisolated struct PasteStackState<Payload> {
    static var defaultCapacity: Int { 50 }
    static var duplicateCoalesceWindow: TimeInterval { 1.0 }
    static var defaultMaxAggregateEphemeralBytes: Int { 150 * 1024 * 1024 }

    let capacity: Int
    private(set) var entries: [PasteStackEntry<Payload>]
    private(set) var order: PasteStackOrder
    private(set) var lastPoppedForUndo: PasteStackEntry<Payload>?
    private(set) var lastCapturedEntryID: UUID?
    private(set) var totalAddedCount: Int

    init(order: PasteStackOrder = .oldestFirst, capacity: Int = defaultCapacity) {
        self.order = order
        self.capacity = max(1, capacity)
        self.entries = []
        self.lastPoppedForUndo = nil
        self.lastCapturedEntryID = nil
        self.totalAddedCount = 0
    }

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }
    var nextEntry: PasteStackEntry<Payload>? { entries.first }
    var canUndoLastPop: Bool { lastPoppedForUndo != nil }

    /// Returns the existing entry ID if an adjacent capture with `contentFingerprint` at `now`
    /// matches the most recently captured entry (tracked independently of row reordering)
    /// within `duplicateCoalesceWindow`.
    func coalescingEntryID(for contentFingerprint: String, now: TimeInterval) -> UUID? {
        guard !contentFingerprint.isEmpty,
              let lastCapturedEntryID,
              let recent = entries.first(where: { $0.id == lastCapturedEntryID }),
              recent.contentFingerprint == contentFingerprint,
              now >= recent.capturedAt,
              now - recent.capturedAt <= Self.duplicateCoalesceWindow else {
            return nil
        }
        return recent.id
    }

    /// Enqueues an item according to the current `order`.
    ///
    /// When `allowAdjacentCoalesce` is true, an item whose non-empty `contentFingerprint` matches
    /// the most recently captured entry within `duplicateCoalesceWindow` (1.0s) is coalesced
    /// without inserting a duplicate row.
    @discardableResult
    mutating func enqueue(
        payload: Payload,
        contentFingerprint: String,
        isEphemeral: Bool = false,
        now: TimeInterval,
        allowAdjacentCoalesce: Bool = true
    ) -> PasteStackCaptureResult {
        if allowAdjacentCoalesce,
           let existingID = coalescingEntryID(for: contentFingerprint, now: now) {
            return .coalesced(existingID: existingID)
        }

        guard entries.count < capacity else {
            return .full(limit: capacity)
        }

        let entry = PasteStackEntry(
            id: UUID(),
            payload: payload,
            contentFingerprint: contentFingerprint,
            isEphemeral: isEphemeral,
            capturedAt: now
        )

        switch order {
        case .oldestFirst:
            entries.append(entry)
        case .newestFirst:
            entries.insert(entry, at: 0)
        }
        lastCapturedEntryID = entry.id
        totalAddedCount += 1
        return .inserted(id: entry.id)
    }

    /// Pops the next item (`entries[0]`) and stores it in `lastPoppedForUndo`.
    @discardableResult
    mutating func popNext() -> PasteStackEntry<Payload>? {
        guard !entries.isEmpty else { return nil }
        let popped = entries.removeFirst()
        lastPoppedForUndo = popped
        return popped
    }

    /// Pops a specific entry (out-of-order click-to-paste) and stores it in `lastPoppedForUndo`.
    @discardableResult
    mutating func popEntry(id: UUID) -> PasteStackEntry<Payload>? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let popped = entries.remove(at: index)
        lastPoppedForUndo = popped
        return popped
    }

    /// Explicitly discards an entry without modifying `lastPoppedForUndo`.
    @discardableResult
    mutating func removeEntry(id: UUID) -> PasteStackEntry<Payload>? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: index)
    }

    /// Pure generation gate preventing stale pre-existing clipboard items from leaking into a newly opened Paste Stack.
    static func shouldAcceptCapture(changeCount: Int, minChangeCount: Int?) -> Bool {
        guard let minChangeCount else { return true }
        return changeCount > minChangeCount
    }

    /// Pure over-consumption gate: only intercept another `⌘V` when at least one entry remains unclaimed
    /// by already-queued `.next` requests and no `.pasteAll` request is already queued.
    static func canInterceptCommandV(
        entryCount: Int,
        pendingNextCount: Int,
        hasPendingPasteAll: Bool
    ) -> Bool {
        guard !hasPendingPasteAll else { return false }
        return entryCount > max(0, pendingNextCount)
    }

    /// Sums retained byte footprints across all ephemeral entries in the stack and the in-session undo slot.
    func retainedEphemeralBytes(measure: (Payload) -> Int) -> Int {
        var total = 0
        for entry in entries where entry.isEphemeral {
            total += max(0, measure(entry.payload))
        }
        if let undoEntry = lastPoppedForUndo, undoEntry.isEphemeral {
            total += max(0, measure(undoEntry.payload))
        }
        return total
    }

    /// Whether admitting `incomingBytes` for a new ephemeral item stays within `maxAggregateBytes`.
    func canAdmitEphemeralBytes(
        _ incomingBytes: Int,
        maxAggregateBytes: Int = defaultMaxAggregateEphemeralBytes,
        measure: (Payload) -> Int
    ) -> Bool {
        let clampedIncoming = max(0, incomingBytes)
        guard clampedIncoming <= maxAggregateBytes else { return false }
        return retainedEphemeralBytes(measure: measure) + clampedIncoming <= maxAggregateBytes
    }

    /// Removes all entries matching `predicate` without modifying `lastPoppedForUndo`.
    @discardableResult
    mutating func removeEntries(where predicate: (PasteStackEntry<Payload>) -> Bool) -> Int {
        let before = entries.count
        entries.removeAll(where: predicate)
        return before - entries.count
    }

    /// Removes only the first entry matching `predicate` without modifying `lastPoppedForUndo`.
    @discardableResult
    mutating func removeFirstEntry(where predicate: (PasteStackEntry<Payload>) -> Bool) -> PasteStackEntry<Payload>? {
        guard let index = entries.firstIndex(where: predicate) else { return nil }
        return entries.remove(at: index)
    }

    /// Removes only the last entry matching `predicate` without modifying `lastPoppedForUndo`
    /// (so Panel deselect preserves earlier deliberate duplicates in the stack).
    @discardableResult
    mutating func removeLastEntry(where predicate: (PasteStackEntry<Payload>) -> Bool) -> PasteStackEntry<Payload>? {
        guard let index = entries.lastIndex(where: predicate) else { return nil }
        return entries.remove(at: index)
    }

    /// Re-inserts `lastPoppedForUndo` at index `0` if present and capacity permits.
    @discardableResult
    mutating func undoLastPop() -> PasteStackEntry<Payload>? {
        guard let entry = lastPoppedForUndo else { return nil }
        guard entries.count < capacity else { return nil }
        lastPoppedForUndo = nil
        entries.insert(entry, at: 0)
        return entry
    }

    /// Switches paste order, reversing remaining `entries` in place when the order changes.
    mutating func setOrder(_ newOrder: PasteStackOrder) {
        guard newOrder != order else { return }
        order = newOrder
        entries.reverse()
    }

    /// Toggles between `.oldestFirst` and `.newestFirst`, reversing remaining `entries` in place.
    mutating func toggleOrder() {
        setOrder(order == .oldestFirst ? .newestFirst : .oldestFirst)
    }

    /// Safely reorders an entry from `fromIndex` to `toIndex`.
    @discardableResult
    mutating func moveEntry(fromIndex: Int, toIndex: Int) -> Bool {
        guard entries.indices.contains(fromIndex),
              entries.indices.contains(toIndex),
              fromIndex != toIndex else {
            return false
        }
        let entry = entries.remove(at: fromIndex)
        entries.insert(entry, at: toIndex)
        return true
    }

    /// Restores one or more entries back to the front of the stack (Row #1) when synthetic paste delivery aborts,
    /// preserving the prior undo slot so the user can retry cleanly.
    mutating func restoreToFront(
        _ restoredEntries: [PasteStackEntry<Payload>],
        previousUndoSlot: PasteStackEntry<Payload>?
    ) {
        guard !restoredEntries.isEmpty else { return }
        let availableSlots = max(0, capacity - entries.count)
        if availableSlots > 0 {
            entries.insert(contentsOf: restoredEntries.prefix(availableSlots), at: 0)
        }
        lastPoppedForUndo = previousUndoSlot
    }

    /// Clears all entries, the in-session undo slot, and the added counter.
    mutating func clear() {
        entries.removeAll()
        lastPoppedForUndo = nil
        lastCapturedEntryID = nil
        totalAddedCount = 0
    }
}
