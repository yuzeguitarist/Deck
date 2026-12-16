// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("CardImageOwnership & BackdropAppearance Conformance")
struct CardImageOwnershipTests {
    private final class MockSurface {
        let id: Int
        var pixelsItemID: String?
        var wsInUse = false
        var disposed = false

        init(id: Int) {
            self.id = id
        }
    }

    private struct CellModel {
        var itemID: String?
        var bindGen: UInt64 = 0
        var displayedSlotID: Int?
        var displayedSurface: MockSurface?
        var displayedItemID: String?
    }

    private struct PendingBlit {
        let cardID: Int
        let itemID: String
        let bindingGen: UInt64
        let pixelWidth: Int
        let pixelHeight: Int
        let reservation: CardImageOwnershipCore<Int, MockSurface>.Reservation
    }

    private struct ReadyLease {
        let cardID: Int
        let lease: CardImageOwnershipCore<Int, MockSurface>.Lease
    }

    /// Replays the exact `evict-owned` counterexample trace from `CardImageOwnership.tla`:
    /// 12 simultaneously visible image cards exceeding both `maxWarmIdleSlots` (6) and
    /// `maxWarmIdleBytes` (4 MB) must NEVER evict or corrupt any live owned card's surface.
    @Test func twelveSimultaneousVisibleCardsNeverEvictOrAlias() {
        var core = CardImageOwnershipCore<Int, MockSurface>(
            maxWarmIdleSlots: 6,
            maxWarmIdleBytes: 3_500_000,
            maxSingleSurfaceBytes: 8_000_000
        )
        var nextSurfaceID = 1
        var cells = (0..<12).map { _ in CellModel() }

        for c in 0..<12 {
            let itemID = "img-\(c)"
            cells[c].itemID = itemID
            cells[c].bindGen += 1
            cells[c].displayedSurface = nil
            cells[c].displayedItemID = nil

            core.bindCard(
                cardID: c,
                itemID: itemID,
                generation: cells[c].bindGen,
                isResourceInUse: { $0.wsInUse },
                onDisposeIdle: { $0.disposed = true }
            )
            let res = core.reserveCommit(
                itemID: itemID,
                cardID: c,
                bindingGeneration: cells[c].bindGen,
                pixelWidth: 512,
                pixelHeight: 416,
                bytesPerRow: 2048,
                allocBytes: 851_968,
                sourceWidth: 1024,
                sourceHeight: 832,
                isResourceInUse: { $0.wsInUse },
                makeResource: {
                    defer { nextSurfaceID += 1 }
                    return MockSurface(id: nextSurfaceID)
                },
                onDisposeIdle: { $0.disposed = true }
            )
            #expect(res != nil)
            if let res {
                #expect(!res.resource.wsInUse)
                res.resource.pixelsItemID = itemID
                let lease = core.finishCommit(
                    reservation: res,
                    itemID: itemID,
                    cardID: c,
                    bindingGeneration: cells[c].bindGen,
                    contentWidth: 512,
                    contentHeight: 416,
                    isResourceInUse: { $0.wsInUse },
                    onDisposeIdle: { $0.disposed = true }
                )
                #expect(lease != nil)
                cells[c].displayedSurface = lease?.resource
                cells[c].displayedItemID = lease?.itemID
                lease?.resource.wsInUse = true
            }
        }

        // Every one of the 12 visible cards must hold a distinct surface with its own pixels.
        var seenSurfaceIDs: Set<Int> = []
        for c in 0..<12 {
            let expected = "img-\(c)"
            let surf = cells[c].displayedSurface
            #expect(surf != nil)
            #expect(cells[c].displayedItemID == expected)
            #expect(surf?.pixelsItemID == expected)
            #expect(surf?.disposed == false)
            if let id = surf?.id {
                #expect(seenSurfaceIDs.insert(id).inserted)
            }
        }
    }

    /// Replays the exact `stale-card-commit` counterexample trace from `CardImageOwnership.tla`:
    /// a detached background commit for `itemA` arriving AFTER the cell recycled to `itemB`
    /// (with a warm hit) must be rejected as a strict no-op without mutating `itemB`'s surface.
    @Test func staleDetachedCommitCannotHijackRecycledWarmSlot() {
        var core = CardImageOwnershipCore<Int, MockSurface>()
        var nextSurfaceID = 1
        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            return MockSurface(id: nextSurfaceID)
        }

        // Seed warm unowned surface for itemB.
        core.bindCard(cardID: 99, itemID: "itemB", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let seedRes = core.reserveCommit(
            itemID: "itemB", cardID: 99, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 256, sourceHeight: 256,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        seedRes.resource.pixelsItemID = "itemB"
        _ = core.finishCommit(
            reservation: seedRes, itemID: "itemB", cardID: 99, bindingGeneration: 1,
            contentWidth: 256, contentHeight: 256,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        core.unbind(cardID: 99, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })

        // Cell 0 binds itemA (gen 1) and starts an async decode.
        core.bindCard(cardID: 0, itemID: "itemA", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })

        // Before itemA's detached commit enters the pool, Cell 0 recycles to itemB (gen 2) and hits warm cache!
        core.bindCard(cardID: 0, itemID: "itemB", generation: 2, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let warmLease = core.lookupWarm(
            itemID: "itemB", cardID: 0, bindingGeneration: 2,
            pixelWidth: 256, pixelHeight: 256, isPurgedEmpty: { _ in false }
        )
        #expect(warmLease != nil)
        #expect(warmLease?.resource.pixelsItemID == "itemB")
        warmLease?.resource.wsInUse = true

        // Now the stale detached commit for itemA (gen 1) attempts to enter commitImage.
        let staleRes = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 256, sourceHeight: 256,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )
        #expect(staleRes == nil)
        #expect(warmLease?.resource.pixelsItemID == "itemB")
    }

    /// Replays the exact `overwrite-ws-inuse` counterexample trace from `CardImageOwnership.tla`:
    /// an unowned slot still pinned by WindowServer (`wsInUse == true`) must never be overwritten in place.
    @Test func neverWritesIntoWindowServerInUseSurface() {
        var core = CardImageOwnershipCore<Int, MockSurface>(maxWarmIdleSlots: 1, maxWarmIdleBytes: 300_000)
        var nextSurfaceID = 1
        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            return MockSurface(id: nextSurfaceID)
        }

        // Cell 0 creates surface 1, displays it (wsInUse = true), then unbinds while WindowServer still reads it.
        core.bindCard(cardID: 0, itemID: "A", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let resA = core.reserveCommit(
            itemID: "A", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 256, sourceHeight: 256,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        resA.resource.pixelsItemID = "A"
        let leaseA = core.finishCommit(
            reservation: resA, itemID: "A", cardID: 0, bindingGeneration: 1,
            contentWidth: 256, contentHeight: 256,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )!
        leaseA.resource.wsInUse = true
        core.unbind(cardID: 0, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })

        // Cell 1 commits item B while surface 1 is unowned YET still wsInUse == true.
        core.bindCard(cardID: 1, itemID: "B", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let resB = core.reserveCommit(
            itemID: "B", cardID: 1, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 256, sourceHeight: 256,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        #expect(resB.resource !== leaseA.resource)
        #expect(!resB.resource.wsInUse)
        #expect(leaseA.resource.pixelsItemID == "A")
        #expect(!leaseA.resource.disposed)
    }

    /// Verifies that a retired/unbound card cannot resurrect `activeBindings` or pin an idle warm
    /// slot via a stale `lookupWarm` call (regression test for review Finding #1).
    @Test func retiredCardCannotResurrectBindingViaLookupWarm() {
        var core = CardImageOwnershipCore<Int, MockSurface>()
        var nextSurfaceID = 1
        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            return MockSurface(id: nextSurfaceID)
        }

        // Cell 0 creates and unbinds a warm slot for itemA.
        core.bindCard(cardID: 0, itemID: "itemA", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let res = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 256, sourceHeight: 256,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        res.resource.pixelsItemID = "itemA"
        let lease = core.finishCommit(
            reservation: res, itemID: "itemA", cardID: 0, bindingGeneration: 1,
            contentWidth: 256, contentHeight: 256,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )!
        let activated = core.activateLease(
            slotID: lease.slotID, generation: lease.generation, leaseToken: lease.leaseToken,
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(activated)
        core.unbind(cardID: 0, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })

        // A cancelled task on retired Cell 0 calls lookupWarm with old gen 1: must return nil and NOT claim slot.
        let staleWarm = core.lookupWarm(
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, isPurgedEmpty: { _ in false }
        )
        #expect(staleWarm == nil)
        #expect(core.activeBindings[0] == nil)
        #expect(core.stats.ownedSlots == 0)
    }

    /// Verifies same-item resize / HiDPI upgrade handoff (regression test for review Finding #2):
    /// keeping `S1` owned while `S2` blits, cancelling `S2` after `finishCommit` via
    /// `discardUnappliedLease` (e.g. preempted by Resize #2), and atomically releasing `S1`
    /// only when MainActor invokes `activateLease` on `S3`.
    @Test func sameItemResizeUpgradeHandoffAndCancelPreservesDisplayedOwnership() {
        var core = CardImageOwnershipCore<Int, MockSurface>()
        var nextSurfaceID = 1
        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            return MockSurface(id: nextSurfaceID)
        }

        // Initial display of S1 (256x256) on Cell 0 for itemA (gen 1).
        core.bindCard(cardID: 0, itemID: "itemA", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let res1 = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 512, sourceHeight: 512,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        res1.resource.pixelsItemID = "itemA"
        let lease1 = core.finishCommit(
            reservation: res1, itemID: "itemA", cardID: 0, bindingGeneration: 1,
            contentWidth: 256, contentHeight: 256,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )!
        let activated1 = core.activateLease(
            slotID: lease1.slotID, generation: lease1.generation, leaseToken: lease1.leaseToken,
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(activated1)
        lease1.resource.wsInUse = true

        // Resize #1 (320x320): bump gen -> 2 keeping S1 owned.
        core.bindCard(
            cardID: 0, itemID: "itemA", generation: 2, keepingSlotID: lease1.slotID,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        let res2 = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 2,
            pixelWidth: 320, pixelHeight: 320, bytesPerRow: 1280, allocBytes: 409_600,
            sourceWidth: 512, sourceHeight: 512,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        #expect(res2.slotID != lease1.slotID)
        // S1 must STILL be owned by Cell 0 while S2 is blitting!
        #expect(core.slots.first(where: { $0.id == lease1.slotID })?.ownerCardID == 0)

        res2.resource.pixelsItemID = "itemA"
        let lease2 = core.finishCommit(
            reservation: res2, itemID: "itemA", cardID: 0, bindingGeneration: 2,
            contentWidth: 320, contentHeight: 320,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )!
        // Worker finishCommit must NOT detach S1 before MainActor activates S2!
        #expect(core.slots.first(where: { $0.id == lease1.slotID })?.ownerCardID == 0)

        // Resize #2 (384x384) preempts before MainActor applies lease2: bump gen -> 3 keeping S1.
        core.bindCard(
            cardID: 0, itemID: "itemA", generation: 3, keepingSlotID: lease1.slotID,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        // S1 stays owned; unapplied S2 was already detached by bindCard(keepingSlotID: S1).
        #expect(core.slots.first(where: { $0.id == lease1.slotID })?.ownerCardID == 0)
        #expect(core.slots.first(where: { $0.id == lease2.slotID })?.ownerCardID == nil)
        // Cancelled T1 calling discardUnappliedLease(lease2) is safe and leaves S1 owned.
        core.discardUnappliedLease(
            slotID: lease2.slotID, generation: lease2.generation, leaseToken: lease2.leaseToken, cardID: 0,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(core.slots.first(where: { $0.id == lease1.slotID })?.ownerCardID == 0)
        // Stale activateLease(lease2) must fail without detaching S1.
        let staleActivated2 = core.activateLease(
            slotID: lease2.slotID, generation: lease2.generation, leaseToken: lease2.leaseToken,
            itemID: "itemA", cardID: 0, bindingGeneration: 2,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(!staleActivated2)
        #expect(core.slots.first(where: { $0.id == lease1.slotID })?.ownerCardID == 0)

        // Resize #2 finishes S3 and activates atomically on MainActor -> S1 released, S3 owned.
        let res3 = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 3,
            pixelWidth: 384, pixelHeight: 384, bytesPerRow: 1536, allocBytes: 589_824,
            sourceWidth: 512, sourceHeight: 512,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        res3.resource.pixelsItemID = "itemA"
        let lease3 = core.finishCommit(
            reservation: res3, itemID: "itemA", cardID: 0, bindingGeneration: 3,
            contentWidth: 384, contentHeight: 384,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )!
        let activated3 = core.activateLease(
            slotID: lease3.slotID, generation: lease3.generation, leaseToken: lease3.leaseToken,
            itemID: "itemA", cardID: 0, bindingGeneration: 3,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(activated3)
        #expect(core.slots.first(where: { $0.id == lease1.slotID })?.ownerCardID == nil)
        #expect(core.slots.first(where: { $0.id == lease3.slotID })?.ownerCardID == 0)
    }

    /// Regression test: if a warm lookup claims and activates a finished surface during resize,
    /// a cancelled worker task calling `discardUnappliedLease` with its older worker lease must
    /// not release the displayed slot.
    @Test func warmTakeoverInvalidatesStaleWorkerDiscard() {
        var core = CardImageOwnershipCore<Int, MockSurface>()
        var nextSurfaceID = 1
        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            return MockSurface(id: nextSurfaceID)
        }

        core.bindCard(cardID: 0, itemID: "itemA", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let res1 = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 512, sourceHeight: 512,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        res1.resource.pixelsItemID = "itemA"
        let workerLease = core.finishCommit(
            reservation: res1, itemID: "itemA", cardID: 0, bindingGeneration: 1,
            contentWidth: 256, contentHeight: 256,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )!

        // Resize in the same pixel bucket cancels the old MainActor task and claims the slot via lookupWarm.
        core.bindCard(
            cardID: 0, itemID: "itemA", generation: 2, keepingSlotID: workerLease.slotID,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        let warmLease = core.lookupWarm(
            itemID: "itemA", cardID: 0, bindingGeneration: 2,
            pixelWidth: 256, pixelHeight: 256, isPurgedEmpty: { _ in false }
        )!
        #expect(warmLease.slotID == workerLease.slotID)
        #expect(warmLease.generation == workerLease.generation)
        #expect(warmLease.leaseToken != workerLease.leaseToken)

        let warmActivated = core.activateLease(
            slotID: warmLease.slotID, generation: warmLease.generation, leaseToken: warmLease.leaseToken,
            itemID: "itemA", cardID: 0, bindingGeneration: 2,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(warmActivated)

        // Cancelled worker resumes and discards its stale lease: slot must remain owned and displayed.
        core.discardUnappliedLease(
            slotID: workerLease.slotID, generation: workerLease.generation, leaseToken: workerLease.leaseToken,
            cardID: 0, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(core.slots.first(where: { $0.id == warmLease.slotID })?.ownerCardID == 0)

        // Stale activateLease with the worker lease must also be rejected.
        let staleActivated = core.activateLease(
            slotID: workerLease.slotID, generation: workerLease.generation, leaseToken: workerLease.leaseToken,
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(!staleActivated)
        #expect(core.slots.first(where: { $0.id == warmLease.slotID })?.ownerCardID == 0)
    }

    /// Verifies purged volatile warm surfaces are rejected and their metadata cleared.
    @Test func purgedWarmSlotReturnsNilAndClearsStaleMetadata() {
        var core = CardImageOwnershipCore<Int, MockSurface>()
        var nextSurfaceID = 1
        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            return MockSurface(id: nextSurfaceID)
        }

        core.bindCard(cardID: 0, itemID: "itemA", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let res = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 256, sourceHeight: 256,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        res.resource.pixelsItemID = "itemA"
        _ = core.finishCommit(
            reservation: res, itemID: "itemA", cardID: 0, bindingGeneration: 1,
            contentWidth: 256, contentHeight: 256,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        core.unbind(cardID: 0, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })

        core.bindCard(cardID: 1, itemID: "itemA", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let hit = core.lookupWarm(
            itemID: "itemA", cardID: 1, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, isPurgedEmpty: { _ in true }
        )
        #expect(hit == nil)
        #expect(core.slots.first?.hasPixels == false)
        #expect(core.slots.first?.itemID == nil)
        #expect(core.slots.first?.ownerCardID == nil)
    }

    /// Verifies `drainAndReleaseAll()` followed immediately by `reopen()` rejects a late in-flight
    /// worker blit from the previous panel session.
    @Test func drainAndImmediateReopenRejectsLateInFlightBlit() {
        var core = CardImageOwnershipCore<Int, MockSurface>()
        var nextSurfaceID = 1
        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            return MockSurface(id: nextSurfaceID)
        }

        core.bindCard(cardID: 0, itemID: "itemA", generation: 1, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
        let res = core.reserveCommit(
            itemID: "itemA", cardID: 0, bindingGeneration: 1,
            pixelWidth: 256, pixelHeight: 256, bytesPerRow: 1024, allocBytes: 262_144,
            sourceWidth: 256, sourceHeight: 256,
            isResourceInUse: { $0.wsInUse }, makeResource: makeSurf, onDisposeIdle: { $0.disposed = true }
        )!
        // Close and immediately reopen while `res` is still blitting off-main.
        core.drainAndReleaseAll(onDisposeIdle: { $0.disposed = true })
        core.reopen()
        // New session rebinds Cell 0 to itemA with gen 2.
        core.bindCard(cardID: 0, itemID: "itemA", generation: 2, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })

        let lateLease = core.finishCommit(
            reservation: res, itemID: "itemA", cardID: 0, bindingGeneration: 1,
            contentWidth: 256, contentHeight: 256,
            isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
        )
        #expect(lateLease == nil)
        #expect(core.stats.writingSlots == 0)
        #expect(core.stats.ownedSlots == 0)
    }

    /// 10,000-step deterministic randomized conformance test verifying ALL 6 TLA+ safety invariants
    /// of `CardImageOwnership.tla` directly against production `CardImageOwnershipCore`, including
    /// same-item resize/HiDPI upgrades, cancelled-after-finishCommit discards, and stale warm lookups.
    @Test func tenThousandStepRandomizedTLAInvariantConformance() {
        var core = CardImageOwnershipCore<Int, MockSurface>(
            maxWarmIdleSlots: 3,
            maxWarmIdleBytes: 900_000,
            maxSingleSurfaceBytes: 4_000_000
        )
        let cellCount = 6
        let itemCount = 14
        let sizes: [(w: Int, h: Int)] = [(256, 256), (320, 288)]
        var cells = (0..<cellCount).map { _ in CellModel() }
        var allSurfaces: [MockSurface] = []
        var nextSurfaceID = 1
        var pendingDecodeRequests: [(cardID: Int, itemID: String, bindGen: UInt64, w: Int, h: Int)] = []
        var activeBlits: [PendingBlit] = []
        var readyLeases: [ReadyLease] = []
        var panelOpen = true

        var rng: UInt64 = 0x5EED_C0DE_1234_5678
        func nextRand(_ upper: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % UInt64(upper))
        }

        func makeSurf() -> MockSurface {
            defer { nextSurfaceID += 1 }
            let s = MockSurface(id: nextSurfaceID)
            allSurfaces.append(s)
            return s
        }

        func assertAllInvariants(step: Int) {
            // 1. DisplayedImageMatchesBoundItem & 2. NoCrossCardAliasing & 5. DisplayedSurfaceIsOwnedByCell
            var seenDisplayed: [Int: Int] = [:]
            for c in 0..<cellCount {
                if let surf = cells[c].displayedSurface {
                    #expect(cells[c].itemID != nil, "Step \(step): retired cell displays surface")
                    #expect(surf.pixelsItemID == cells[c].itemID, "Step \(step): cell \(c) displays \(String(describing: surf.pixelsItemID)) instead of \(String(describing: cells[c].itemID))")
                    #expect(cells[c].displayedItemID == cells[c].itemID, "Step \(step): cell \(c) metadata mismatch")
                    #expect(seenDisplayed[surf.id] == nil, "Step \(step): cross-card aliasing on surface \(surf.id)")
                    seenDisplayed[surf.id] = c

                    let matchingSlot = core.slots.first { $0.resource === surf }
                    #expect(matchingSlot != nil, "Step \(step): displayed surface missing from pool")
                    #expect(matchingSlot?.id == cells[c].displayedSlotID, "Step \(step): displayed slotID mismatch")
                    #expect(matchingSlot?.ownerCardID == c, "Step \(step): displayed surface not owned by cell \(c)")
                    #expect(matchingSlot?.isWriting == false, "Step \(step): displayed surface is being written")
                }
            }

            // 3. NoWriteToDisplayedSurface & 4. NoWindowServerTornRead
            for slot in core.slots where slot.isWriting {
                #expect(!slot.resource.wsInUse, "Step \(step): writing into WS-in-use surface")
                for c in 0..<cellCount {
                    #expect(cells[c].displayedSurface !== slot.resource, "Step \(step): writing into displayed surface")
                }
            }

            // 6. CleanPanelClose
            if !panelOpen && activeBlits.isEmpty && readyLeases.isEmpty {
                for c in 0..<cellCount {
                    #expect(cells[c].displayedSurface == nil)
                    #expect(cells[c].itemID == nil)
                }
                #expect(core.slots.isEmpty, "Step \(step): leaked slots after closed panel drained")
                #expect(core.activeBindings.isEmpty)
            }
        }

        for step in 0..<10_000 {
            let op = nextRand(100)
            if !panelOpen {
                if !activeBlits.isEmpty {
                    let idx = nextRand(activeBlits.count)
                    let blit = activeBlits.remove(at: idx)
                    let lease = core.finishCommit(
                        reservation: blit.reservation,
                        itemID: blit.itemID,
                        cardID: blit.cardID,
                        bindingGeneration: blit.bindingGen,
                        contentWidth: blit.pixelWidth,
                        contentHeight: blit.pixelHeight,
                        isResourceInUse: { $0.wsInUse },
                        onDisposeIdle: { $0.disposed = true }
                    )
                    #expect(lease == nil)
                } else if !readyLeases.isEmpty {
                    let ready = readyLeases.removeFirst()
                    core.discardUnappliedLease(
                        slotID: ready.lease.slotID,
                        generation: ready.lease.generation,
                        leaseToken: ready.lease.leaseToken,
                        cardID: ready.cardID,
                        isResourceInUse: { $0.wsInUse },
                        onDisposeIdle: { $0.disposed = true }
                    )
                } else {
                    // Reopen panel
                    panelOpen = true
                    core.reopen()
                }
                assertAllInvariants(step: step)
                continue
            }

            switch op {
            case 0..<22:
                // Bind or recycle cell to a random item (attempting warm lookup first, just like HorizontalHistoryCardView).
                let c = nextRand(cellCount)
                let itemID = "item-\(nextRand(itemCount))"
                let sz = sizes[nextRand(sizes.count)]
                if cells.contains(where: { $0.itemID == itemID }) { break }

                cells[c].itemID = itemID
                cells[c].bindGen &+= 1
                cells[c].displayedSlotID = nil
                cells[c].displayedSurface = nil
                cells[c].displayedItemID = nil
                let gen = cells[c].bindGen

                core.bindCard(
                    cardID: c,
                    itemID: itemID,
                    generation: gen,
                    isResourceInUse: { $0.wsInUse },
                    onDisposeIdle: { $0.disposed = true }
                )
                if let warm = core.lookupWarm(
                    itemID: itemID,
                    cardID: c,
                    bindingGeneration: gen,
                    pixelWidth: sz.w,
                    pixelHeight: sz.h,
                    isPurgedEmpty: { _ in false }
                ) {
                    let warmActivated = core.activateLease(
                        slotID: warm.slotID, generation: warm.generation, leaseToken: warm.leaseToken,
                        itemID: itemID, cardID: c, bindingGeneration: gen,
                        isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true }
                    )
                    #expect(warmActivated)
                    cells[c].displayedSlotID = warm.slotID
                    cells[c].displayedSurface = warm.resource
                    cells[c].displayedItemID = warm.itemID
                    warm.resource.wsInUse = true
                } else {
                    pendingDecodeRequests.append((cardID: c, itemID: itemID, bindGen: gen, w: sz.w, h: sz.h))
                }

            case 22..<30:
                // Same-item resize / HiDPI upgrade keeping currently displayed surface owned.
                let c = nextRand(cellCount)
                guard let itemID = cells[c].itemID, let keepID = cells[c].displayedSlotID else { break }
                let sz = sizes[nextRand(sizes.count)]
                cells[c].bindGen &+= 1
                let gen = cells[c].bindGen
                core.bindCard(
                    cardID: c,
                    itemID: itemID,
                    generation: gen,
                    keepingSlotID: keepID,
                    isResourceInUse: { $0.wsInUse },
                    onDisposeIdle: { $0.disposed = true }
                )
                pendingDecodeRequests.append((cardID: c, itemID: itemID, bindGen: gen, w: sz.w, h: sz.h))

            case 30..<40:
                // Retire cell (and probe that a stale lookupWarm immediately after retire returns nil).
                let c = nextRand(cellCount)
                let oldItem = cells[c].itemID
                let oldGen = cells[c].bindGen
                cells[c].itemID = nil
                cells[c].bindGen &+= 1
                cells[c].displayedSlotID = nil
                cells[c].displayedSurface = nil
                cells[c].displayedItemID = nil
                core.unbind(cardID: c, isResourceInUse: { $0.wsInUse }, onDisposeIdle: { $0.disposed = true })
                if let oldItem {
                    let stale = core.lookupWarm(
                        itemID: oldItem, cardID: c, bindingGeneration: oldGen,
                        pixelWidth: 256, pixelHeight: 256, isPurgedEmpty: { _ in false }
                    )
                    #expect(stale == nil, "Step \(step): retired cell resurrected binding via lookupWarm")
                }

            case 40..<60:
                // Execute a pending detached commit reservation + CPU blit (including stale requests!).
                guard !pendingDecodeRequests.isEmpty else { break }
                let idx = nextRand(pendingDecodeRequests.count)
                let req = pendingDecodeRequests.remove(at: idx)
                let bpr = req.w * 4
                if let res = core.reserveCommit(
                    itemID: req.itemID,
                    cardID: req.cardID,
                    bindingGeneration: req.bindGen,
                    pixelWidth: req.w,
                    pixelHeight: req.h,
                    bytesPerRow: bpr,
                    allocBytes: bpr * req.h,
                    sourceWidth: Double(req.w),
                    sourceHeight: Double(req.h),
                    isResourceInUse: { $0.wsInUse },
                    makeResource: makeSurf,
                    onDisposeIdle: { $0.disposed = true }
                ) {
                    #expect(!res.resource.wsInUse, "Step \(step): reserved WS-in-use surface!")
                    res.resource.pixelsItemID = req.itemID
                    activeBlits.append(PendingBlit(
                        cardID: req.cardID, itemID: req.itemID, bindingGen: req.bindGen,
                        pixelWidth: req.w, pixelHeight: req.h, reservation: res
                    ))
                }

            case 60..<76:
                // Worker-thread finishCommit -> produces a ready lease for MainActor without detaching S1 yet.
                guard !activeBlits.isEmpty else { break }
                let idx = nextRand(activeBlits.count)
                let blit = activeBlits.remove(at: idx)
                if let lease = core.finishCommit(
                    reservation: blit.reservation,
                    itemID: blit.itemID,
                    cardID: blit.cardID,
                    bindingGeneration: blit.bindingGen,
                    contentWidth: blit.pixelWidth,
                    contentHeight: blit.pixelHeight,
                    isResourceInUse: { $0.wsInUse },
                    onDisposeIdle: { $0.disposed = true }
                ) {
                    readyLeases.append(ReadyLease(cardID: blit.cardID, lease: lease))
                }

            case 76..<90:
                // MainActor either activates a ready lease atomically or discards it (simulated task cancellation).
                guard !readyLeases.isEmpty else { break }
                let idx = nextRand(readyLeases.count)
                let ready = readyLeases.remove(at: idx)
                let simulateCancel = nextRand(5) == 0
                if !simulateCancel,
                   cells[ready.cardID].itemID == ready.lease.itemID,
                   cells[ready.cardID].bindGen == ready.lease.bindingGeneration,
                   core.activateLease(
                       slotID: ready.lease.slotID,
                       generation: ready.lease.generation,
                       leaseToken: ready.lease.leaseToken,
                       itemID: ready.lease.itemID,
                       cardID: ready.cardID,
                       bindingGeneration: ready.lease.bindingGeneration,
                       isResourceInUse: { $0.wsInUse },
                       onDisposeIdle: { $0.disposed = true }
                   ) {
                    cells[ready.cardID].displayedSlotID = ready.lease.slotID
                    cells[ready.cardID].displayedSurface = ready.lease.resource
                    cells[ready.cardID].displayedItemID = ready.lease.itemID
                    ready.lease.resource.wsInUse = true
                } else {
                    core.discardUnappliedLease(
                        slotID: ready.lease.slotID,
                        generation: ready.lease.generation,
                        leaseToken: ready.lease.leaseToken,
                        cardID: ready.cardID,
                        isResourceInUse: { $0.wsInUse },
                        onDisposeIdle: { $0.disposed = true }
                    )
                }

            case 90..<97:
                // WindowServer releases read lock on undisplayed surfaces.
                for s in allSurfaces where s.wsInUse {
                    let isDisplayed = cells.contains { $0.displayedSurface === s }
                    if !isDisplayed {
                        s.wsInUse = false
                    }
                }

            default:
                // Panel close teardown (`drainAndReleaseAll`).
                panelOpen = false
                for c in 0..<cellCount {
                    cells[c].itemID = nil
                    cells[c].bindGen &+= 1
                    cells[c].displayedSlotID = nil
                    cells[c].displayedSurface = nil
                    cells[c].displayedItemID = nil
                }
                pendingDecodeRequests.removeAll()
                core.drainAndReleaseAll(onDisposeIdle: { $0.disposed = true })
            }

            assertAllInvariants(step: step)
        }
    }

    @Test func backdropAppearanceClassifierMatchesLeanSpec() {
        // Explicit user overrides always win regardless of luminance.
        for pct in stride(from: 0.0, through: 1.0, by: 0.05) {
            #expect(BackdropAppearanceClassifier.resolveDark(mode: .light, currentDark: true, systemDark: true, luma: pct) == false)
            #expect(BackdropAppearanceClassifier.resolveDark(mode: .dark, currentDark: false, systemDark: false, luma: pct) == true)
        }

        // System mode over dark IDE (luma < 0.38) flips dark even when macOS system is light!
        #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: nil, systemDark: false, luma: 0.05) == true)
        #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: false, systemDark: false, luma: 0.12) == true)

        // System mode over light app (luma > 0.52) flips light even when macOS system is dark!
        #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: nil, systemDark: true, luma: 0.90) == false)
        #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: true, systemDark: true, luma: 0.85) == false)

        // Hysteresis deadband [0.38, 0.52] preserves current appearance (no flicker).
        for luma in [0.38, 0.42, 0.45, 0.48, 0.52] {
            #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: true, systemDark: false, luma: luma) == true)
            #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: false, systemDark: true, luma: luma) == false)
        }

        // Idempotence across all modes and luminance values.
        for mode in [BackdropAppearanceClassifier.Mode.system, .light, .dark] {
            for cur in [nil, false, true] as [Bool?] {
                for sys in [false, true] {
                    for luma in [nil, -0.5, 0.0, 0.37, 0.38, 0.45, 0.52, 0.53, 1.0, 1.5, .nan] as [Double?] {
                        let first = BackdropAppearanceClassifier.resolveDark(mode: mode, currentDark: cur, systemDark: sys, luma: luma)
                        let second = BackdropAppearanceClassifier.resolveDark(mode: mode, currentDark: first, systemDark: sys, luma: luma)
                        #expect(first == second)
                    }
                }
            }
        }
    }
}
