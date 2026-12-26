// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Single-source-of-truth ownership & lifecycle state machine shared directly by production
/// `CardSurfacePool` and the formal-conformance test suite (`CardImageOwnershipTests`).
///
/// Each method corresponds 1-to-1 with an action in `verification/tla/CardImageOwnership.tla`
/// and `CardImageOwnership` in `verification/Invariants.lean`:
/// - `bindCard`              ↔ `BindCellCold` / `RebindSameItemUpgrade`
/// - `lookupWarm`            ↔ `BindCellWarmHit`
/// - `unbind`                ↔ `RetireCell`
/// - `reserveCommit`         ↔ `ReserveAndBlit` / `DropStaleCommit`
/// - `finishCommit`          ↔ `FinishBlit`
/// - `activateLease`         ↔ `ActivateLease`
/// - `discardUnappliedLease` ↔ `DiscardUnappliedLease`
/// - `drainAndReleaseAll`    ↔ `StartClose` / `FinishClose`
nonisolated struct CardImageOwnershipCore<CardID: Hashable & Sendable, Resource: AnyObject>: @unchecked Sendable {
    struct Binding: Equatable, Sendable {
        let itemID: String
        let generation: UInt64
    }

    struct Lease: @unchecked Sendable {
        let itemID: String
        let bindingGeneration: UInt64
        let slotID: Int
        let generation: UInt64
        let leaseToken: UInt64
        let resource: Resource
        let pixelWidth: Int
        let pixelHeight: Int
        let contentWidth: Int
        let contentHeight: Int
        let sourceWidth: Double?
        let sourceHeight: Double?
    }

    struct Reservation: @unchecked Sendable {
        let slotID: Int
        let generation: UInt64
        let resource: Resource
        let width: Int
        let height: Int
        let bytesPerRow: Int
    }

    struct Slot: @unchecked Sendable {
        let id: Int
        var resource: Resource
        var pixelWidth: Int
        var pixelHeight: Int
        var contentWidth: Int
        var contentHeight: Int
        var bytesPerRow: Int
        var allocBytes: Int
        var generation: UInt64
        var pendingLeaseToken: UInt64?
        var itemID: String?
        var ownerCardID: CardID?
        var hasPixels: Bool
        var isWriting: Bool
        var sourceWidth: Double?
        var sourceHeight: Double?
        var lastUsedTick: UInt64
        /// Whether the system may take the pixels back while no card shows them.
        var isLentToSystem = false
    }

    struct Stats: Equatable, Sendable {
        let totalSlots: Int
        let ownedSlots: Int
        let writingSlots: Int
        let activeBindings: Int
    }

    let maxWarmIdleSlots: Int
    let maxWarmIdleBytes: Int
    let maxSingleSurfaceBytes: Int

    private(set) var isClosed = false
    private var nextSlotID = 1
    private var nextLeaseToken: UInt64 = 1
    private var tick: UInt64 = 0
    private(set) var slots: [Slot] = []
    private(set) var activeBindings: [CardID: Binding] = [:]

    init(
        maxWarmIdleSlots: Int = 6,
        maxWarmIdleBytes: Int = 4_000_000,
        maxSingleSurfaceBytes: Int = 8_000_000
    ) {
        self.maxWarmIdleSlots = maxWarmIdleSlots
        self.maxWarmIdleBytes = maxWarmIdleBytes
        self.maxSingleSurfaceBytes = maxSingleSurfaceBytes
    }

    var stats: Stats {
        Stats(
            totalSlots: slots.count,
            ownedSlots: slots.reduce(0) { $0 + ($1.ownerCardID != nil ? 1 : 0) },
            writingSlots: slots.reduce(0) { $0 + ($1.isWriting ? 1 : 0) },
            activeBindings: activeBindings.count
        )
    }

    mutating func reopen() {
        isClosed = false
    }

    /// Synchronously records `cardID`'s active `(itemID, generation)` and releases prior owned slots.
    /// When `keepingSlotID` names a rendered non-writing slot already holding `itemID` (same-item
    /// resize / HiDPI upgrade), that slot remains owned until `activateLease` swaps to the upgrade.
    mutating func bindCard(
        cardID: CardID,
        itemID: String,
        generation: UInt64,
        keepingSlotID: Int? = nil,
        isResourceInUse: (Resource) -> Bool,
        onDisposeIdle: (Resource) -> Void
    ) {
        activeBindings[cardID] = Binding(itemID: itemID, generation: generation)
        for idx in slots.indices where slots[idx].ownerCardID == cardID {
            let keep = keepingSlotID != nil
                && slots[idx].id == keepingSlotID
                && slots[idx].itemID == itemID
                && slots[idx].hasPixels
                && !slots[idx].isWriting
            if !keep {
                slots[idx].ownerCardID = nil
                slots[idx].pendingLeaseToken = nil
            }
        }
        trimExcessUnownedSlots(isResourceInUse: isResourceInUse, onDisposeIdle: onDisposeIdle)
    }

    /// Detaches `cardID` from any owned slot and invalidates in-flight commits for `cardID`.
    mutating func unbind(
        cardID: CardID,
        isResourceInUse: (Resource) -> Bool,
        onDisposeIdle: (Resource) -> Void
    ) {
        activeBindings.removeValue(forKey: cardID)
        for idx in slots.indices where slots[idx].ownerCardID == cardID {
            slots[idx].ownerCardID = nil
            slots[idx].pendingLeaseToken = nil
        }
        trimExcessUnownedSlots(isResourceInUse: isResourceInUse, onDisposeIdle: onDisposeIdle)
    }

    /// O(1) warm lookup binding an unowned (or already self-owned) rendered slot to `cardID`.
    /// Requires `activeBindings[cardID]` to match `(itemID, bindingGeneration)` identically so
    /// retired or cancelled cards can never resurrect a binding or claim an idle slot.
    mutating func lookupWarm(
        itemID: String,
        cardID: CardID,
        bindingGeneration: UInt64,
        pixelWidth: Int,
        pixelHeight: Int,
        isPurgedEmpty: (Resource) -> Bool
    ) -> Lease? {
        guard !isClosed else { return nil }
        let expected = Binding(itemID: itemID, generation: bindingGeneration)
        guard activeBindings[cardID] == expected else { return nil }

        guard let idx = slots.firstIndex(where: {
            $0.itemID == itemID && $0.hasPixels && !$0.isWriting &&
            $0.pixelWidth == pixelWidth && $0.pixelHeight == pixelHeight &&
            ($0.ownerCardID == nil || $0.ownerCardID == cardID)
        }) else {
            return nil
        }

        if isPurgedEmpty(slots[idx].resource) {
            slots[idx].hasPixels = false
            slots[idx].itemID = nil
            slots[idx].ownerCardID = nil
            slots[idx].isLentToSystem = false
            return nil
        }
        slots[idx].isLentToSystem = false

        for other in slots.indices where other != idx && slots[other].ownerCardID == cardID {
            slots[other].ownerCardID = nil
            slots[other].pendingLeaseToken = nil
        }

        tick &+= 1
        let leaseToken = nextLeaseToken
        nextLeaseToken &+= 1
        slots[idx].ownerCardID = cardID
        slots[idx].pendingLeaseToken = leaseToken
        slots[idx].lastUsedTick = tick
        let slot = slots[idx]
        return Lease(
            itemID: itemID,
            bindingGeneration: bindingGeneration,
            slotID: slot.id,
            generation: slot.generation,
            leaseToken: leaseToken,
            resource: slot.resource,
            pixelWidth: slot.pixelWidth,
            pixelHeight: slot.pixelHeight,
            contentWidth: slot.contentWidth,
            contentHeight: slot.contentHeight,
            sourceWidth: slot.sourceWidth,
            sourceHeight: slot.sourceHeight
        )
    }

    /// Reserves an unowned, non-writing, non-in-use slot for CPU blitting.
    /// Returns `nil` without mutating any slot if closed or if `activeBindings[cardID]` no longer matches.
    mutating func reserveCommit(
        itemID: String,
        cardID: CardID,
        bindingGeneration: UInt64,
        pixelWidth: Int,
        pixelHeight: Int,
        bytesPerRow: Int,
        allocBytes: Int,
        sourceWidth: Double?,
        sourceHeight: Double?,
        isResourceInUse: (Resource) -> Bool,
        makeResource: () -> Resource?,
        onDisposeIdle: (Resource) -> Void
    ) -> Reservation? {
        guard !isClosed, allocBytes <= maxSingleSurfaceBytes else { return nil }
        let expected = Binding(itemID: itemID, generation: bindingGeneration)
        guard activeBindings[cardID] == expected else { return nil }

        // Enforce NoSlotDoubleOwnership across unowned warm slots.
        for idx in slots.indices where slots[idx].itemID == itemID &&
            slots[idx].ownerCardID == nil && !slots[idx].isWriting {
            slots[idx].itemID = nil
            slots[idx].hasPixels = false
        }

        // An idle picture gives way only when there is no room for another one: it is what a card that
        // scrolls back into sight starts with.
        let idle = slots.lazy.filter { $0.ownerCardID == nil && !$0.isWriting && $0.itemID != nil }
        let hasRoom = idle.count < maxWarmIdleSlots
            && idle.reduce(0) { $0 + $1.allocBytes } + allocBytes <= maxWarmIdleBytes
        var chosenIndex: Int?
        if let sameSizeIdle = pickUnownedIdleCandidate(
            width: pixelWidth, height: pixelHeight, matchSize: true, emptyOnly: hasRoom, isResourceInUse: isResourceInUse
        ) {
            chosenIndex = sameSizeIdle
        } else if let anySizeIdle = pickUnownedIdleCandidate(
            width: pixelWidth, height: pixelHeight, matchSize: false, emptyOnly: hasRoom, isResourceInUse: isResourceInUse
        ) {
            guard let fresh = makeResource() else { return nil }
            onDisposeIdle(slots[anySizeIdle].resource)
            slots[anySizeIdle].resource = fresh
            slots[anySizeIdle].pixelWidth = pixelWidth
            slots[anySizeIdle].pixelHeight = pixelHeight
            slots[anySizeIdle].bytesPerRow = bytesPerRow
            slots[anySizeIdle].allocBytes = allocBytes
            chosenIndex = anySizeIdle
        } else {
            guard let fresh = makeResource() else { return nil }
            let unownedCount = slots.reduce(0) { $0 + (($1.ownerCardID == nil && !$1.isWriting) ? 1 : 0) }
            if unownedCount >= maxWarmIdleSlots,
               let replaceIdx = slots.enumerated()
                .filter({ $0.element.ownerCardID == nil && !$0.element.isWriting })
                .min(by: { $0.element.lastUsedTick < $1.element.lastUsedTick })?.offset {
                // Old resource may still be read by WindowServer; drop our handle without marking it volatile.
                slots[replaceIdx].resource = fresh
                slots[replaceIdx].pixelWidth = pixelWidth
                slots[replaceIdx].pixelHeight = pixelHeight
                slots[replaceIdx].bytesPerRow = bytesPerRow
                slots[replaceIdx].allocBytes = allocBytes
                slots[replaceIdx].hasPixels = false
                slots[replaceIdx].itemID = nil
                chosenIndex = replaceIdx
            } else {
                let slotID = nextSlotID
                nextSlotID += 1
                slots.append(Slot(
                    id: slotID,
                    resource: fresh,
                    pixelWidth: pixelWidth,
                    pixelHeight: pixelHeight,
                    contentWidth: 0,
                    contentHeight: 0,
                    bytesPerRow: bytesPerRow,
                    allocBytes: allocBytes,
                    generation: 0,
                    pendingLeaseToken: nil,
                    itemID: nil,
                    ownerCardID: nil,
                    hasPixels: false,
                    isWriting: false,
                    sourceWidth: nil,
                    sourceHeight: nil,
                    lastUsedTick: 0
                ))
                chosenIndex = slots.count - 1
            }
        }

        guard let idx = chosenIndex else { return nil }

        // Keep any currently displayed slot for `cardID` (same-item resize/upgrade) owned until
        // MainActor atomically swaps to this slot via `activateLease`.
        tick &+= 1
        slots[idx].generation &+= 1
        slots[idx].pendingLeaseToken = nil
        slots[idx].itemID = itemID
        slots[idx].ownerCardID = cardID
        slots[idx].hasPixels = false
        slots[idx].isWriting = true
        slots[idx].isLentToSystem = false
        slots[idx].sourceWidth = sourceWidth
        slots[idx].sourceHeight = sourceHeight
        slots[idx].lastUsedTick = tick

        let slot = slots[idx]
        return Reservation(
            slotID: slot.id,
            generation: slot.generation,
            resource: slot.resource,
            width: slot.pixelWidth,
            height: slot.pixelHeight,
            bytesPerRow: slot.bytesPerRow
        )
    }

    /// Completes a CPU blit, returning a live lease iff the panel is open and the card's binding
    /// and slot generation still match identically.
    mutating func finishCommit(
        reservation: Reservation,
        itemID: String,
        cardID: CardID,
        bindingGeneration: UInt64,
        contentWidth: Int?,
        contentHeight: Int?,
        isResourceInUse: (Resource) -> Bool,
        onDisposeIdle: (Resource) -> Void
    ) -> Lease? {
        guard let idx = slots.firstIndex(where: { $0.id == reservation.slotID }) else {
            onDisposeIdle(reservation.resource)
            return nil
        }

        slots[idx].isWriting = false

        let expected = Binding(itemID: itemID, generation: bindingGeneration)
        guard let contentWidth,
              let contentHeight,
              !isClosed,
              activeBindings[cardID] == expected,
              slots[idx].generation == reservation.generation,
              slots[idx].itemID == itemID,
              slots[idx].ownerCardID == cardID else {
            slots[idx].hasPixels = false
            slots[idx].itemID = nil
            if slots[idx].ownerCardID == cardID {
                slots[idx].ownerCardID = nil
            }
            if isClosed {
                onDisposeIdle(slots[idx].resource)
                slots.remove(at: idx)
            } else {
                trimExcessUnownedSlots(isResourceInUse: isResourceInUse, onDisposeIdle: onDisposeIdle)
            }
            return nil
        }

        slots[idx].contentWidth = contentWidth
        slots[idx].contentHeight = contentHeight
        slots[idx].hasPixels = true
        let leaseToken = nextLeaseToken
        nextLeaseToken &+= 1
        slots[idx].pendingLeaseToken = leaseToken
        let slot = slots[idx]
        trimExcessUnownedSlots(isResourceInUse: isResourceInUse, onDisposeIdle: onDisposeIdle)
        return Lease(
            itemID: itemID,
            bindingGeneration: bindingGeneration,
            slotID: slot.id,
            generation: slot.generation,
            leaseToken: leaseToken,
            resource: slot.resource,
            pixelWidth: slot.pixelWidth,
            pixelHeight: slot.pixelHeight,
            contentWidth: slot.contentWidth,
            contentHeight: slot.contentHeight,
            sourceWidth: slot.sourceWidth,
            sourceHeight: slot.sourceHeight
        )
    }

    /// MainActor atomic handoff: verifies `slotID`/`generation` is still live for `cardID`'s
    /// active `(itemID, bindingGeneration)` and detaches any previously displayed slot owned by
    /// `cardID` on the exact MainActor turn `CALayer.contents` swaps to this lease.
    mutating func activateLease(
        slotID: Int,
        generation: UInt64,
        leaseToken: UInt64,
        itemID: String,
        cardID: CardID,
        bindingGeneration: UInt64,
        isResourceInUse: (Resource) -> Bool,
        onDisposeIdle: (Resource) -> Void
    ) -> Bool {
        guard !isClosed else { return false }
        let expected = Binding(itemID: itemID, generation: bindingGeneration)
        guard activeBindings[cardID] == expected else { return false }
        guard let idx = slots.firstIndex(where: {
            $0.id == slotID &&
            $0.generation == generation &&
            $0.pendingLeaseToken == leaseToken &&
            $0.itemID == itemID &&
            $0.ownerCardID == cardID &&
            $0.hasPixels &&
            !$0.isWriting
        }) else {
            return false
        }

        for other in slots.indices where other != idx && slots[other].ownerCardID == cardID {
            slots[other].ownerCardID = nil
            slots[other].pendingLeaseToken = nil
        }
        tick &+= 1
        slots[idx].pendingLeaseToken = nil
        slots[idx].lastUsedTick = tick
        trimExcessUnownedSlots(isResourceInUse: isResourceInUse, onDisposeIdle: onDisposeIdle)
        return true
    }

    /// Releases an unapplied lease returned by a worker `finishCommit` whose MainActor task was
    /// cancelled before attaching, leaving any currently displayed slot owned and untouched.
    mutating func discardUnappliedLease(
        slotID: Int,
        generation: UInt64,
        leaseToken: UInt64,
        cardID: CardID,
        isResourceInUse: (Resource) -> Bool,
        onDisposeIdle: (Resource) -> Void
    ) {
        guard let idx = slots.firstIndex(where: {
            $0.id == slotID &&
            $0.generation == generation &&
            $0.pendingLeaseToken == leaseToken &&
            $0.ownerCardID == cardID &&
            !$0.isWriting
        }) else {
            return
        }

        slots[idx].ownerCardID = nil
        slots[idx].pendingLeaseToken = nil
        if isClosed {
            onDisposeIdle(slots[idx].resource)
            slots.remove(at: idx)
        } else {
            trimExcessUnownedSlots(isResourceInUse: isResourceInUse, onDisposeIdle: onDisposeIdle)
        }
    }

    /// Hands every idle picture nobody shows any more to `lend`, once each: the system may take its memory
    /// back, and `lookupWarm` finds out whether it did.
    mutating func lendIdleSlots(isResourceInUse: (Resource) -> Bool, lend: (Resource) -> Void) {
        for idx in slots.indices where slots[idx].ownerCardID == nil && !slots[idx].isWriting
            && slots[idx].hasPixels && !slots[idx].isLentToSystem && !isResourceInUse(slots[idx].resource) {
            slots[idx].isLentToSystem = true
            lend(slots[idx].resource)
        }
    }

    /// Whether a rendered picture of `itemID` in this size is there, shown or idle.
    func hasPicture(of itemID: String, pixelWidth: Int, pixelHeight: Int) -> Bool {
        slots.contains {
            $0.itemID == itemID && $0.pixelWidth == pixelWidth && $0.pixelHeight == pixelHeight && ($0.hasPixels || $0.isWriting)
        }
    }

    /// The rendered picture of `itemID`, whoever shows it.
    func picture(of itemID: String) -> Slot? {
        slots.first { $0.itemID == itemID && $0.hasPixels && !$0.isWriting && !$0.isLentToSystem }
    }

    /// Marks the pool closed and disposes every non-writing surface immediately.
    mutating func drainAndReleaseAll(onDisposeIdle: (Resource) -> Void) {
        isClosed = true
        activeBindings.removeAll(keepingCapacity: false)
        var remaining: [Slot] = []
        for var slot in slots {
            slot.generation &+= 1
            slot.pendingLeaseToken = nil
            slot.itemID = nil
            slot.ownerCardID = nil
            slot.hasPixels = false
            if slot.isWriting {
                remaining.append(slot)
            } else {
                onDisposeIdle(slot.resource)
            }
        }
        slots = remaining
    }

    // MARK: - Helpers

    private func pickUnownedIdleCandidate(
        width: Int,
        height: Int,
        matchSize: Bool,
        emptyOnly: Bool,
        isResourceInUse: (Resource) -> Bool
    ) -> Int? {
        var bestEmpty: (index: Int, tick: UInt64)?
        var bestLRU: (index: Int, tick: UInt64)?
        for (idx, slot) in slots.enumerated()
        where slot.ownerCardID == nil && !slot.isWriting && !isResourceInUse(slot.resource) {
            if matchSize && (slot.pixelWidth != width || slot.pixelHeight != height) {
                continue
            }
            if slot.itemID == nil {
                if bestEmpty == nil || slot.lastUsedTick < bestEmpty!.tick {
                    bestEmpty = (idx, slot.lastUsedTick)
                }
            } else if emptyOnly {
                continue
            }
            if bestLRU == nil || slot.lastUsedTick < bestLRU!.tick {
                bestLRU = (idx, slot.lastUsedTick)
            }
        }
        return bestEmpty?.index ?? bestLRU?.index
    }

    private mutating func trimExcessUnownedSlots(
        isResourceInUse: (Resource) -> Bool,
        onDisposeIdle: (Resource) -> Void
    ) {
        var unownedCount = 0
        var unownedBytes = 0
        for slot in slots where slot.ownerCardID == nil && !slot.isWriting {
            unownedCount += 1
            unownedBytes += slot.allocBytes
        }
        while unownedCount > maxWarmIdleSlots || unownedBytes > maxWarmIdleBytes {
            guard let dropIdx = slots.enumerated()
                .filter({ $0.element.ownerCardID == nil && !$0.element.isWriting && !isResourceInUse($0.element.resource) })
                .min(by: { $0.element.lastUsedTick < $1.element.lastUsedTick })?.offset else {
                break
            }
            onDisposeIdle(slots[dropIdx].resource)
            unownedBytes -= slots[dropIdx].allocBytes
            unownedCount -= 1
            slots.remove(at: dropIdx)
        }
    }
}
