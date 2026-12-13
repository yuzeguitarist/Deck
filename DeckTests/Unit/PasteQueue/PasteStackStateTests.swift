// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("PasteStackState core engine")
struct PasteStackStateTests {
    @Test("FIFO oldestFirst appends to tail and pops from head")
    func fifoOrder() {
        var stack = PasteStackState<String>(order: .oldestFirst)
        #expect(stack.isEmpty)
        #expect(stack.nextEntry == nil)

        stack.enqueue(payload: "first", contentFingerprint: "fp-1", now: 1.0)
        stack.enqueue(payload: "second", contentFingerprint: "fp-2", now: 2.0)
        stack.enqueue(payload: "third", contentFingerprint: "fp-3", now: 3.0)

        #expect(stack.count == 3)
        #expect(stack.totalAddedCount == 3)
        #expect(stack.entries.map(\.payload) == ["first", "second", "third"])
        #expect(stack.nextEntry?.payload == "first")

        let first = stack.popNext()
        let second = stack.popNext()
        let third = stack.popNext()
        let fourth = stack.popNext()
        #expect(first?.payload == "first")
        #expect(second?.payload == "second")
        #expect(third?.payload == "third")
        #expect(fourth == nil)
        #expect(stack.isEmpty)
    }

    @Test("LIFO newestFirst prepends to head so Row #1 is always next")
    func lifoOrder() {
        var stack = PasteStackState<String>(order: .newestFirst)

        stack.enqueue(payload: "first", contentFingerprint: "fp-1", now: 1.0)
        stack.enqueue(payload: "second", contentFingerprint: "fp-2", now: 2.0)
        stack.enqueue(payload: "third", contentFingerprint: "fp-3", now: 3.0)

        #expect(stack.entries.map(\.payload) == ["third", "second", "first"])
        #expect(stack.nextEntry?.payload == "third")
        let popped = stack.popNext()
        #expect(popped?.payload == "third")
        #expect(stack.nextEntry?.payload == "second")
    }

    @Test("Mid-session order reversal flips entries in place and adjusts future insertion end")
    func midSessionOrderToggle() {
        var stack = PasteStackState<String>(order: .oldestFirst)
        stack.enqueue(payload: "A", contentFingerprint: "A", now: 1.0)
        stack.enqueue(payload: "B", contentFingerprint: "B", now: 2.0)
        stack.enqueue(payload: "C", contentFingerprint: "C", now: 3.0)

        stack.toggleOrder()
        #expect(stack.order == .newestFirst)
        #expect(stack.entries.map(\.payload) == ["C", "B", "A"])
        #expect(stack.nextEntry?.payload == "C")

        stack.enqueue(payload: "D", contentFingerprint: "D", now: 4.0)
        #expect(stack.entries.map(\.payload) == ["D", "C", "B", "A"])

        stack.setOrder(.newestFirst) // no-op when unchanged
        #expect(stack.entries.map(\.payload) == ["D", "C", "B", "A"])

        stack.setOrder(.oldestFirst)
        #expect(stack.entries.map(\.payload) == ["A", "B", "C", "D"])
    }

    @Test("1.0s adjacent-identical coalesce absorbs nervous double-Cmd+C in both orders")
    func adjacentCoalesceWithinWindow() {
        var fifo = PasteStackState<String>(order: .oldestFirst)
        guard case .inserted(let firstID) = fifo.enqueue(payload: "USD", contentFingerprint: "usd", now: 10.0) else {
            Issue.record("Expected initial insert")
            return
        }
        let withinWindow = fifo.enqueue(payload: "USD", contentFingerprint: "usd", now: 10.5)
        let exactBoundary = fifo.enqueue(payload: "USD", contentFingerprint: "usd", now: 11.0)
        #expect(withinWindow == .coalesced(existingID: firstID))
        #expect(exactBoundary == .coalesced(existingID: firstID))
        #expect(fifo.count == 1)
        #expect(fifo.totalAddedCount == 1)

        var lifo = PasteStackState<String>(order: .newestFirst)
        guard case .inserted(let lifoFirstID) = lifo.enqueue(payload: "item", contentFingerprint: "item", now: 20.0) else {
            Issue.record("Expected initial LIFO insert")
            return
        }
        let lifoCoalesced = lifo.enqueue(payload: "item", contentFingerprint: "item", now: 20.8)
        #expect(lifoCoalesced == .coalesced(existingID: lifoFirstID))
        #expect(lifo.count == 1)
    }

    @Test("Deliberate repeats (>1.0s apart, non-adjacent, or coalesce disabled) get distinct UUIDs")
    func deliberateDuplicatesAllowed() {
        var stack = PasteStackState<String>(order: .oldestFirst)
        guard case .inserted(let id1) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 10.0) else {
            Issue.record("Expected insert 1")
            return
        }
        guard case .inserted(let id2) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 11.01) else {
            Issue.record("Expected insert 2 past 1.0s window")
            return
        }
        #expect(id1 != id2)

        guard case .inserted(let id3) = stack.enqueue(payload: "420.00", contentFingerprint: "420", now: 11.2) else {
            Issue.record("Expected insert 3")
            return
        }
        // Non-adjacent repeat within 1.0s of the first "USD" is NOT adjacent to mostRecent ("420.00").
        guard case .inserted(let id4) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 11.3) else {
            Issue.record("Expected non-adjacent repeat insert")
            return
        }
        // Coalesce explicitly disabled also creates distinct UUID.
        guard case .inserted(let id5) = stack.enqueue(
            payload: "USD",
            contentFingerprint: "usd",
            now: 11.35,
            allowAdjacentCoalesce: false
        ) else {
            Issue.record("Expected insert when coalesce disabled")
            return
        }

        #expect(Set([id1, id2, id3, id4, id5]).count == 5)
        #expect(stack.entries.map(\.payload) == ["USD", "USD", "420.00", "USD", "USD"])
    }

    @Test("Capacity cap at 50 rejects 51st item without dropping existing entries")
    func capacityCap50() {
        var stack = PasteStackState<Int>()
        #expect(stack.capacity == 50)
        for index in 1...50 {
            let result = stack.enqueue(payload: index, contentFingerprint: "fp-\(index)", now: Double(index))
            guard case .inserted = result else {
                Issue.record("Expected insert at \(index)")
                return
            }
        }
        #expect(stack.count == 50)
        let overflow = stack.enqueue(payload: 51, contentFingerprint: "fp-51", now: 51.0)
        #expect(overflow == .full(limit: 50))
        #expect(stack.count == 50)
        #expect(stack.entries.first?.payload == 1)
        #expect(stack.entries.last?.payload == 50)
    }

    @Test("popEntry removes out-of-order item and sets undo slot; removeEntry preserves undo slot")
    func popEntryAndRemoveEntry() {
        var stack = PasteStackState<String>()
        stack.enqueue(payload: "A", contentFingerprint: "A", now: 1.0)
        stack.enqueue(payload: "B", contentFingerprint: "B", now: 2.0)
        stack.enqueue(payload: "C", contentFingerprint: "C", now: 3.0)
        stack.enqueue(payload: "D", contentFingerprint: "D", now: 4.0)

        let idC = stack.entries[2].id
        let popped = stack.popEntry(id: idC)
        #expect(popped?.payload == "C")
        #expect(stack.lastPoppedForUndo?.payload == "C")
        #expect(stack.entries.map(\.payload) == ["A", "B", "D"])

        // Explicit discard via removeEntry must NOT overwrite lastPoppedForUndo.
        let idB = stack.entries[1].id
        let discarded = stack.removeEntry(id: idB)
        #expect(discarded?.payload == "B")
        #expect(stack.lastPoppedForUndo?.payload == "C")
        #expect(stack.entries.map(\.payload) == ["A", "D"])

        // Unknown ID returns nil cleanly.
        let missingPop = stack.popEntry(id: UUID())
        let missingRemove = stack.removeEntry(id: UUID())
        #expect(missingPop == nil)
        #expect(missingRemove == nil)
    }

    @Test("undoLastPop restores popped entry at Row #1 and respects capacity")
    func undoLastPop() {
        var stack = PasteStackState<String>(capacity: 2)
        stack.enqueue(payload: "A", contentFingerprint: "A", isEphemeral: true, now: 1.0)
        stack.enqueue(payload: "B", contentFingerprint: "B", isEphemeral: false, now: 2.0)

        let popped = stack.popNext()
        #expect(popped?.payload == "A")
        #expect(popped?.isEphemeral == true)
        #expect(stack.canUndoLastPop)

        let restored = stack.undoLastPop()
        #expect(restored?.id == popped?.id)
        #expect(restored?.isEphemeral == true)
        #expect(stack.entries.map(\.payload) == ["A", "B"])
        #expect(!stack.canUndoLastPop)
        let secondUndo = stack.undoLastPop()
        #expect(secondUndo == nil)

        // When stack is refilled to capacity after pop, undo respects capacity without overflow.
        _ = stack.popNext()
        stack.enqueue(payload: "C", contentFingerprint: "C", now: 3.0)
        #expect(stack.count == 2)
        let blockedUndo = stack.undoLastPop()
        #expect(blockedUndo == nil)
        #expect(stack.entries.map(\.payload) == ["B", "C"])
    }

    @Test("moveEntry reorders safely and rejects out-of-bounds or no-op moves")
    func moveEntry() {
        var stack = PasteStackState<String>()
        stack.enqueue(payload: "A", contentFingerprint: "A", now: 1.0)
        stack.enqueue(payload: "B", contentFingerprint: "B", now: 2.0)
        stack.enqueue(payload: "C", contentFingerprint: "C", now: 3.0)

        let movedForward = stack.moveEntry(fromIndex: 0, toIndex: 2)
        #expect(movedForward)
        #expect(stack.entries.map(\.payload) == ["B", "C", "A"])

        let movedBack = stack.moveEntry(fromIndex: 2, toIndex: 0)
        #expect(movedBack)
        #expect(stack.entries.map(\.payload) == ["A", "B", "C"])

        let sameIndex = stack.moveEntry(fromIndex: 1, toIndex: 1)
        let negativeIndex = stack.moveEntry(fromIndex: -1, toIndex: 1)
        let outOfBounds = stack.moveEntry(fromIndex: 0, toIndex: 3)
        #expect(!sameIndex)
        #expect(!negativeIndex)
        #expect(!outOfBounds)
        #expect(stack.entries.map(\.payload) == ["A", "B", "C"])
    }

    @Test("Ephemeral flags and clear purge entries and undo state")
    func ephemeralAndClear() {
        var stack = PasteStackState<String>()
        stack.enqueue(payload: "mimestream-email", contentFingerprint: "m1", isEphemeral: true, now: 1.0)
        stack.enqueue(payload: "normal-clip", contentFingerprint: "n1", isEphemeral: false, now: 2.0)

        #expect(stack.entries[0].isEphemeral == true)
        #expect(stack.entries[1].isEphemeral == false)

        _ = stack.popNext()
        #expect(stack.lastPoppedForUndo?.isEphemeral == true)

        stack.clear()
        #expect(stack.isEmpty)
        #expect(stack.lastPoppedForUndo == nil)
        #expect(stack.totalAddedCount == 0)
    }

    @Test("removeLastEntry and removeFirstEntry preserve deliberate duplicates and undo slot")
    func singleMatchRemovalPreservesDuplicates() {
        var stack = PasteStackState<String>()
        stack.enqueue(payload: "first-pop", contentFingerprint: "fp-0", now: 0.0)
        guard case .inserted(let usd1) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 1.0) else {
            Issue.record("Expected usd1 insert")
            return
        }
        stack.enqueue(payload: "420.00", contentFingerprint: "420", now: 2.0)
        guard case .inserted(let usd2) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 3.0) else {
            Issue.record("Expected usd2 insert")
            return
        }
        guard case .inserted(let usd3) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 5.0) else {
            Issue.record("Expected usd3 insert")
            return
        }

        _ = stack.popNext()
        #expect(stack.lastPoppedForUndo?.payload == "first-pop")

        let removedLast = stack.removeLastEntry { $0.contentFingerprint == "usd" }
        #expect(removedLast?.id == usd3)
        #expect(stack.entries.map(\.id).contains(usd1))
        #expect(stack.entries.map(\.id).contains(usd2))
        #expect(stack.lastPoppedForUndo?.payload == "first-pop")

        let removedFirst = stack.removeFirstEntry { $0.contentFingerprint == "usd" }
        #expect(removedFirst?.id == usd1)
        #expect(stack.entries.map(\.id).contains(usd2))
        #expect(stack.lastPoppedForUndo?.payload == "first-pop")

        let missing = stack.removeLastEntry { $0.contentFingerprint == "none" }
        #expect(missing == nil)
    }

    @Test("Capture generation gate rejects stale pre-open clipboard counts and accepts newer copies")
    func captureGenerationGate() {
        #expect(PasteStackState<String>.shouldAcceptCapture(changeCount: 100, minChangeCount: nil))
        #expect(!PasteStackState<String>.shouldAcceptCapture(changeCount: 99, minChangeCount: 100))
        #expect(!PasteStackState<String>.shouldAcceptCapture(changeCount: 100, minChangeCount: 100))
        #expect(PasteStackState<String>.shouldAcceptCapture(changeCount: 101, minChangeCount: 100))
    }

    @Test("Command+V over-consumption gate tracks unclaimed entries and pending Paste All")
    func commandVOverConsumptionGate() {
        #expect(!PasteStackState<String>.canInterceptCommandV(entryCount: 0, pendingNextCount: 0, hasPendingPasteAll: false))
        #expect(PasteStackState<String>.canInterceptCommandV(entryCount: 1, pendingNextCount: 0, hasPendingPasteAll: false))
        #expect(!PasteStackState<String>.canInterceptCommandV(entryCount: 1, pendingNextCount: 1, hasPendingPasteAll: false))
        #expect(!PasteStackState<String>.canInterceptCommandV(entryCount: 2, pendingNextCount: 3, hasPendingPasteAll: false))
        #expect(PasteStackState<String>.canInterceptCommandV(entryCount: 2, pendingNextCount: 1, hasPendingPasteAll: false))
        #expect(!PasteStackState<String>.canInterceptCommandV(entryCount: 5, pendingNextCount: 0, hasPendingPasteAll: true))
    }

    @Test("Aggregate ephemeral RAM cap counts stack entries plus undo slot and ignores persisted items")
    func aggregateEphemeralMemoryCap() {
        #expect(PasteStackState<Int>.defaultMaxAggregateEphemeralBytes == 150 * 1024 * 1024)

        var stack = PasteStackState<Int>(order: .oldestFirst)
        let cap = 100

        // Non-ephemeral items do not count toward the ephemeral RAM cap.
        stack.enqueue(payload: 80, contentFingerprint: "p1", isEphemeral: false, now: 1.0)
        #expect(stack.retainedEphemeralBytes { $0 } == 0)
        #expect(stack.canAdmitEphemeralBytes(60, maxAggregateBytes: cap) { $0 })

        // Add two ephemeral items totaling 90 bytes.
        stack.enqueue(payload: 50, contentFingerprint: "e1", isEphemeral: true, now: 2.0)
        stack.enqueue(payload: 40, contentFingerprint: "e2", isEphemeral: true, now: 3.0)
        #expect(stack.retainedEphemeralBytes { $0 } == 90)
        #expect(stack.canAdmitEphemeralBytes(10, maxAggregateBytes: cap) { $0 })
        #expect(!stack.canAdmitEphemeralBytes(11, maxAggregateBytes: cap) { $0 })

        // Popping an ephemeral item moves it to lastPoppedForUndo, which STILL retains its RAM.
        _ = stack.popEntry(id: stack.entries[1].id)
        #expect(stack.lastPoppedForUndo?.isEphemeral == true)
        #expect(stack.retainedEphemeralBytes { $0 } == 90)
        #expect(!stack.canAdmitEphemeralBytes(11, maxAggregateBytes: cap) { $0 })

        // Popping a non-ephemeral item overwrites lastPoppedForUndo and frees the ephemeral undo RAM.
        _ = stack.popNext()
        #expect(stack.lastPoppedForUndo?.isEphemeral == false)
        #expect(stack.retainedEphemeralBytes { $0 } == 40)
        #expect(stack.canAdmitEphemeralBytes(60, maxAggregateBytes: cap) { $0 })

        // Coalescing preview identifies recent identical fingerprint in both orders without mutating stack.
        let latestID = stack.entries.last?.id
        #expect(stack.coalescingEntryID(for: "e2", now: 3.5) == latestID)
        #expect(stack.coalescingEntryID(for: "e2", now: 4.5) == nil)
    }

    @Test("Reordering rows does not make separated copies falsely adjacent for coalesce (CR-m1)")
    func reorderPreservesCaptureAdjacency() {
        var stack = PasteStackState<String>(order: .oldestFirst)
        guard case .inserted(let idA) = stack.enqueue(payload: "A", contentFingerprint: "A", now: 10.0) else {
            Issue.record("Expected A insert")
            return
        }
        guard case .inserted(let idB) = stack.enqueue(payload: "B", contentFingerprint: "B", now: 10.2) else {
            Issue.record("Expected B insert")
            return
        }
        #expect(stack.lastCapturedEntryID == idB)

        // Drag A to the end so row order is [B, A]. A was NOT the most recently captured item.
        let movedA = stack.moveEntry(fromIndex: 0, toIndex: 1)
        #expect(movedA)
        #expect(stack.entries.map(\.payload) == ["B", "A"])

        // Copying A within 1.0s of A's original timestamp must NOT coalesce because B was captured after A.
        let repeatA = stack.enqueue(payload: "A", contentFingerprint: "A", now: 10.5)
        guard case .inserted(let idA2) = repeatA else {
            Issue.record("Expected deliberate A repeat after reorder to insert, got \(repeatA)")
            return
        }
        #expect(idA2 != idA)
        #expect(stack.lastCapturedEntryID == idA2)

        // Reorder newly captured A2 to index 0; double-copying A2 immediately STILL coalesces by capture ID.
        let movedA2 = stack.moveEntry(fromIndex: 2, toIndex: 0)
        #expect(movedA2)
        let nervousA2 = stack.enqueue(payload: "A", contentFingerprint: "A", now: 10.7)
        #expect(nervousA2 == .coalesced(existingID: idA2))

        // Removing the most recently captured entry stops it from coalescing subsequent copies.
        _ = stack.removeEntry(id: idA2)
        let afterRemoveA = stack.enqueue(payload: "A", contentFingerprint: "A", now: 10.8)
        guard case .inserted = afterRemoveA else {
            Issue.record("Expected copy after removing lastCapturedEntryID to insert")
            return
        }

        // Clearing resets lastCapturedEntryID.
        stack.clear()
        #expect(stack.lastCapturedEntryID == nil)
    }

    @Test("Sliding coalescing window measures from the latest identical copy without changing capturedAt")
    func slidingCoalescingWindow() {
        var stack = PasteStackState<String>(order: .oldestFirst)
        guard case .inserted(let id1) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 0.0) else {
            Issue.record("Expected initial insert")
            return
        }
        #expect(stack.entries.first?.capturedAt == 0.0)
        #expect(stack.lastCapturedAt == 0.0)

        // Rapid repeats at 0.6s and 1.2s are each <=1.0s after the previous identical copy, so all coalesce.
        #expect(stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 0.6) == .coalesced(existingID: id1))
        #expect(stack.lastCapturedAt == 0.6)
        #expect(stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 1.2) == .coalesced(existingID: id1))
        #expect(stack.count == 1)
        #expect(stack.entries.first?.id == id1)
        #expect(stack.entries.first?.capturedAt == 0.0)
        #expect(stack.lastCapturedAt == 1.2)

        // Past 1.0s from the last coalesced copy (1.2 -> 2.3), a repeat becomes a distinct entry.
        guard case .inserted(let id2) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 2.3) else {
            Issue.record("Expected insert past sliding window")
            return
        }
        #expect(id2 != id1)
        #expect(stack.count == 2)

        // A distinct copy in between breaks coalescing even within 1.0s.
        guard case .inserted = stack.enqueue(payload: "EUR", contentFingerprint: "eur", now: 2.5) else {
            Issue.record("Expected distinct EUR insert")
            return
        }
        guard case .inserted(let id3) = stack.enqueue(payload: "USD", contentFingerprint: "usd", now: 2.7) else {
            Issue.record("Expected non-adjacent USD insert after EUR")
            return
        }
        #expect(id3 != id2)
        #expect(stack.count == 4)
    }
}
