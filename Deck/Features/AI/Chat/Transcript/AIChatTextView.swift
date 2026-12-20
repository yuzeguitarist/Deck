// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import IOSurface
import QuartzCore

/// Text of the conversation: selectable, never edited. The empty space beside its lines is not text.
///
/// Renders via `wantsUpdateLayer` into bounded 128 pt CPU-locked BGRA8 `IOSurface` strip tiles using
/// `NSLayoutManager.drawBackground` + `drawGlyphs`. This preserves 100% of `NSTextView` selection,
/// copy, accessibility, and custom `AIChatProseLayoutManager` typography while completely avoiding
/// `NSView.draw(_:)` and macOS 27's QuartzCore Whippet AGX Metal promotion (`+100 MB` / `CA::CG::Queue`).
class AIChatTextView: NSTextView {
    private static let tileHeight: CGFloat = 128
    private static let bgraPixelFormat: UInt32 = 0x42475241 // 'BGRA'
    private static let displayP3Space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    /// Global bounded pool of reusable `IOSurface` tiles shared across all `AIChatTextView`s.
    /// Prevents per-view spare retention and eliminates `IOSurfaceLock` contention with WindowServer
    /// by checking `IOSurfaceIsInUse(surface) == false` before recycling.
    private struct PooledSurface {
        let surface: IOSurfaceRef
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private static let maxPooledSurfaces = 10
    private static var pooledSurfaces: [PooledSurface] = []
    private static var attachedViewCount = 0

    static func purgeTileSurfacePool() {
        pooledSurfaces.removeAll()
    }

    private static func acquirePooledSurface(pixelWidth: Int, pixelHeight: Int) -> IOSurfaceRef? {
        for idx in pooledSurfaces.indices.reversed() {
            let entry = pooledSurfaces[idx]
            if entry.pixelWidth == pixelWidth && entry.pixelHeight == pixelHeight && !IOSurfaceIsInUse(entry.surface) {
                pooledSurfaces.remove(at: idx)
                return entry.surface
            }
        }
        let bytesPerRow = ((pixelWidth * 4) + 63) & ~63
        let props: [CFString: Any] = [
            kIOSurfaceWidth: pixelWidth,
            kIOSurfaceHeight: pixelHeight,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfaceBytesPerRow: bytesPerRow,
            kIOSurfaceAllocSize: bytesPerRow * pixelHeight,
            kIOSurfacePixelFormat: bgraPixelFormat,
        ]
        guard let created = IOSurfaceCreate(props as CFDictionary) else { return nil }
        IOSurfaceSetValue(created, kIOSurfaceColorSpace, CGColorSpace.displayP3)
        return created
    }

    private static func returnPooledSurface(_ surface: IOSurfaceRef, pixelWidth: Int, pixelHeight: Int) {
        guard attachedViewCount > 0 else { return }
        if pooledSurfaces.count >= maxPooledSurfaces {
            if let idleIdx = pooledSurfaces.firstIndex(where: { !IOSurfaceIsInUse($0.surface) }) {
                pooledSurfaces.remove(at: idleIdx)
            } else {
                pooledSurfaces.removeFirst()
            }
        }
        pooledSurfaces.append(PooledSurface(surface: surface, pixelWidth: pixelWidth, pixelHeight: pixelHeight))
    }

    private final class StripTile {
        let layer: CALayer
        var surface: IOSurfaceRef?
        var pixelWidth: Int = 0
        var pixelHeight: Int = 0
        var renderedRect: CGRect = .zero
        var renderedScale: CGFloat = 0
        var isDirty: Bool = true

        init() {
            let l = CALayer()
            l.drawsAsynchronously = false
            l.contentsFormat = .RGBA8Uint
            l.anchorPoint = .zero
            l.actions = [
                "bounds": NSNull(),
                "position": NSNull(),
                "frame": NSNull(),
                "contents": NSNull(),
                "hidden": NSNull(),
            ]
            self.layer = l
        }

        func releaseSurface(returnToPool: Bool) {
            layer.contents = nil
            if returnToPool, let existing = surface, pixelWidth > 0, pixelHeight > 0 {
                AIChatTextView.returnPooledSurface(existing, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
            }
            surface = nil
            pixelWidth = 0
            pixelHeight = 0
            renderedRect = .zero
            isDirty = true
        }
    }

    /// Where the text begins.
    var start = NSPoint.zero {
        didSet {
            if start != oldValue {
                invalidateTextContainerOrigin()
                markAllTilesDirty()
            }
        }
    }

    /// Incremented whenever `replaceText` or incremental append mutates `textStorage`.
    var textMutationVersion: UInt64 = 0

    private var stripTiles: [Int: StripTile] = [:]
    private var clipObservers: [NSObjectProtocol] = []
    private var lastBoundsSize: NSSize = .zero
    private var isMutatingTextStorage = false
    private var isCountedAttached = false

    convenience init(layoutManager: NSLayoutManager) {
        self.init(frame: .zero)
        // Asking for the layout manager makes the view use TextKit 1, whose layout manager can be replaced.
        _ = self.layoutManager
        textContainer?.replaceLayoutManager(layoutManager)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.drawsAsynchronously = false
        layer?.contentsFormat = .RGBA8Uint
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        selectedTextAttributes = [.backgroundColor: AIChatColors.selection]
        linkTextAttributes = [
            .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: AIChatColors.underline, .cursor: NSCursor.pointingHand
        ]
    }

    deinit {
        MainActor.assumeIsolated {
            removeClipObservers()
            if isCountedAttached {
                isCountedAttached = false
                Self.attachedViewCount = max(0, Self.attachedViewCount - 1)
                if Self.attachedViewCount == 0 {
                    Self.purgeTileSurfacePool()
                }
            }
            releaseAllTiles(returnToPool: false)
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override var textContainerOrigin: NSPoint { start }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        markAllTilesDirty()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeClipObservers()
            if isCountedAttached {
                isCountedAttached = false
                Self.attachedViewCount = max(0, Self.attachedViewCount - 1)
            }
            releaseAllTiles(returnToPool: Self.attachedViewCount > 0)
            if Self.attachedViewCount == 0 {
                Self.purgeTileSurfacePool()
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if window != nil {
            installClipObservers()
            syncVisibilityAndDisplay()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            if !isCountedAttached {
                isCountedAttached = true
                Self.attachedViewCount += 1
            }
            installClipObservers()
            markAllTilesDirty()
        }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        syncVisibilityAndDisplay()
    }

    override func layout() {
        super.layout()
        syncVisibilityAndDisplay()
    }

    private func syncVisibilityAndDisplay() {
        let vis = visibleRect.intersection(bounds)
        if vis.width <= 0.5 || vis.height <= 0.5 {
            if !stripTiles.isEmpty {
                releaseAllTiles(returnToPool: true)
            }
        } else if bounds.width > 0.5 && bounds.height > 0.5 {
            needsDisplay = true
            layer?.setNeedsDisplay()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        if abs(old.width - newSize.width) > 0.5 {
            markAllTilesDirty()
        } else if abs(old.height - newSize.height) > 0.5 {
            markTilesDirty(fromY: min(old.height, newSize.height) - Self.tileHeight)
        }
        lastBoundsSize = newSize
    }

    func performTextStorageMutation(_ body: () -> Void) {
        let wasMutating = isMutatingTextStorage
        isMutatingTextStorage = true
        defer { isMutatingTextStorage = wasMutating }
        body()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        let hadSelection = selectedRanges.contains { $0.rangeValue.length > 0 }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
        let hasSelection = ranges.contains { $0.rangeValue.length > 0 }
        if !isMutatingTextStorage && (hadSelection || hasSelection) {
            markAllTilesDirty()
        }
    }

    func markAllTilesDirty() {
        for tile in stripTiles.values {
            tile.isDirty = true
        }
        needsDisplay = true
        layer?.setNeedsDisplay()
    }

    func markTilesDirty(fromCharacterIndex charIndex: Int) {
        guard let layoutManager, let textStorage, textStorage.length > 0 else {
            markAllTilesDirty()
            return
        }
        let clamped = min(max(0, charIndex), textStorage.length - 1)
        let glyph = layoutManager.glyphIndexForCharacter(at: clamped)
        if glyph < layoutManager.numberOfGlyphs {
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            if lineRect.height > 0 {
                markTilesDirty(fromY: start.y + lineRect.minY - 8)
                return
            }
        }
        markAllTilesDirty()
    }

    func markTilesDirty(fromY minY: CGFloat) {
        let bandStart = max(0, Int(floor(max(0, minY) / Self.tileHeight)))
        for (band, tile) in stripTiles where band >= bandStart {
            tile.isDirty = true
        }
        needsDisplay = true
        layer?.setNeedsDisplay()
    }

    private func releaseAllTiles(returnToPool: Bool = true) {
        for tile in stripTiles.values {
            tile.releaseSurface(returnToPool: returnToPool)
            tile.layer.removeFromSuperlayer()
        }
        stripTiles.removeAll()
    }

    private func installClipObservers() {
        removeClipObservers()
        var ancestor = superview
        while let current = ancestor {
            // A SwiftUI disclosure clips its content at zero height before it opens.
            // That clip can grow without scrolling or changing the text view itself.
            if current is NSClipView || current.clipsToBounds {
                current.postsFrameChangedNotifications = true
                current.postsBoundsChangedNotifications = true
                for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
                    clipObservers.append(NotificationCenter.default.addObserver(forName: name, object: current, queue: nil) { [weak self] _ in
                        MainActor.assumeIsolated { self?.syncVisibilityAndDisplay() }
                    })
                }
            }
            ancestor = current.superview
        }
    }

    private func removeClipObservers() {
        clipObservers.forEach(NotificationCenter.default.removeObserver)
        clipObservers.removeAll()
    }

    override func updateLayer() {
        guard let rootLayer = layer, let layoutManager, let textContainer else { return }
        let vis = visibleRect.intersection(bounds)
        guard bounds.width > 0.5, bounds.height > 0.5, vis.width > 0.5, vis.height > 0.5 else {
            if !stripTiles.isEmpty { releaseAllTiles() }
            return
        }

        let scale = max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        let bandH = Self.tileHeight
        let minBand = max(0, Int(floor((vis.minY - bandH * 0.5) / bandH)))
        let maxValidBand = max(0, Int(ceil(bounds.height / bandH)) - 1)
        let maxBand = min(maxValidBand, max(minBand, Int(floor((vis.maxY + bandH * 0.5) / bandH))))
        let neededRange = minBand...max(minBand, maxBand)

        let toRetire = stripTiles.keys.filter { !neededRange.contains($0) }
        for band in toRetire {
            if let tile = stripTiles.removeValue(forKey: band) {
                tile.releaseSurface(returnToPool: true)
                tile.layer.removeFromSuperlayer()
            }
        }

        let tileX: CGFloat
        let tileW: CGFloat
        if bounds.width <= 1024 {
            tileX = 0
            tileW = ceil(bounds.width)
        } else {
            let chunkW: CGFloat = 256
            tileX = max(0, floor(vis.minX / chunkW) * chunkW)
            let rightEdge = min(ceil(bounds.width), ceil((vis.maxX + chunkW) / chunkW) * chunkW)
            tileW = max(1, rightEdge - tileX)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for band in neededRange {
            let y = CGFloat(band) * bandH
            let h = min(bandH, max(1, ceil(bounds.height) - y))
            let rect = CGRect(x: tileX, y: y, width: tileW, height: h)
            let tile = stripTiles[band] ?? dequeueTile(into: rootLayer)
            stripTiles[band] = tile
            tile.layer.isHidden = false
            tile.layer.frame = rect
            tile.layer.contentsScale = scale

            if tile.isDirty || tile.renderedRect != rect || tile.renderedScale != scale {
                render(tile: tile, rect: rect, scale: scale, layoutManager: layoutManager, textContainer: textContainer)
            }
        }
        CATransaction.commit()
    }

    private func dequeueTile(into rootLayer: CALayer) -> StripTile {
        let tile = StripTile()
        rootLayer.addSublayer(tile.layer)
        return tile
    }

    private func ensureSurface(for tile: StripTile, pixelWidth: Int, pixelHeight: Int) -> IOSurfaceRef? {
        if let existing = tile.surface,
           tile.pixelWidth == pixelWidth,
           tile.pixelHeight == pixelHeight,
           !IOSurfaceIsInUse(existing) {
            return existing
        }
        tile.releaseSurface(returnToPool: true)
        guard let acquired = Self.acquirePooledSurface(pixelWidth: pixelWidth, pixelHeight: pixelHeight) else { return nil }
        tile.surface = acquired
        tile.pixelWidth = pixelWidth
        tile.pixelHeight = pixelHeight
        return acquired
    }

    private func render(
        tile: StripTile,
        rect: CGRect,
        scale: CGFloat,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) {
        let pxW = max(1, Int(ceil(rect.width * scale)))
        let pxH = max(1, Int(ceil(rect.height * scale)))
        guard let surface = ensureSurface(for: tile, pixelWidth: pxW, pixelHeight: pxH) else { return }

        guard IOSurfaceLock(surface, [], nil) == kIOReturnSuccess else { return }
        defer { IOSurfaceUnlock(surface, [], nil) }

        let baseAddress = IOSurfaceGetBaseAddress(surface)
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        memset(baseAddress, 0, bytesPerRow * pxH)

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: Self.displayP3Space,
            bitmapInfo: bitmapInfo
        ) else { return }

        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)

        let containerRect = NSRect(
            x: rect.minX - start.x,
            y: rect.minY - start.y,
            width: rect.width,
            height: rect.height
        )
        let drawOrigin = NSPoint(x: start.x - rect.minX, y: start.y - rect.minY)
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let nsContext = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            defer { NSGraphicsContext.restoreGraphicsState() }

            if glyphRange.length > 0 {
                // Draw selection highlight rectangles if any range is selected.
                let selected = self.selectedRanges
                if !selected.isEmpty {
                    let selColor = (self.selectedTextAttributes[.backgroundColor] as? NSColor) ?? AIChatColors.selection
                    selColor.setFill()
                    for val in selected {
                        let charSel = val.rangeValue
                        guard charSel.length > 0 else { continue }
                        let glyphSel = layoutManager.glyphRange(forCharacterRange: charSel, actualCharacterRange: nil)
                        let visibleSel = NSIntersectionRange(glyphRange, glyphSel)
                        guard visibleSel.length > 0 else { continue }
                        layoutManager.enumerateEnclosingRects(
                            forGlyphRange: visibleSel,
                            withinSelectedGlyphRange: glyphSel,
                            in: textContainer
                        ) { selRect, _ in
                            NSRect(
                                x: selRect.minX + drawOrigin.x,
                                y: selRect.minY + drawOrigin.y,
                                width: selRect.width,
                                height: selRect.height
                            ).fill()
                        }
                    }
                }
                layoutManager.drawBackground(forGlyphRange: glyphRange, at: drawOrigin)
                layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: drawOrigin)
            }
        }

        tile.layer.contents = nil
        tile.layer.contents = surface
        tile.renderedRect = rect
        tile.renderedScale = scale
        tile.isDirty = false
    }

    /// Replaces the text from `start` on, touching as little of what is already laid out as it can.
    /// Returns the UTF-16 location where the edit began, or `nil` if text was unchanged.
    @discardableResult
    func replaceText(from start: Int, with text: NSAttributedString, invalidateSize: Bool = true) -> Int? {
        guard let textStorage else { return nil }
        let common = Self.commonPrefix(of: textStorage, from: start, and: text)
        let editStart = start + common
        let range = NSRange(location: editStart, length: textStorage.length - editStart)
        guard range.length > 0 || common < text.length else { return nil }
        performTextStorageMutation {
            textStorage.beginEditing()
            textStorage.replaceCharacters(in: range, with: text.attributedSubstring(from: NSRange(location: common, length: text.length - common)))
            textStorage.endEditing()
        }
        textMutationVersion &+= 1
        markTilesDirty(fromCharacterIndex: max(0, editStart - 1))
        if invalidateSize {
            invalidateIntrinsicContentSize()
        }
        return editStart
    }

    private static func commonPrefix(of old: NSAttributedString, from start: Int, and new: NSAttributedString) -> Int {
        let length = min(old.length - start, new.length)
        let (oldText, newText) = (old.string as NSString, new.string as NSString)
        var position = 0
        while position < length {
            var (oldRange, newRange) = (NSRange(), NSRange())
            let oldAttributes = old.attributes(at: start + position, effectiveRange: &oldRange)
            let newAttributes = new.attributes(at: position, effectiveRange: &newRange)
            guard (oldAttributes as NSDictionary).isEqual(to: newAttributes) else { break }
            let end = min(length, NSMaxRange(oldRange) - start, NSMaxRange(newRange))
            while position < end, oldText.character(at: start + position) == newText.character(at: position) { position += 1 }
            if position < end { break }
        }
        guard position > 0, position < newText.length else { return max(0, position) }
        // Not in the middle of an emoji.
        return newText.rangeOfComposedCharacterSequence(at: position).location
    }

    // MARK: - Pointer

    private func isOverText(_ location: NSPoint) -> Bool {
        guard let layoutManager, let textContainer, layoutManager.numberOfGlyphs > 0 else { return false }
        let point = NSPoint(x: location.x - start.x, y: location.y - start.y)
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        return layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            .insetBy(dx: -10, dy: -3)
            .contains(point)
    }

    override func mouseDown(with event: NSEvent) {
        if isOverText(convert(event.locationInWindow, from: nil)) {
            super.mouseDown(with: event)
        } else {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            (window as? AIChatPanel)?.press(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        if isOverText(convert(event.locationInWindow, from: nil)) {
            super.mouseMoved(with: event)
        } else {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOverText(convert(event.locationInWindow, from: nil)) {
            super.cursorUpdate(with: event)
        } else {
            NSCursor.arrow.set()
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Keyboard

    /// Typing goes to the message field, wherever the selection is.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control])
        if modifiers.isEmpty, let typed = event.characters?.unicodeScalars.first, typed.value >= 32, typed.value < 0xF700, typed.value != 127,
           let panel = window as? AIChatPanel {
            panel.typeIntoField(event)
        } else {
            super.keyDown(with: event)
        }
    }
}
