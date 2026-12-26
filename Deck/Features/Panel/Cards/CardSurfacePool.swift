// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation
import IOSurface
import os

/// Bounded pool of reusable BGRA8 IOSurfaces for history card image rendering.
///
/// Delegates 100% of slot ownership, binding-generation validation, warm lookup, eviction,
/// and panel-close teardown to `CardImageOwnershipCore` (`Deck/Core/Panel/CardImageOwnershipCore.swift`),
/// ensuring production behavior stays locked 1-to-1 with `CardImageOwnership.tla`,
/// `verification/Invariants.lean`, and `CardImageOwnershipTests`.
nonisolated final class CardSurfacePool: @unchecked Sendable {
    static let shared = CardSurfacePool()

    struct SurfaceLease: @unchecked Sendable {
        let itemID: String
        let bindingGeneration: UInt64
        let slotID: Int
        let generation: UInt64
        let leaseToken: UInt64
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

        init(from lease: CardImageOwnershipCore<ObjectIdentifier, IOSurfaceRef>.Lease) {
            self.itemID = lease.itemID
            self.bindingGeneration = lease.bindingGeneration
            self.slotID = lease.slotID
            self.generation = lease.generation
            self.leaseToken = lease.leaseToken
            self.surface = lease.resource
            self.pixelWidth = lease.pixelWidth
            self.pixelHeight = lease.pixelHeight
            self.contentWidth = lease.contentWidth
            self.contentHeight = lease.contentHeight
            if let w = lease.sourceWidth, let h = lease.sourceHeight {
                self.sourceSize = CGSize(width: w, height: h)
            } else {
                self.sourceSize = nil
            }
        }
    }

    /// Pictures kept ready while the panel is open, about four screens of cards. The system may take the
    /// memory of the idle ones back at any time, so they do not count as the app's.
    static let maxWarmIdleSlots = 64
    static let maxWarmIdleBytes = 56_000_000
    static let maxSingleSurfaceBytes = 8_000_000

    private static let sRGBColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private let lock = OSAllocatedUnfairLock(
        initialState: CardImageOwnershipCore<ObjectIdentifier, IOSurfaceRef>(
            maxWarmIdleSlots: maxWarmIdleSlots,
            maxWarmIdleBytes: maxWarmIdleBytes,
            maxSingleSurfaceBytes: maxSingleSurfaceBytes
        )
    )

    private init() {}

    /// Whether the picture of `itemID` is ready in this size.
    func hasPicture(of itemID: String, targetPixelSize: CGSize) -> Bool {
        let width = max(1, Int(targetPixelSize.width.rounded(.up)))
        let height = max(1, Int(targetPixelSize.height.rounded(.up)))
        return lock.withLock { $0.hasPicture(of: itemID, pixelWidth: width, pixelHeight: height) }
    }

    /// A copy of the picture that the card of `itemID` shows, for a preview to begin with.
    func copyPicture(of itemID: String) -> CGImage? {
        lock.withLock { core -> CGImage? in
            guard let slot = core.picture(of: itemID), slot.contentWidth > 0, slot.contentHeight > 0,
                  IOSurfaceLock(slot.resource, .readOnly, nil) == kIOReturnSuccess else { return nil }
            defer { IOSurfaceUnlock(slot.resource, .readOnly, nil) }
            let context = CGContext(
                data: IOSurfaceGetBaseAddress(slot.resource), width: slot.contentWidth, height: slot.contentHeight,
                bitsPerComponent: 8, bytesPerRow: slot.bytesPerRow, space: Self.sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
            return context?.makeImage()
        }
    }

    func reopen() {
        lock.withLock { core in
            core.reopen()
        }
    }

    func bindCard(
        cardID: ObjectIdentifier,
        itemID: String,
        generation: UInt64,
        keepingSlotID: Int? = nil
    ) {
        lock.withLock { core in
            core.bindCard(
                cardID: cardID,
                itemID: itemID,
                generation: generation,
                keepingSlotID: keepingSlotID,
                isResourceInUse: Self.isSurfaceInUse,
                onDisposeIdle: Self.markVolatile
            )
            core.lendIdleSlots(isResourceInUse: Self.isSurfaceInUse, lend: Self.markVolatile)
        }
    }

    func lookupWarmSurface(
        for itemID: String,
        cardID: ObjectIdentifier,
        bindingGeneration: UInt64,
        targetPixelSize: CGSize
    ) -> SurfaceLease? {
        let targetW = max(1, Int(targetPixelSize.width.rounded(.up)))
        let targetH = max(1, Int(targetPixelSize.height.rounded(.up)))

        return lock.withLock { core -> SurfaceLease? in
            core.lookupWarm(
                itemID: itemID,
                cardID: cardID,
                bindingGeneration: bindingGeneration,
                pixelWidth: targetW,
                pixelHeight: targetH,
                isPurgedEmpty: Self.makeNonVolatileAndCheckPurged
            ).map(SurfaceLease.init(from:))
        }
    }

    func unbind(cardID: ObjectIdentifier) {
        lock.withLock { core in
            core.unbind(
                cardID: cardID,
                isResourceInUse: Self.isSurfaceInUse,
                onDisposeIdle: Self.markVolatile
            )
            core.lendIdleSlots(isResourceInUse: Self.isSurfaceInUse, lend: Self.markVolatile)
        }
    }

    func commitImage(
        _ cgImage: CGImage,
        sourceSize: CGSize?,
        for itemID: String,
        cardID: ObjectIdentifier,
        bindingGeneration: UInt64,
        targetPixelSize: CGSize
    ) -> SurfaceLease? {
        let targetW = max(1, Int(targetPixelSize.width.rounded(.up)))
        let targetH = max(1, Int(targetPixelSize.height.rounded(.up)))
        let bytesPerRow = Self.alignedBytesPerRow(width: targetW)
        let neededBytes = bytesPerRow * targetH

        let reservation = lock.withLock { core in
            core.reserveCommit(
                itemID: itemID,
                cardID: cardID,
                bindingGeneration: bindingGeneration,
                pixelWidth: targetW,
                pixelHeight: targetH,
                bytesPerRow: bytesPerRow,
                allocBytes: neededBytes,
                sourceWidth: sourceSize.map { Double($0.width) },
                sourceHeight: sourceSize.map { Double($0.height) },
                isResourceInUse: Self.isSurfaceInUse,
                makeResource: { Self.makeSurface(width: targetW, height: targetH, bytesPerRow: bytesPerRow) },
                onDisposeIdle: Self.markVolatile
            )
        }

        guard let reservation else { return nil }

        let blittedSize = Self.blitContent(
            cgImage,
            into: reservation.resource,
            surfaceWidth: reservation.width,
            surfaceHeight: reservation.height,
            bytesPerRow: reservation.bytesPerRow
        )

        return lock.withLock { core -> SurfaceLease? in
            core.finishCommit(
                reservation: reservation,
                itemID: itemID,
                cardID: cardID,
                bindingGeneration: bindingGeneration,
                contentWidth: blittedSize?.width,
                contentHeight: blittedSize?.height,
                isResourceInUse: Self.isSurfaceInUse,
                onDisposeIdle: Self.markVolatile
            ).map(SurfaceLease.init(from:))
        }
    }

    func activateLease(_ lease: SurfaceLease, cardID: ObjectIdentifier) -> Bool {
        lock.withLock { core in
            core.activateLease(
                slotID: lease.slotID,
                generation: lease.generation,
                leaseToken: lease.leaseToken,
                itemID: lease.itemID,
                cardID: cardID,
                bindingGeneration: lease.bindingGeneration,
                isResourceInUse: Self.isSurfaceInUse,
                onDisposeIdle: Self.markVolatile
            )
        }
    }

    func discardUnappliedLease(_ lease: SurfaceLease, cardID: ObjectIdentifier) {
        lock.withLock { core in
            core.discardUnappliedLease(
                slotID: lease.slotID,
                generation: lease.generation,
                leaseToken: lease.leaseToken,
                cardID: cardID,
                isResourceInUse: Self.isSurfaceInUse,
                onDisposeIdle: Self.markVolatile
            )
        }
    }

    func drainAndReleaseAll() {
        lock.withLock { core in
            core.drainAndReleaseAll(onDisposeIdle: Self.markVolatile)
        }
    }

    #if DEBUG
    func debugStats() -> CardImageOwnershipCore<ObjectIdentifier, IOSurfaceRef>.Stats {
        lock.withLock { $0.stats }
    }
    #endif

    // MARK: - IOSurface Helpers

    private static func alignedBytesPerRow(width: Int) -> Int {
        ((width * 4) + 63) & ~63
    }

    private static func isSurfaceInUse(_ surface: IOSurfaceRef) -> Bool {
        IOSurfaceIsInUse(surface)
    }

    private static func markVolatile(_ surface: IOSurfaceRef) {
        IOSurfaceSetPurgeable(surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
    }

    private static func makeNonVolatileAndCheckPurged(_ surface: IOSurfaceRef) -> Bool {
        var oldPurgeable: UInt32 = 0
        IOSurfaceSetPurgeable(surface, IOSurfacePurgeabilityState([]).rawValue, &oldPurgeable)
        return oldPurgeable == IOSurfacePurgeabilityState.purgeableEmpty.rawValue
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

        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: surfaceHeight - drawH, width: drawW, height: drawH))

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
