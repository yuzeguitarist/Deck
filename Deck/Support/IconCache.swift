// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import os.lock

nonisolated final class IconCache: @unchecked Sendable {
    private static let initState = OSAllocatedUnfairLock(initialState: false)
    static var isInitialized: Bool { initState.withLock { $0 } }

    static let shared: IconCache = {
        initState.withLock { $0 = true }
        return IconCache()
    }()

    /// Compact single-representation icons (`64×64` px @2x) keyed by file path.
    /// Avoids retaining AppKit's full multi-resolution `NSWorkspace` icon stacks (up to 1024×1024 px).
    private let baseCache: NSCache<NSString, NSImage>

    /// Direct `CGImage` backing cache for pure-`CALayer` cells (zero `NSImage` wrapper overhead).
    private let cgCache: NSCache<NSString, CGImage>

    /// Sized copies keyed by file path + size.
    private let sizedCache: NSCache<NSString, NSImage>
    private let loadingQueue = DispatchQueue(label: "com.deck.file-icons", qos: .utility)

    private static let compactPointSize: CGFloat = 32
    private static let compactPixelSize: Int = 64

    private init() {
        let base = NSCache<NSString, NSImage>()
        base.countLimit = 128
        base.totalCostLimit = 2 * 1024 * 1024

        let cg = NSCache<NSString, CGImage>()
        cg.countLimit = 128
        cg.totalCostLimit = 2 * 1024 * 1024

        let sized = NSCache<NSString, NSImage>()
        sized.countLimit = 128
        sized.totalCostLimit = 1 * 1024 * 1024

        self.baseCache = base
        self.cgCache = cg
        self.sizedCache = sized
    }

    static func clearIfInitialized() {
        guard isInitialized else { return }
        shared.clear()
    }

    func clear() {
        baseCache.removeAllObjects()
        cgCache.removeAllObjects()
        sizedCache.removeAllObjects()
    }

    /// Returns the cached icon for a file path.
    /// - Important: Do not mutate the returned image (e.g. `.size`). Use `icon(forFile:size:)` instead.
    func icon(forFile path: String) -> NSImage {
        baseIcon(forFile: path)
    }

    func cachedIcon(forFile path: String) -> NSImage? {
        baseCache.object(forKey: path as NSString)
    }

    func cachedCGImage(forFile path: String) -> CGImage? {
        cgCache.object(forKey: path as NSString)
    }

    func loadCGImage(forFile path: String) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cachedCGImage(forFile: path) { return cached }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let image: CGImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                loadingQueue.async {
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let resolved = autoreleasepool { self.resolveCompactCGImage(forFile: path) }
                    continuation.resume(returning: resolved)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled ? nil : image
    }

    func loadIcon(forFile path: String) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cachedIcon(forFile: path) { return cached }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let icon: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                loadingQueue.async {
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let icon = autoreleasepool { self.baseIcon(forFile: path) }
                    continuation.resume(returning: icon)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled ? nil : icon
    }

    func icon(forFile path: String, size: NSSize) -> NSImage {
        let w = max(1, Int(size.width.rounded()))
        let h = max(1, Int(size.height.rounded()))
        let key = "\(path)|\(w)x\(h)" as NSString

        if let cached = sizedCache.object(forKey: key) {
            return cached
        }

        // Large fallback requests (e.g. 400pt PDF icon) are rasterized at requested size without polluting baseCache.
        if max(w, h) > Self.compactPixelSize {
            return autoreleasepool {
                let raw = NSWorkspace.shared.icon(forFile: path)
                let targetSize = NSSize(width: CGFloat(w), height: CGFloat(h))
                var rect = NSRect(origin: .zero, size: targetSize)
                if let cg = raw.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                    let compact = NSImage(cgImage: cg, size: targetSize)
                    sizedCache.setObject(compact, forKey: key, cost: cg.bytesPerRow * cg.height)
                    return compact
                }
                raw.size = targetSize
                return raw
            }
        }

        if let cg = resolveCompactCGImage(forFile: path) {
            let sized = NSImage(cgImage: cg, size: NSSize(width: CGFloat(w), height: CGFloat(h)))
            sizedCache.setObject(sized, forKey: key, cost: cg.bytesPerRow * cg.height)
            return sized
        }

        let base = baseIcon(forFile: path)
        guard let sized = base.copy() as? NSImage else {
            return base
        }
        sized.size = NSSize(width: CGFloat(w), height: CGFloat(h))
        sizedCache.setObject(sized, forKey: key, cost: Self.compactPixelSize * Self.compactPixelSize * 4)
        return sized
    }

    private func baseIcon(forFile path: String) -> NSImage {
        let key = path as NSString
        if let cached = baseCache.object(forKey: key) {
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        baseCache.setObject(icon, forKey: key, cost: Self.compactPixelSize * Self.compactPixelSize * 4)
        return icon
    }

    private func resolveCompactCGImage(forFile path: String) -> CGImage? {
        let key = path as NSString
        if let cached = cgCache.object(forKey: key) {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        var proposed = NSRect(x: 0, y: 0, width: Self.compactPointSize, height: Self.compactPointSize)
        let hints: [NSImageRep.HintKey: Any] = [.ctm: AffineTransform(scale: 2.0)]
        let extracted = raw.cgImage(forProposedRect: &proposed, context: nil, hints: hints)

        let compact: CGImage?
        if let extracted, extracted.width <= Self.compactPixelSize * 2, extracted.height <= Self.compactPixelSize * 2 {
            compact = extracted
        } else {
            // Re-render oversized reps down to compactPixelSize so we never pin a 1024×1024 bitmap.
            compact = Self.rasterizeCompact(raw, pixelSize: Self.compactPixelSize) ?? extracted
        }

        if let compact {
            let cost = compact.bytesPerRow * compact.height
            cgCache.setObject(compact, forKey: key, cost: cost)
        }
        return compact
    }

    private static func rasterizeCompact(_ image: NSImage, pixelSize: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelSize,
                  height: pixelSize,
                  bitsPerComponent: 8,
                  bytesPerRow: pixelSize * 4,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(
            in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.current = prev
        return ctx.makeImage()
    }
}
