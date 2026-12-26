// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

/// Pictures of cards that scrolled away, which wait for the card to come back.
@Suite("Idle card pictures")
struct CardPictureCacheTests {
    private final class Surface {
        var isLent = false
    }

    private typealias Core = CardImageOwnershipCore<Int, Surface>

    /// Shows the picture of `item` in the card `card`, made if it is not there. Returns whether it was there.
    private func show(_ item: Int, in card: Int, generation: UInt64, core: inout Core) throws -> Bool {
        let id = "\(item)"
        core.bindCard(cardID: card, itemID: id, generation: generation, isResourceInUse: { _ in false }, onDisposeIdle: { _ in })
        if core.lookupWarm(itemID: id, cardID: card, bindingGeneration: generation, pixelWidth: 10, pixelHeight: 10, isPurgedEmpty: {
            $0.isLent = false
            return false
        }) != nil { return true }
        let reserved = core.reserveCommit(
            itemID: id, cardID: card, bindingGeneration: generation, pixelWidth: 10, pixelHeight: 10, bytesPerRow: 40, allocBytes: 400,
            sourceWidth: nil, sourceHeight: nil, isResourceInUse: { _ in false }, makeResource: { Surface() }, onDisposeIdle: { _ in }
        )
        let reservation = try #require(reserved)
        #expect(!reservation.resource.isLent, "a picture is never drawn into memory the system may take")
        let finished = core.finishCommit(
            reservation: reservation, itemID: id, cardID: card, bindingGeneration: generation, contentWidth: 10, contentHeight: 10,
            isResourceInUse: { _ in false }, onDisposeIdle: { _ in }
        )
        let lease = try #require(finished)
        let isShown = core.activateLease(
            slotID: lease.slotID, generation: lease.generation, leaseToken: lease.leaseToken, itemID: id, cardID: card,
            bindingGeneration: generation, isResourceInUse: { _ in false }, onDisposeIdle: { _ in }
        )
        #expect(isShown)
        return false
    }

    @Test("Scrolling back finds every picture that there was room for")
    func scrollingBackIsWarm() throws {
        var core = Core(maxWarmIdleSlots: 20, maxWarmIdleBytes: 8_000)
        var generation: UInt64 = 0
        for item in 0..<20 {
            generation += 1
            let wasThere = try show(item, in: item % 3, generation: generation, core: &core)
            #expect(!wasThere)
        }
        for item in (0..<20).reversed() {
            generation += 1
            let wasThere = try show(item, in: item % 3, generation: generation, core: &core)
            #expect(wasThere, "item \(item) was read again")
        }
        #expect(core.stats.totalSlots <= 23)
    }

    @Test("Only as many idle pictures are kept as there is room for, the oldest go first")
    func capacity() throws {
        var core = Core(maxWarmIdleSlots: 4, maxWarmIdleBytes: 8_000)
        for item in 0..<30 { _ = try show(item, in: 0, generation: UInt64(item + 1), core: &core) }
        #expect(core.stats.totalSlots <= 6)
        #expect(core.hasPicture(of: "27", pixelWidth: 10, pixelHeight: 10))
        #expect(!core.hasPicture(of: "3", pixelWidth: 10, pixelHeight: 10))
    }

    @Test("Idle pictures are lent to the system once, shown ones never")
    func lending() throws {
        var core = Core(maxWarmIdleSlots: 20, maxWarmIdleBytes: 8_000)
        for item in 0..<5 { _ = try show(item, in: 0, generation: UInt64(item + 1), core: &core) }
        var lent = 0
        core.lendIdleSlots(isResourceInUse: { _ in false }) { $0.isLent = true; lent += 1 }
        core.lendIdleSlots(isResourceInUse: { _ in false }) { _ in lent += 1 }
        #expect(lent == 4)
        #expect(core.picture(of: "4")?.resource.isLent == false)
        #expect(core.picture(of: "2") == nil, "what the system may take is not read")
    }
}
