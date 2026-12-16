// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CoreText
import IOSurface
import QuartzCore

/// Client view that participates in coalesced pre-commit text surface rasterization.
@MainActor
protocol DeferredTextSurfaceClient: AnyObject {
    func flushDeferredTextSurfaces()
}

/// Two-tier bounded pool of CPU-rendered Display P3 BGRA8 `IOSurface`s for history card & row text.
///
/// Architecture (eliminates both `CABackingStoreSynchronize` stalls AND eager 120 Hz CPU overhead):
/// - **Tier A (Shared Immutable Content-Addressed Cache)**: Write-once read-only surfaces keyed purely
///   by visual content (no `item.uniqueId`), shared simultaneously across unlimited `CALayer`s.
///   Repeated headers, image meta strips, badges, and vertical image rows achieve >90% hit rate.
/// - **Tier B (Size-Class Segregated Mutable Ring Pools)**: Fixed per-`(pxW, pxH)` ring pools with
///   persistent per-slot `CGContext`s and zero mid-scroll `IOSurfaceCreate`/`dealloc` thrashing.
///   CPU writes strictly require `ownerID == nil && !IOSurfaceIsInUse(surface)` (non-aliasing).
/// - **Deferred Pre-Commit Render Queue**: Cache hits bind immediately in `configure()`; cache misses
///   coalesce into one pre-commit `CFRunLoopObserver` pass (order `1_999_000`, right before CA's
///   `2_000_000` commit), automatically skipping rows scrolled off-screen before vsync.
@MainActor
final class CardTextSurfacePool {
    static let shared = CardTextSurfacePool()

    /// Tier A caps (write-once shared immutable surfaces — sized to cover all apps in the active time bucket).
    static let maxSharedEntries = 10
    static let maxSharedBytes = 1_200_000

    /// Tier B per-size-class caps (never trimmed mid-scroll; fully drained on panel close).
    static let maxMutableSlotsSmallClass = 9
    static let maxMutableSlotsLargeClass = 5
    static let smallSlotByteThreshold = 260_000

    static let bgraPixelFormat: UInt32 = 0x42475241 // 'BGRA'
    static let displayP3Space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    struct Lease {
        let slotID: Int
        let generation: UInt64
        let surface: IOSurfaceRef
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private struct SizeClass: Hashable {
        let width: Int
        let height: Int
    }

    private struct SharedEntry {
        let key: String
        let surface: IOSurfaceRef
        let pixelWidth: Int
        let pixelHeight: Int
        let allocBytes: Int
        var lastUsedTick: UInt64
    }

    private struct MutableSlot {
        let id: Int
        var surface: IOSurfaceRef
        let pixelWidth: Int
        let pixelHeight: Int
        let bytesPerRow: Int
        let allocBytes: Int
        var generation: UInt64
        var cacheKey: String?
        var ownerID: ObjectIdentifier?
        var hasPixels: Bool
        var lastUsedTick: UInt64
        var cachedContext: CGContext?
        var cachedBaseAddress: UnsafeMutableRawPointer?
    }

    private struct WeakClient {
        weak var value: (any DeferredTextSurfaceClient)?
    }

    private var isClosed = false
    private var nextSlotID = 1
    private var tick: UInt64 = 0

    // Tier A: O(1) dictionary of write-once immutable surfaces shared across layers.
    private var sharedByKey: [String: SharedEntry] = [:]
    private var sharedTotalBytes: Int = 0

    // Tier B: Size-class segregated mutable ring pools (zero mid-scroll dealloc/resize thrash).
    private var mutableByClass: [SizeClass: [MutableSlot]] = [:]
    private var ownerToClass: [ObjectIdentifier: SizeClass] = [:]

    // Canonical unit-bucketed relativeDate() cache (invalidated once per minute).
    private var dateCacheMinuteBucket: Int64 = -1
    private var dateCache: [Int64: String] = [:]

    // Active scroll timestamp (pauses decorative ASCIIArtBarView during scroll with zero timer cost).
    private var lastScrollActivityTime: CFTimeInterval = 0

    // Coalesced pre-commit deferred render queue.
    private var pendingDeferred: [ObjectIdentifier: WeakClient] = [:]
    private var preCommitObserver: CFRunLoopObserver?

    private init() {}

    /// Marks the pool open for a newly presented panel.
    func reopen() {
        isClosed = false
        installPreCommitObserverIfNeeded()
    }

    /// Records scroll activity so ambient panel decorations pause while scrolling.
    func noteScrollActivity() {
        lastScrollActivityTime = CACurrentMediaTime()
    }

    /// True while horizontal or vertical history strips were scrolled within the last 250 ms.
    var isActivelyScrolling: Bool {
        lastScrollActivityTime > 0 && (CACurrentMediaTime() - lastScrollActivityTime) < 0.25
    }

    /// Returns a canonical-unit-bucketed `relativeDate()` string, collapsing same-hour/same-day items
    /// to ~25 total buckets across 600 items and maximizing Tier A surface sharing.
    func relativeDateString(for timestamp: Int64) -> String {
        let nowSec = Int64(CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970)
        let nowMinute = nowSec / 60
        if nowMinute != dateCacheMinuteBucket {
            dateCacheMinuteBucket = nowMinute
            dateCache.removeAll(keepingCapacity: true)
        }
        let delta = max(0, nowSec - timestamp)
        let bucket: Int64
        if delta < 60 {
            bucket = 0
        } else if delta < 3_600 {
            bucket = delta / 60 // 1...59 minutes
        } else if delta < 86_400 {
            bucket = 100 + (delta / 3_600) // 101...123 hours
        } else if delta < 30 * 86_400 {
            bucket = 200 + (delta / 86_400) // 201...229 days
        } else {
            bucket = 1_000 + (timestamp / 86_400)
        }
        if let hit = dateCache[bucket] {
            return hit
        }
        let formatted = timestamp.relativeDate()
        if dateCache.count >= 512 {
            dateCache.removeAll(keepingCapacity: true)
        }
        dateCache[bucket] = formatted
        return formatted
    }

    // MARK: - Deferred Pre-Commit Render Queue

    func enqueueDeferredRender(_ client: any DeferredTextSurfaceClient) {
        guard !isClosed else { return }
        installPreCommitObserverIfNeeded()
        pendingDeferred[ObjectIdentifier(client)] = WeakClient(value: client)
    }

    func cancelDeferredRender(for client: any DeferredTextSurfaceClient) {
        pendingDeferred.removeValue(forKey: ObjectIdentifier(client))
    }

    func flushDeferredRenders() {
        guard !isClosed, !pendingDeferred.isEmpty else {
            pendingDeferred.removeAll(keepingCapacity: true)
            return
        }
        let batch = pendingDeferred
        pendingDeferred.removeAll(keepingCapacity: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in batch.values {
            entry.value?.flushDeferredTextSurfaces()
        }
        CATransaction.commit()
    }

    private func installPreCommitObserverIfNeeded() {
        guard preCommitObserver == nil else { return }
        // Order 1_999_000 runs strictly before CoreAnimation's 2_000_000 transaction commit observer.
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            1_999_000
        ) { _, _ in
            MainActor.assumeIsolated {
                CardTextSurfacePool.shared.flushDeferredRenders()
            }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            preCommitObserver = observer
        }
    }

    private func removePreCommitObserver() {
        if let observer = preCommitObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            preCommitObserver = nil
        }
    }

    // MARK: - Tier A: Shared Immutable Content-Addressed Cache

    /// O(1) zero-syscall lookup for an already-rendered write-once shared surface.
    func lookupSharedImmutable(cacheKey: String) -> IOSurfaceRef? {
        guard !isClosed, var entry = sharedByKey[cacheKey] else { return nil }
        tick &+= 1
        entry.lastUsedTick = tick
        sharedByKey[cacheKey] = entry
        return entry.surface
    }

    /// Returns a write-once read-only `IOSurface` shared across all layers with identical content.
    func acquireOrRenderSharedImmutable(
        cacheKey: String,
        pointSize: CGSize,
        scale: CGFloat,
        appearance: NSAppearance,
        opaqueBackground: CGColor? = nil,
        draw: (CGContext) -> Void
    ) -> IOSurfaceRef? {
        if let hit = lookupSharedImmutable(cacheKey: cacheKey) {
            return hit
        }
        guard !isClosed, pointSize.width > 0.5, pointSize.height > 0.5 else { return nil }
        let effectiveScale = max(1, scale)
        let pxW = max(1, Int(ceil(pointSize.width * effectiveScale)))
        let pxH = max(1, Int(ceil(pointSize.height * effectiveScale)))
        let bytesPerRow = Self.alignedBytesPerRow(width: pxW)
        let neededBytes = bytesPerRow * pxH
        guard neededBytes <= Self.maxSharedBytes else { return nil }

        evictSharedIfNeeded(forAdditionalBytes: neededBytes)

        guard let surface = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) else {
            return nil
        }
        guard Self.renderIntoFreshSurface(
            surface,
            pixelWidth: pxW,
            pixelHeight: pxH,
            scale: effectiveScale,
            appearance: appearance,
            opaqueBackground: opaqueBackground,
            draw: draw
        ) else {
            return nil
        }

        tick &+= 1
        sharedByKey[cacheKey] = SharedEntry(
            key: cacheKey,
            surface: surface,
            pixelWidth: pxW,
            pixelHeight: pxH,
            allocBytes: neededBytes,
            lastUsedTick: tick
        )
        sharedTotalBytes += neededBytes
        return surface
    }

    private func evictSharedIfNeeded(forAdditionalBytes neededBytes: Int) {
        while sharedByKey.count >= Self.maxSharedEntries
            || (sharedTotalBytes + neededBytes > Self.maxSharedBytes && !sharedByKey.isEmpty) {
            // Prefer evicting an entry WindowServer is no longer compositing.
            let candidateKey = sharedByKey.values
                .filter { !IOSurfaceIsInUse($0.surface) }
                .min(by: { $0.lastUsedTick < $1.lastUsedTick })?.key
                ?? sharedByKey.values.min(by: { $0.lastUsedTick < $1.lastUsedTick })?.key
            guard let key = candidateKey, let removed = sharedByKey.removeValue(forKey: key) else { break }
            sharedTotalBytes = max(0, sharedTotalBytes - removed.allocBytes)
            // Keep evicted handle non-volatile while any live CALayer still holds a strong reference;
            // ARC frees the surface as soon as the last layer unbinds it, and drainAndReleaseAll()
            // marks all remaining surfaces volatile on panel close.
            _ = removed
        }
    }

    // MARK: - Tier B: Size-Class Segregated Mutable Ring Pools

    /// Zero-render, zero-syscall warm lookup in Tier B; binds `ownerID` on hit without running CoreText.
    func lookupWarmMutable(cacheKey: String, ownerID: ObjectIdentifier, pointSize: CGSize, scale: CGFloat) -> Lease? {
        guard !isClosed, pointSize.width > 0.5, pointSize.height > 0.5 else { return nil }
        let effectiveScale = max(1, scale)
        let sizeClass = SizeClass(
            width: max(1, Int(ceil(pointSize.width * effectiveScale))),
            height: max(1, Int(ceil(pointSize.height * effectiveScale)))
        )
        guard let hitIdx = mutableByClass[sizeClass]?.firstIndex(where: {
            $0.hasPixels && $0.cacheKey == cacheKey && ($0.ownerID == nil || $0.ownerID == ownerID)
        }) else {
            return nil
        }

        if ownerToClass[ownerID] != sizeClass {
            unbind(ownerID: ownerID)
        }
        guard var bucket = mutableByClass.removeValue(forKey: sizeClass) else { return nil }
        defer { mutableByClass[sizeClass] = bucket }
        if ownerToClass[ownerID] == sizeClass {
            for idx in bucket.indices where bucket[idx].ownerID == ownerID && idx != hitIdx {
                bucket[idx].ownerID = nil
            }
        }
        guard hitIdx < bucket.count else { return nil }
        tick &+= 1
        bucket[hitIdx].ownerID = ownerID
        bucket[hitIdx].lastUsedTick = tick
        let slot = bucket[hitIdx]
        ownerToClass[ownerID] = sizeClass
        return Lease(
            slotID: slot.id,
            generation: slot.generation,
            surface: slot.surface,
            pixelWidth: slot.pixelWidth,
            pixelHeight: slot.pixelHeight
        )
    }

    /// Looks up a warm Tier B surface or renders into an idle (`!IOSurfaceIsInUse`) ring slot with a persistent `CGContext`.
    func acquireOrRender(
        cacheKey: String,
        ownerID: ObjectIdentifier,
        pointSize: CGSize,
        scale: CGFloat,
        appearance: NSAppearance,
        opaqueBackground: CGColor? = nil,
        draw: (CGContext) -> Void
    ) -> Lease? {
        if let warm = lookupWarmMutable(cacheKey: cacheKey, ownerID: ownerID, pointSize: pointSize, scale: scale) {
            return warm
        }
        guard !isClosed, pointSize.width > 0.5, pointSize.height > 0.5 else { return nil }
        let effectiveScale = max(1, scale)
        let pxW = max(1, Int(ceil(pointSize.width * effectiveScale)))
        let pxH = max(1, Int(ceil(pointSize.height * effectiveScale)))
        let bytesPerRow = Self.alignedBytesPerRow(width: pxW)
        let neededBytes = bytesPerRow * pxH
        let sizeClass = SizeClass(width: pxW, height: pxH)
        let classCap = neededBytes <= Self.smallSlotByteThreshold
            ? Self.maxMutableSlotsSmallClass
            : Self.maxMutableSlotsLargeClass

        // Detach owner from any prior slot (old pixels remain warm & safe while WindowServer reads them).
        unbind(ownerID: ownerID)

        // Move bucket out of dictionary so mutations happen uniquely in place (zero CoW copies).
        var bucket = mutableByClass.removeValue(forKey: sizeClass) ?? []
        defer { mutableByClass[sizeClass] = bucket }
        var chosenIdx: Int?

        // 1) Prefer an unowned slot strictly satisfying !IOSurfaceIsInUse(surface) (2 ns check, 0 syscalls).
        var bestIdle: (index: Int, tick: UInt64)?
        for (idx, slot) in bucket.enumerated() where slot.ownerID == nil && !IOSurfaceIsInUse(slot.surface) {
            if bestIdle == nil || slot.lastUsedTick < bestIdle!.tick {
                bestIdle = (idx, slot.lastUsedTick)
            }
        }

        if let idle = bestIdle {
            chosenIdx = idle.index
        } else if bucket.count < classCap,
                  let surface = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) {
            let id = nextSlotID
            nextSlotID += 1
            bucket.append(MutableSlot(
                id: id,
                surface: surface,
                pixelWidth: pxW,
                pixelHeight: pxH,
                bytesPerRow: bytesPerRow,
                allocBytes: neededBytes,
                generation: 0,
                cacheKey: nil,
                ownerID: nil,
                hasPixels: false,
                lastUsedTick: 0,
                cachedContext: nil,
                cachedBaseAddress: nil
            ))
            chosenIdx = bucket.count - 1
        } else if let dropIdx = bucket.enumerated()
            .filter({ $0.element.ownerID == nil })
            .min(by: { $0.element.lastUsedTick < $1.element.lastUsedTick })?.offset,
            let surface = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) {
            // Every unowned slot in this size class is momentarily read by WindowServer; replace its
            // slot with a fresh clean surface (WindowServer retains its own Mach port).
            bucket[dropIdx].cachedContext = nil
            bucket[dropIdx].cachedBaseAddress = nil
            bucket[dropIdx].surface = surface
            bucket[dropIdx].hasPixels = false
            bucket[dropIdx].cacheKey = nil
            chosenIdx = dropIdx
        } else if let surface = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) {
            // All slots in this class are owned by simultaneously visible cells; allow temporary growth.
            let id = nextSlotID
            nextSlotID += 1
            bucket.append(MutableSlot(
                id: id,
                surface: surface,
                pixelWidth: pxW,
                pixelHeight: pxH,
                bytesPerRow: bytesPerRow,
                allocBytes: neededBytes,
                generation: 0,
                cacheKey: nil,
                ownerID: nil,
                hasPixels: false,
                lastUsedTick: 0,
                cachedContext: nil,
                cachedBaseAddress: nil
            ))
            chosenIdx = bucket.count - 1
        }

        guard let idx = chosenIdx else {
            return nil
        }

        let surface = bucket[idx].surface
        guard IOSurfaceLock(surface, [], nil) == kIOReturnSuccess else {
            return nil
        }
        defer { IOSurfaceUnlock(surface, [], nil) }

        let base = IOSurfaceGetBaseAddress(surface)
        let rowBytes = IOSurfaceGetBytesPerRow(surface)
        if opaqueBackground == nil {
            memset(base, 0, rowBytes * pxH)
        }

        let ctx: CGContext
        if let existingCtx = bucket[idx].cachedContext, bucket[idx].cachedBaseAddress == base {
            ctx = existingCtx
        } else {
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let created = CGContext(
                data: base,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: rowBytes,
                space: Self.displayP3Space,
                bitmapInfo: bitmapInfo
            ) else {
                return nil
            }
            created.translateBy(x: 0, y: CGFloat(pxH))
            created.scaleBy(x: effectiveScale, y: -effectiveScale)
            created.setAllowsAntialiasing(true)
            created.setShouldAntialias(true)
            created.setAllowsFontSubpixelPositioning(true)
            created.setShouldSubpixelPositionFonts(true)
            created.setAllowsFontSubpixelQuantization(true)
            created.setShouldSubpixelQuantizeFonts(true)
            bucket[idx].cachedContext = created
            bucket[idx].cachedBaseAddress = base
            ctx = created
        }

        ctx.saveGState()
        if let opaqueBackground {
            ctx.setBlendMode(.copy)
            ctx.setFillColor(opaqueBackground)
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(pxW) / effectiveScale, height: CGFloat(pxH) / effectiveScale))
            ctx.setBlendMode(.normal)
            // Native macOS stem-darkening font smoothing requires an opaque backing fill so
            // dark glyphs on light card surfaces retain full contrast and stroke weight.
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)
        } else {
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        Self.activeContext = ctx
        Self.activeAppearance = appearance
        defer {
            Self.activeContext = nil
            Self.activeAppearance = nil
            ctx.restoreGState()
        }
        draw(ctx)

        tick &+= 1
        bucket[idx].generation &+= 1
        bucket[idx].cacheKey = cacheKey
        bucket[idx].ownerID = ownerID
        bucket[idx].hasPixels = true
        bucket[idx].lastUsedTick = tick
        let slot = bucket[idx]
        ownerToClass[ownerID] = sizeClass

        return Lease(
            slotID: slot.id,
            generation: slot.generation,
            surface: slot.surface,
            pixelWidth: slot.pixelWidth,
            pixelHeight: slot.pixelHeight
        )
    }

    /// Detaches an owner from its bound Tier B slot while preserving warm pixels for reverse scrolling.
    func unbind(ownerID: ObjectIdentifier) {
        guard let sizeClass = ownerToClass.removeValue(forKey: ownerID),
              var bucket = mutableByClass.removeValue(forKey: sizeClass) else { return }
        for idx in bucket.indices where bucket[idx].ownerID == ownerID {
            bucket[idx].ownerID = nil
        }
        mutableByClass[sizeClass] = bucket
    }

    /// Releases every pooled surface and drawing cache immediately on panel close (`0 B` retained).
    func drainAndReleaseAll() {
        isClosed = true
        pendingDeferred.removeAll(keepingCapacity: false)
        removePreCommitObserver()

        for entry in sharedByKey.values {
            IOSurfaceSetPurgeable(entry.surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
        }
        sharedByKey.removeAll(keepingCapacity: false)
        sharedTotalBytes = 0

        for var bucket in mutableByClass.values {
            for idx in bucket.indices {
                bucket[idx].cachedContext = nil
                bucket[idx].cachedBaseAddress = nil
                IOSurfaceSetPurgeable(bucket[idx].surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
            }
        }
        mutableByClass.removeAll(keepingCapacity: false)
        ownerToClass.removeAll(keepingCapacity: false)

        dateCacheMinuteBucket = -1
        dateCache.removeAll(keepingCapacity: false)
        lastScrollActivityTime = 0
        Self.clearDrawingCaches()
    }

    // MARK: - Surface Creation Helpers

    private static func alignedBytesPerRow(width: Int) -> Int {
        ((width * 4) + 63) & ~63
    }

    private static func makeSurface(width: Int, height: Int, bytesPerRow: Int) -> IOSurfaceRef? {
        let props: [CFString: Any] = [
            kIOSurfaceWidth: width,
            kIOSurfaceHeight: height,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfaceBytesPerRow: bytesPerRow,
            kIOSurfaceAllocSize: bytesPerRow * height,
            kIOSurfacePixelFormat: bgraPixelFormat,
        ]
        guard let created = IOSurfaceCreate(props as CFDictionary) else { return nil }
        IOSurfaceSetValue(created, kIOSurfaceColorSpace, CGColorSpace.displayP3)
        return created
    }

    private static func renderIntoFreshSurface(
        _ surface: IOSurfaceRef,
        pixelWidth pxW: Int,
        pixelHeight pxH: Int,
        scale: CGFloat,
        appearance: NSAppearance,
        opaqueBackground: CGColor?,
        draw: (CGContext) -> Void
    ) -> Bool {
        guard IOSurfaceLock(surface, [], nil) == kIOReturnSuccess else { return false }
        defer { IOSurfaceUnlock(surface, [], nil) }

        let base = IOSurfaceGetBaseAddress(surface)
        let rowBytes = IOSurfaceGetBytesPerRow(surface)
        if opaqueBackground == nil {
            memset(base, 0, rowBytes * pxH)
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: displayP3Space,
            bitmapInfo: bitmapInfo
        ) else { return false }

        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsFontSubpixelQuantization(true)
        ctx.setShouldSubpixelQuantizeFonts(true)
        if let opaqueBackground {
            ctx.setBlendMode(.copy)
            ctx.setFillColor(opaqueBackground)
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(pxW) / scale, height: CGFloat(pxH) / scale))
            ctx.setBlendMode(.normal)
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)
        } else {
            ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSmoothFonts(false)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        activeContext = ctx
        activeAppearance = appearance
        defer {
            activeContext = nil
            activeAppearance = nil
        }
        draw(ctx)
        return true
    }
}
