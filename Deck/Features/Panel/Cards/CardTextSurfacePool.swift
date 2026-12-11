// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CoreText
import IOSurface
import QuartzCore

/// Bounded pool of reusable CPU-rendered Display P3 BGRA8 `IOSurface`s for history card & row text.
///
/// Replacing per-card/per-row `CATextLayer`s with pooled `IOSurface`s eliminates single-buffered
/// `CABackingStore` allocations (`CoreAnimation` `-5 to -6 MB`) and WindowServer synchronization
/// stalls (`CABackingStoreSynchronize -> wait_for_synchronize`).
///
/// Non-aliasing invariant:
/// - CPU writes into `IOSurfaceLock` ONLY occur on a surface that is unowned AND satisfies
///   `!IOSurfaceIsInUse(surface)` (a 2 ns shared-memory check, zero syscalls).
/// - Warm slots remain cached by `cacheKey` across recycle so reverse scroll & hover redraws hit
///   in O(1) with zero CoreText calls.
/// - Single-line text renders directly via CoreText `CTLineDraw` (zero `NSLayoutManager` /
///   `NSTextStorage` / `NSStringDrawing` allocations per cell).
/// - `drainAndReleaseAll()` marks every surface volatile and drops all slots on panel close.
@MainActor
final class CardTextSurfacePool {
    static let shared = CardTextSurfacePool()

    /// Hard warm-cache caps matching visible cells + ring headroom under a strict byte ceiling.
    /// Active visible cells always allocate when no unowned slot exists so visible text never blanks.
    static let maxSlots = 20
    static let maxTotalBytes = 2_400_000

    private static let bgraPixelFormat: UInt32 = 0x42475241 // 'BGRA'
    private static let displayP3Space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    struct Lease {
        let slotID: Int
        let generation: UInt64
        let surface: IOSurfaceRef
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private struct Slot {
        let id: Int
        var surface: IOSurfaceRef
        var pixelWidth: Int
        var pixelHeight: Int
        var bytesPerRow: Int
        var allocBytes: Int
        var generation: UInt64
        var cacheKey: String?
        var ownerID: ObjectIdentifier?
        var hasPixels: Bool
        var lastUsedTick: UInt64
    }

    private var isClosed = false
    private var nextSlotID = 1
    private var tick: UInt64 = 0
    private var slots: [Slot] = []

    // Per-minute cached `relativeDate()` strings (invalidated automatically when minute rolls over).
    private var dateCacheMinuteBucket: Int64 = -1
    private var dateCache: [Int64: String] = [:]

    private init() {}

    /// Marks the pool open for a newly presented panel.
    func reopen() {
        isClosed = false
    }

    /// Returns a per-minute memoized `relativeDate()` string, avoiding per-recycle formatter work.
    func relativeDateString(for timestamp: Int64) -> String {
        let nowBucket = Int64(Date().timeIntervalSince1970) / 60
        if nowBucket != dateCacheMinuteBucket {
            dateCacheMinuteBucket = nowBucket
            dateCache.removeAll(keepingCapacity: true)
        }
        let key = timestamp / 60
        if let hit = dateCache[key] {
            return hit
        }
        let formatted = timestamp.relativeDate()
        if dateCache.count >= 256 {
            dateCache.removeAll(keepingCapacity: true)
        }
        dateCache[key] = formatted
        return formatted
    }

    /// Looks up a warm surface for `cacheKey` or renders into an idle (`!IOSurfaceIsInUse`) pooled surface.
    func acquireOrRender(
        cacheKey: String,
        ownerID: ObjectIdentifier,
        pointSize: CGSize,
        scale: CGFloat,
        appearance: NSAppearance,
        draw: (CGContext) -> Void
    ) -> Lease? {
        guard !isClosed, pointSize.width > 0.5, pointSize.height > 0.5 else { return nil }
        let effectiveScale = max(1, scale)
        let pxW = max(1, Int(ceil(pointSize.width * effectiveScale)))
        let pxH = max(1, Int(ceil(pointSize.height * effectiveScale)))
        let bytesPerRow = Self.alignedBytesPerRow(width: pxW)
        let neededBytes = bytesPerRow * pxH
        guard neededBytes <= Self.maxTotalBytes else { return nil }

        // 1) Fast path: O(1) warm cache hit (zero CoreText, zero CGContext, zero IOSurfaceLock).
        if let hitIdx = slots.firstIndex(where: {
            $0.hasPixels && $0.cacheKey == cacheKey && $0.pixelWidth == pxW && $0.pixelHeight == pxH
                && ($0.ownerID == nil || $0.ownerID == ownerID)
        }) {
            var oldPurgeable: UInt32 = 0
            IOSurfaceSetPurgeable(slots[hitIdx].surface, IOSurfacePurgeabilityState([]).rawValue, &oldPurgeable)
            if oldPurgeable != IOSurfacePurgeabilityState.purgeableEmpty.rawValue {
                for other in slots.indices where other != hitIdx && slots[other].ownerID == ownerID {
                    slots[other].ownerID = nil
                }
                tick &+= 1
                slots[hitIdx].ownerID = ownerID
                slots[hitIdx].lastUsedTick = tick
                let slot = slots[hitIdx]
                return Lease(
                    slotID: slot.id,
                    generation: slot.generation,
                    surface: slot.surface,
                    pixelWidth: slot.pixelWidth,
                    pixelHeight: slot.pixelHeight
                )
            }
            slots[hitIdx].hasPixels = false
            slots[hitIdx].cacheKey = nil
        }

        // 2) Detach owner from any previous slot (keeps old pixels warm & safe while WindowServer reads it).
        for idx in slots.indices where slots[idx].ownerID == ownerID {
            slots[idx].ownerID = nil
        }

        // 3) Select an unowned slot strictly satisfying !IOSurfaceIsInUse(surface).
        var chosenIdx: Int?
        var bestSameSize: (index: Int, tick: UInt64)?
        var bestIdle: (index: Int, tick: UInt64)?
        for (idx, slot) in slots.enumerated() where slot.ownerID == nil && !IOSurfaceIsInUse(slot.surface) {
            if slot.pixelWidth == pxW && slot.pixelHeight == pxH {
                if bestSameSize == nil || slot.lastUsedTick < bestSameSize!.tick {
                    bestSameSize = (idx, slot.lastUsedTick)
                }
            }
            if bestIdle == nil || slot.lastUsedTick < bestIdle!.tick {
                bestIdle = (idx, slot.lastUsedTick)
            }
        }

        if let exact = bestSameSize {
            chosenIdx = exact.index
        } else {
            let currentBytes = slots.reduce(0) { $0 + $1.allocBytes }
            let canGrow = slots.count < Self.maxSlots && currentBytes + neededBytes <= Self.maxTotalBytes
            if canGrow,
               let surface = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) {
                let id = nextSlotID
                nextSlotID += 1
                slots.append(Slot(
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
                    lastUsedTick: 0
                ))
                chosenIdx = slots.count - 1
            } else if let idle = bestIdle {
                chosenIdx = idle.index
            } else if let dropIdx = slots.enumerated()
                .filter({ $0.element.ownerID == nil })
                .min(by: { $0.element.lastUsedTick < $1.element.lastUsedTick })?.offset,
                let surface = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) {
                // Every unowned slot is momentarily in-use by WindowServer; drop the oldest unowned
                // reference (WindowServer retains its own Mach port) and allocate a clean surface.
                slots[dropIdx].surface = surface
                slots[dropIdx].pixelWidth = pxW
                slots[dropIdx].pixelHeight = pxH
                slots[dropIdx].bytesPerRow = bytesPerRow
                slots[dropIdx].allocBytes = neededBytes
                slots[dropIdx].hasPixels = false
                slots[dropIdx].cacheKey = nil
                chosenIdx = dropIdx
            } else if let surface = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) {
                // All existing slots are owned by simultaneously visible on-screen cells (e.g. 5+
                // full-body text cards); allow temporary growth so visible text never blanks.
                let id = nextSlotID
                nextSlotID += 1
                slots.append(Slot(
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
                    lastUsedTick: 0
                ))
                chosenIdx = slots.count - 1
            }
        }

        guard let idx = chosenIdx else { return nil }

        // Reallocate surface only if dimensions changed.
        if slots[idx].pixelWidth != pxW || slots[idx].pixelHeight != pxH {
            IOSurfaceSetPurgeable(slots[idx].surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
            guard let resized = Self.makeSurface(width: pxW, height: pxH, bytesPerRow: bytesPerRow) else {
                return nil
            }
            slots[idx].surface = resized
            slots[idx].pixelWidth = pxW
            slots[idx].pixelHeight = pxH
            slots[idx].bytesPerRow = bytesPerRow
            slots[idx].allocBytes = neededBytes
        }

        let targetID = slots[idx].id
        trimExcessSlotsIfNeeded(keepingID: targetID)
        guard let finalIdx = slots.firstIndex(where: { $0.id == targetID }) else { return nil }

        let surface = slots[finalIdx].surface
        IOSurfaceSetPurgeable(surface, IOSurfacePurgeabilityState([]).rawValue, nil)
        guard IOSurfaceLock(surface, [], nil) == kIOReturnSuccess else { return nil }
        defer { IOSurfaceUnlock(surface, [], nil) }

        let base = IOSurfaceGetBaseAddress(surface)
        let rowBytes = IOSurfaceGetBytesPerRow(surface)
        memset(base, 0, rowBytes * pxH)

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: Self.displayP3Space,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        // Flip to top-left origin in points matching flipped AppKit view coordinates.
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: effectiveScale, y: -effectiveScale)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(false)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        // Direct CoreText drawing needs no NSGraphicsContext; multi-line drawWrapped binds it lazily.
        Self.activeContext = ctx
        Self.activeAppearance = appearance
        defer {
            Self.activeContext = nil
            Self.activeAppearance = nil
        }
        draw(ctx)

        tick &+= 1
        slots[finalIdx].generation &+= 1
        slots[finalIdx].cacheKey = cacheKey
        slots[finalIdx].ownerID = ownerID
        slots[finalIdx].hasPixels = true
        slots[finalIdx].lastUsedTick = tick

        let slot = slots[finalIdx]
        return Lease(
            slotID: slot.id,
            generation: slot.generation,
            surface: slot.surface,
            pixelWidth: slot.pixelWidth,
            pixelHeight: slot.pixelHeight
        )
    }

    /// Detaches an owner from its bound slot while preserving warm pixels for reverse scrolling.
    func unbind(ownerID: ObjectIdentifier) {
        for idx in slots.indices where slots[idx].ownerID == ownerID {
            slots[idx].ownerID = nil
        }
    }

    /// Releases every pooled surface immediately on panel close (`0 B` retained).
    func drainAndReleaseAll() {
        isClosed = true
        for slot in slots {
            IOSurfaceSetPurgeable(slot.surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
        }
        slots.removeAll(keepingCapacity: false)
        dateCacheMinuteBucket = -1
        dateCache.removeAll(keepingCapacity: false)
        Self.ellipsisCache.removeAll(keepingCapacity: false)
    }

    // MARK: - Direct CoreText Single-Line & Lazy Wrapped Drawing Helpers

    private static var activeContext: CGContext?
    private static var activeAppearance: NSAppearance?
    private static var ellipsisCache: [String: CTLine] = [:]

    private static let wrappedLeftStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.alignment = .left
        return p
    }()

    private static let wrappedCenterStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.alignment = .center
        return p
    }()

    private static let ctFontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    private static let ctColorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)

    private static func ellipsisToken(font: NSFont, cgColor: CGColor) -> CTLine {
        let key = "\(font.fontName)_\(Int((font.pointSize * 10).rounded()))_\(cgColor.hashValue)"
        if let cached = ellipsisCache[key] { return cached }
        let attr = NSAttributedString(string: "…", attributes: [ctFontKey: font, ctColorKey: cgColor])
        let token = CTLineCreateWithAttributedString(attr)
        if ellipsisCache.count >= 64 { ellipsisCache.removeAll() }
        ellipsisCache[key] = token
        return token
    }

    static func drawSingleLine(
        _ string: String,
        font: NSFont,
        color: NSColor,
        in rect: CGRect,
        alignment: NSTextAlignment = .left
    ) {
        guard !string.isEmpty, rect.width > 0.5, rect.height > 0.5, let ctx = activeContext else { return }
        let cgColor = color.cgColor
        let attr = NSAttributedString(string: string, attributes: [ctFontKey: font, ctColorKey: cgColor])
        let rawLine = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var lineW = CGFloat(CTLineGetTypographicBounds(rawLine, &ascent, &descent, &leading))
        let drawLine: CTLine
        if lineW > rect.width + 0.5 {
            let token = ellipsisToken(font: font, cgColor: cgColor)
            if let truncated = CTLineCreateTruncatedLine(rawLine, Double(rect.width), .end, token) {
                drawLine = truncated
                lineW = CGFloat(CTLineGetTypographicBounds(truncated, &ascent, &descent, &leading))
            } else {
                drawLine = rawLine
            }
        } else {
            drawLine = rawLine
        }

        let drawX: CGFloat = switch alignment {
        case .right: rect.maxX - min(lineW, rect.width)
        case .center: rect.minX + (rect.width - min(lineW, rect.width)) * 0.5
        default: rect.minX
        }
        let baselineY = rect.minY + ceil(ascent)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(drawLine, ctx)
        ctx.restoreGState()
    }

    static func drawSingleLineAttributed(
        _ attributed: NSAttributedString,
        in rect: CGRect,
        alignment: NSTextAlignment = .left
    ) {
        guard attributed.length > 0, rect.width > 0.5, rect.height > 0.5, let ctx = activeContext else { return }
        let rawLine = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        var lineW = CGFloat(CTLineGetTypographicBounds(rawLine, &ascent, &descent, &leading))
        let drawLine: CTLine
        if lineW > rect.width + 0.5 {
            let firstFont = (attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) ?? .systemFont(ofSize: 11)
            let firstColor = (attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) ?? .secondaryLabelColor
            let token = ellipsisToken(font: firstFont, cgColor: firstColor.cgColor)
            if let truncated = CTLineCreateTruncatedLine(rawLine, Double(rect.width), .end, token) {
                drawLine = truncated
                lineW = CGFloat(CTLineGetTypographicBounds(truncated, &ascent, &descent, &leading))
            } else {
                drawLine = rawLine
            }
        } else {
            drawLine = rawLine
        }

        let drawX: CGFloat = switch alignment {
        case .right: rect.maxX - min(lineW, rect.width)
        case .center: rect.minX + (rect.width - min(lineW, rect.width)) * 0.5
        default: rect.minX
        }
        let baselineY = rect.minY + ceil(ascent)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(drawLine, ctx)
        ctx.restoreGState()
    }

    static func drawWrapped(
        _ attributed: NSAttributedString,
        in rect: CGRect,
        alignment: NSTextAlignment? = nil
    ) {
        guard attributed.length > 0, rect.width > 0.5, rect.height > 0.5,
              let ctx = activeContext, let appearance = activeAppearance else { return }
        appearance.performAsCurrentDrawingAppearance {
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            defer { NSGraphicsContext.restoreGraphicsState() }
            if let alignment {
                let mutable = NSMutableAttributedString(attributedString: attributed)
                let style: NSParagraphStyle = alignment == .center ? wrappedCenterStyle : wrappedLeftStyle
                mutable.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: mutable.length))
                mutable.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            } else {
                attributed.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
        }
    }

    // MARK: - Surface Allocation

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

    private func trimExcessSlotsIfNeeded(keepingID: Int) {
        var total = slots.reduce(0) { $0 + $1.allocBytes }
        while total > Self.maxTotalBytes {
            let dropIdx = slots.enumerated()
                .filter { $0.element.id != keepingID && $0.element.ownerID == nil && !IOSurfaceIsInUse($0.element.surface) }
                .min(by: { $0.element.lastUsedTick < $1.element.lastUsedTick })?.offset
                ?? slots.enumerated()
                    .filter { $0.element.id != keepingID && $0.element.ownerID == nil }
                    .min(by: { $0.element.lastUsedTick < $1.element.lastUsedTick })?.offset
            guard let dropIdx else { break }
            IOSurfaceSetPurgeable(slots[dropIdx].surface, IOSurfacePurgeabilityState.purgeableVolatile.rawValue, nil)
            total -= slots[dropIdx].allocBytes
            slots.remove(at: dropIdx)
        }
    }
}
