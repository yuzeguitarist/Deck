// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation
import IOSurface
import os

/// Fixed-capacity pool of reusable BGRA8 IOSurfaces for history card image rendering.
///
/// Rendering decoded thumbnails via CPU `CGContext` directly into an `IOSurface` and assigning
/// `CALayer.contents = surface` bypasses CoreAnimation's `CABackingStoreUpdate_` /
/// `CA::CG::AccelRenderer` (`AGXMetalG17X`) path, eliminating the ~85 MB in-process Metal TBDR
/// tiler allocation while bounding total resident image memory strictly below 6 MiB.
///
/// Concurrency invariants (matching `ImagePipelineLifecycle.tla`):
/// - `BoundedFootprint`: total slots <= `maxSlots` and total bytes <= `maxTotalBytes`.
/// - `NoSlotDoubleOwnership`: distinct live slots never simultaneously hold the same `itemID`.
/// - `NoUseAfterRecycle`: monotonic per-slot `generation` checked before and after CPU blit.
/// - `ZeroLeakOnPanelClose`: `drainAndReleaseAll()` drops all non-writing surfaces immediately
///   and causes any in-flight writer to discard its surface upon completion.
nonisolated final class CardSurfacePool: @unchecked Sendable {
    static let shared = CardSurfacePool()

    struct SurfaceLease: @unchecked Sendable {
        let slotID: Int
        let generation: UInt64
        let surface: IOSurfaceRef
        let pixelWidth: Int
        let pixelHeight: Int
        let contentWidth: Int
        let contentHeight: Int
        let sourceSize: CGSize?

        var contentsRect: CGRect {
            CGRect(
                x: 0,
                y: 0,
                width: CGFloat(contentWidth) / CGFloat(max(1, pixelWidth)),
                height: CGFloat(contentHeight) / CGFloat(max(1, pixelHeight))
            )
        }
    }

    private struct Slot {
        let id: Int
        var surface: IOSurfaceRef
        var pixelWidth: Int
        var pixelHeight: Int
        var contentWidth: Int
        var contentHeight: Int
        var bytesPerRow: Int
        var allocBytes: Int
        var generation: UInt64
        var itemID: String?
        var ownerCardID: ObjectIdentifier?
        var hasPixels: Bool
        var isWriting: Bool
        var sourceSize: CGSize?
        var lastUsedTick: UInt64
    }

    private struct State: @unchecked Sendable {
        var isClosed = false
        var nextSlotID = 1
        var tick: UInt64 = 0
        var slots: [Slot] = []
    }

    static let maxSlots = 10
    static let maxTotalBytes = 3_500_000

    private static let sRGBColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private let lock = OSAllocatedUnfairLock(initialState: State())

    private init() {}

    /// Marks the pool open for a newly presented panel.
    func reopen() {
        lock.withLock { state in
            state.isClosed = false
        }
    }

    /// Returns a warm, already-rendered surface for `itemID` in O(1) if present and not purged.
    func lookupWarmSurface(
        for itemID: String,
        cardID: ObjectIdentifier,
        targetPixelSize: CGSize
    ) -> SurfaceLease? {
        let targetW = max(1, Int(targetPixelSize.width.rounded(.up)))
        let targetH = max(1, Int(targetPixelSize.height.rounded(.up)))

        return lock.withLock { state -> SurfaceLease? in
            guard !state.isClosed else { return nil }
            guard let idx = state.slots.firstIndex(where: {
                $0.itemID == itemID && $0.hasPixels && !$0.isWriting &&
                $0.pixelWidth == targetW && $0.pixelHeight == targetH &&
                ($0.ownerCardID == nil || $0.ownerCardID == cardID)
            }) else {
                return nil
            }

            var oldPurgeable: UInt32 = 0
            IOSurfaceSetPurgeable(state.slots[idx].surface, IOSurfacePurgeabilityState([]).rawValue, &oldPurgeable)
            if oldPurgeable == IOSurfacePurgeabilityState.purgeableEmpty.rawValue {
                state.slots[idx].hasPixels = false
                state.slots[idx].itemID = nil
                state.slots[idx].ownerCardID = nil
                return nil
            }

            // Release any other slot previously owned by this recycled card.
            for other in state.slots.indices where other != idx && state.slots[other].ownerCardID == cardID {
                state.slots[other].ownerCardID = nil
            }

            state.tick &+= 1
            state.slots[idx].ownerCardID = cardID
            state.slots[idx].lastUsedTick = state.tick
            let slot = state.slots[idx]
            return SurfaceLease(
                slotID: slot.id,
                generation: slot.generation,
                surface: slot.surface,
                pixelWidth: slot.pixelWidth,
                pixelHeight: slot.pixelHeight,
                contentWidth: slot.contentWidth,
                contentHeight: slot.contentHeight,
                sourceSize: slot.sourceSize
            )
        }
    }

    /// Detaches a recycled card from any slot it currently owns, leaving the slot warm for back-scroll.
    func unbind(cardID: ObjectIdentifier) {
        lock.withLock { state in
            for idx in state.slots.indices where state.slots[idx].ownerCardID == cardID {
                state.slots[idx].ownerCardID = nil
            }
        }
    }

    /// Blits a decoded `CGImage` aspect-fit centered into a pooled BGRA8 `IOSurface` on the CPU.
    /// Returns a lease only if the slot was neither recycled nor torn down during the blit.
    func commitImage(
        _ cgImage: CGImage,
        sourceSize: CGSize?,
        for itemID: String,
        cardID: ObjectIdentifier,
        targetPixelSize: CGSize
    ) -> SurfaceLease? {
        let targetW = max(1, Int(targetPixelSize.width.rounded(.up)))
        let targetH = max(1, Int(targetPixelSize.height.rounded(.up)))
        let bytesPerRow = Self.alignedBytesPerRow(width: targetW)
        let neededBytes = bytesPerRow * targetH

        guard neededBytes <= Self.maxTotalBytes else { return nil }

        struct Reservation: @unchecked Sendable {
            let slotID: Int
            let generation: UInt64
            let surface: IOSurfaceRef
            let width: Int
            let height: Int
            let bytesPerRow: Int
        }

        let reservation: Reservation? = lock.withLock { state -> Reservation? in
            guard !state.isClosed else { return nil }

            // Enforce NoSlotDoubleOwnership: clear any unowned slot holding this itemID elsewhere.
            for idx in state.slots.indices where state.slots[idx].itemID == itemID &&
                state.slots[idx].ownerCardID != cardID && !state.slots[idx].isWriting {
                if state.slots[idx].ownerCardID == nil {
                    state.slots[idx].itemID = nil
                    state.slots[idx].hasPixels = false
                }
            }

            // Release any other slot owned by cardID that does not match.
            var chosenIndex: Int?
            if let ownedIdx = state.slots.firstIndex(where: { $0.ownerCardID == cardID && !$0.isWriting }) {
                chosenIndex = ownedIdx
            } else if let emptyIdx = state.slots.firstIndex(where: { $0.itemID == nil && !$0.isWriting }) {
                chosenIndex = emptyIdx
            } else {
                let currentBytes = state.slots.reduce(0) { $0 + $1.allocBytes }
                if state.slots.count < Self.maxSlots, currentBytes + neededBytes <= Self.maxTotalBytes,
                   let surface = Self.makeSurface(width: targetW, height: targetH, bytesPerRow: bytesPerRow) {
                    let slotID = state.nextSlotID
                    state.nextSlotID += 1
                    state.slots.append(Slot(
                        id: slotID,
                        surface: surface,
                        pixelWidth: targetW,
                        pixelHeight: targetH,
                        contentWidth: 0,
                        contentHeight: 0,
                        bytesPerRow: bytesPerRow,
                        allocBytes: neededBytes,
                        generation: 0,
                        itemID: nil,
                        ownerCardID: nil,
                        hasPixels: false,
                        isWriting: false,
                        sourceSize: nil,
                        lastUsedTick: 0
                    ))
                    chosenIndex = state.slots.count - 1
                } else if let victimIdx = Self.pickEvictionCandidate(in: state.slots) {
                    chosenIndex = victimIdx
                }
            }

            guard let idx = chosenIndex else { return nil }

            // Detach cardID from any other slot to maintain 1:1 card ownership.
            for other in state.slots.indices where other != idx && state.slots[other].ownerCardID == cardID {
                state.slots[other].ownerCardID = nil
            }

            // Reallocate IOSurface only if target dimensions changed (e.g. panel height resize).
            if state.slots[idx].pixelWidth != targetW || state.slots[idx].pixelHeight != targetH {
                IOSurfaceSetPurgeable(state.slots[idx].surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
                guard let newSurface = Self.makeSurface(width: targetW, height: targetH, bytesPerRow: bytesPerRow) else {
                    return nil
                }
                state.slots[idx].surface = newSurface
                state.slots[idx].pixelWidth = targetW
                state.slots[idx].pixelHeight = targetH
                state.slots[idx].bytesPerRow = bytesPerRow
                state.slots[idx].allocBytes = neededBytes
            }

            // Enforce hard byte ceiling if card size grew.
            Self.trimExcessSlotsIfNeeded(&state, keepingIndex: idx)

            guard let finalIdx = state.slots.firstIndex(where: { $0.id == state.slots[idx].id }) ??
                (idx < state.slots.count ? idx : nil) else {
                return nil
            }

            state.tick &+= 1
            state.slots[finalIdx].generation &+= 1
            state.slots[finalIdx].itemID = itemID
            state.slots[finalIdx].ownerCardID = cardID
            state.slots[finalIdx].hasPixels = false
            state.slots[finalIdx].isWriting = true
            state.slots[finalIdx].sourceSize = sourceSize
            state.slots[finalIdx].lastUsedTick = state.tick

            let slot = state.slots[finalIdx]
            return Reservation(
                slotID: slot.id,
                generation: slot.generation,
                surface: slot.surface,
                width: slot.pixelWidth,
                height: slot.pixelHeight,
                bytesPerRow: slot.bytesPerRow
            )
        }

        guard let reservation else { return nil }

        // Perform fast CPU blit outside the lock (~40 us for 384x320 BGRA8; zero Metal).
        let blittedSize = Self.blitContent(
            cgImage,
            into: reservation.surface,
            surfaceWidth: reservation.width,
            surfaceHeight: reservation.height,
            bytesPerRow: reservation.bytesPerRow
        )

        return lock.withLock { state -> SurfaceLease? in
            guard let idx = state.slots.firstIndex(where: { $0.id == reservation.slotID }) else {
                // Slot was removed during drainAndReleaseAll().
                IOSurfaceSetPurgeable(reservation.surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
                return nil
            }

            state.slots[idx].isWriting = false

            guard let blittedSize,
                  !state.isClosed,
                  state.slots[idx].generation == reservation.generation,
                  state.slots[idx].itemID == itemID,
                  state.slots[idx].ownerCardID == cardID else {
                state.slots[idx].hasPixels = false
                state.slots[idx].itemID = nil
                state.slots[idx].ownerCardID = nil
                if state.isClosed {
                    IOSurfaceSetPurgeable(state.slots[idx].surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
                    state.slots.remove(at: idx)
                }
                return nil
            }

            state.slots[idx].contentWidth = blittedSize.width
            state.slots[idx].contentHeight = blittedSize.height
            state.slots[idx].hasPixels = true
            let slot = state.slots[idx]
            return SurfaceLease(
                slotID: slot.id,
                generation: slot.generation,
                surface: slot.surface,
                pixelWidth: slot.pixelWidth,
                pixelHeight: slot.pixelHeight,
                contentWidth: slot.contentWidth,
                contentHeight: slot.contentHeight,
                sourceSize: slot.sourceSize
            )
        }
    }

    /// Reclaims all pooled IOSurface backing stores immediately on panel close.
    func drainAndReleaseAll() {
        lock.withLock { state in
            state.isClosed = true
            var remaining: [Slot] = []
            for var slot in state.slots {
                slot.generation &+= 1
                slot.itemID = nil
                slot.ownerCardID = nil
                slot.hasPixels = false
                if slot.isWriting {
                    // Active 40 us CPU writer will see isClosed == true on completion and drop it.
                    remaining.append(slot)
                } else {
                    IOSurfaceSetPurgeable(slot.surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
                }
            }
            state.slots = remaining
        }
    }

    // MARK: - Helpers

    private static func alignedBytesPerRow(width: Int) -> Int {
        ((width * 4) + 63) & ~63
    }

    private static func makeSurface(width: Int, height: Int, bytesPerRow: Int) -> IOSurfaceRef? {
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: width,
            kIOSurfaceHeight: height,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfaceBytesPerRow: bytesPerRow,
            kIOSurfaceAllocSize: bytesPerRow * height,
            kIOSurfacePixelFormat: UInt32(0x42475241) // 'BGRA' (kCVPixelFormatType_32BGRA)
        ]
        guard let surface = IOSurfaceCreate(properties as CFDictionary) else { return nil }
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, CGColorSpace.sRGB)
        return surface
    }

    private static func pickEvictionCandidate(in slots: [Slot]) -> Int? {
        // Prefer LRU unowned & !IOSurfaceIsInUse slots first to avoid WindowServer lock stalls.
        var bestUnownedIdle: (index: Int, tick: UInt64)?
        var bestUnowned: (index: Int, tick: UInt64)?
        var bestAny: (index: Int, tick: UInt64)?
        for (idx, slot) in slots.enumerated() where !slot.isWriting {
            if slot.ownerCardID == nil {
                if !IOSurfaceIsInUse(slot.surface) {
                    if bestUnownedIdle == nil || slot.lastUsedTick < bestUnownedIdle!.tick {
                        bestUnownedIdle = (idx, slot.lastUsedTick)
                    }
                }
                if bestUnowned == nil || slot.lastUsedTick < bestUnowned!.tick {
                    bestUnowned = (idx, slot.lastUsedTick)
                }
            }
            if bestAny == nil || slot.lastUsedTick < bestAny!.tick {
                bestAny = (idx, slot.lastUsedTick)
            }
        }
        return bestUnownedIdle?.index ?? bestUnowned?.index ?? bestAny?.index
    }

    private static func trimExcessSlotsIfNeeded(_ state: inout State, keepingIndex: Int) {
        let keptID = state.slots[keepingIndex].id
        var total = state.slots.reduce(0) { $0 + $1.allocBytes }
        while total > Self.maxTotalBytes {
            guard let dropIdx = state.slots.enumerated()
                .filter({ $0.element.id != keptID && !$0.element.isWriting && $0.element.ownerCardID == nil })
                .min(by: { $0.element.lastUsedTick < $1.element.lastUsedTick })?.offset else {
                break
            }
            IOSurfaceSetPurgeable(state.slots[dropIdx].surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
            total -= state.slots[dropIdx].allocBytes
            state.slots.remove(at: dropIdx)
        }
    }

    private static func blitContent(
        _ image: CGImage,
        into surface: IOSurfaceRef,
        surfaceWidth: Int,
        surfaceHeight: Int,
        bytesPerRow: Int
    ) -> (width: Int, height: Int)? {
        IOSurfaceSetPurgeable(surface, IOSurfacePurgeabilityState([]).rawValue, nil)
        guard IOSurfaceLock(surface, [], nil) == kIOReturnSuccess else { return nil }
        defer { IOSurfaceUnlock(surface, [], nil) }

        let srcW = max(1, image.width)
        let srcH = max(1, image.height)
        let drawW: Int
        let drawH: Int
        if srcW <= surfaceWidth && srcH <= surfaceHeight {
            drawW = srcW
            drawH = srcH
        } else {
            let scale = min(CGFloat(surfaceWidth) / CGFloat(srcW), CGFloat(surfaceHeight) / CGFloat(srcH))
            drawW = max(1, min(surfaceWidth, Int((CGFloat(srcW) * scale).rounded())))
            drawH = max(1, min(surfaceHeight, Int((CGFloat(srcH) * scale).rounded())))
        }

        let baseAddress = IOSurfaceGetBaseAddress(surface)
        // Clear only the top rows that will hold the image content.
        memset(baseAddress, 0, bytesPerRow * drawH)

        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: surfaceWidth,
            height: surfaceHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // In CGBitmapContext (bottom-left origin), y = surfaceHeight - drawH lands in memory rows 0..<drawH (top-left).
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: surfaceHeight - drawH, width: drawW, height: drawH))

        // Clamp-extend 1 pixel past right and bottom borders so linear GPU sampling at the
        // contentsRect boundary never blends with zeroed alpha padding outside drawW x drawH.
        let raw = baseAddress.assumingMemoryBound(to: UInt8.self)
        if drawW < surfaceWidth {
            let srcOff = (drawW - 1) * 4
            let dstOff = drawW * 4
            for row in 0..<drawH {
                let rowPtr = raw + row * bytesPerRow
                memcpy(rowPtr + dstOff, rowPtr + srcOff, 4)
            }
        }
        if drawH < surfaceHeight {
            let lastRow = raw + (drawH - 1) * bytesPerRow
            let padRow = raw + drawH * bytesPerRow
            let copyBytes = min(surfaceWidth, drawW + 1) * 4
            memcpy(padRow, lastRow, copyBytes)
        }
        return (drawW, drawH)
    }
}
