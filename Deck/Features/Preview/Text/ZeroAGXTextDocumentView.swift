// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import IOSurface
import QuartzCore

/// Non-responsive scroll view so AppKit never attaches a concurrent VBL display link
/// that can outlive a dismissed preview panel.
final class ZeroAGXTextScrollView: NSScrollView {
    override class var isCompatibleWithResponsiveScrolling: Bool { false }
}

/// Pure-AppKit CPU-IOSurface tiled text preview view backed by headless TextKit 2.
///
/// Rendering into bounded 128 pt CPU-locked BGRA8 `IOSurface` strip tiles via `wantsUpdateLayer`
/// completely avoids `NSView.draw(_:)` and `_NSTextViewportElementView.drawRect:`, eliminating the
/// macOS 27 QuartzCore Whippet `+84 MB` AGX Metal promotion on giant unwrapped paragraphs while
/// preserving full TextKit 2 typography, syntax/regex highlighting, selection, links, and Cmd+C/A.
final class ZeroAGXTextDocumentView: NSView {
    private static let tileHeight: CGFloat = 128
    private static let maxEagerLayoutLength = 48_000
    private static let maxDocumentHeight: CGFloat = 200_000
    private static let bgraPixelFormat: UInt32 = 0x42475241 // 'BGRA'
    private static let displayP3Space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private final class StripTile {
        let layer: CALayer
        var surface: IOSurfaceRef?
        var pixelWidth: Int = 0
        var pixelHeight: Int = 0
        var renderedRect: CGRect = .zero
        var renderedScale: CGFloat = 0
        var renderedVersion: UInt64 = .max

        init() {
            let tileLayer = CALayer()
            tileLayer.drawsAsynchronously = false
            tileLayer.contentsFormat = .RGBA8Uint
            tileLayer.anchorPoint = .zero
            tileLayer.actions = [
                "bounds": NSNull(),
                "position": NSNull(),
                "frame": NSNull(),
                "contents": NSNull(),
                "hidden": NSNull(),
                "opacity": NSNull(),
            ]
            self.layer = tileLayer
        }

        func releaseSurface() {
            layer.contents = nil
            surface = nil
            pixelWidth = 0
            pixelHeight = 0
            renderedVersion = .max
            renderedRect = .zero
        }
    }

    let textContentStorage = NSTextContentStorage()
    let textLayoutManager = NSTextLayoutManager()
    let textContainer = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))

    var wrapsLines: Bool = true {
        didSet {
            if wrapsLines != oldValue {
                markContentDirty(needsRelayout: true)
            }
        }
    }

    var textInset: NSSize = NSSize(width: 12, height: 10) {
        didSet {
            if textInset != oldValue {
                markContentDirty(needsRelayout: true)
            }
        }
    }

    /// Invoked whenever the visible character range changes (used by `CodeTextView` for lazy coloring).
    var onVisibleCharacterRangeChange: ((NSRange) -> Void)?
    /// Invoked before writing a selection to the pasteboard so syntax attributes can be materialized.
    var willCopySelection: ((NSRange) -> NSAttributedString?)?

    private var tiles: [Int: StripTile] = [:]
    private var spareTiles: [StripTile] = []
    private var renderVersion: UInt64 = 0
    private var appearanceGeneration: UInt64 = 0
    private var selectedUTF16Range: NSRange = NSRange(location: NSNotFound, length: 0)
    private var dragAnchorIndex: Int?
    private var highlightRanges: [NSRange] = []
    private var highlightColor: NSColor?
    private var lastViewportWidth: CGFloat = 0
    private var lastVisibleCharRange: NSRange = NSRange(location: NSNotFound, length: 0)
    private var isUpdatingGeometry = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.drawsAsynchronously = false
        layer?.contentsFormat = .RGBA8Uint

        textContainer.lineFragmentPadding = 0
        textLayoutManager.textContainer = textContainer
        textContentStorage.addTextLayoutManager(textLayoutManager)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appearanceGeneration &+= 1
        renderVersion &+= 1
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            releaseTiles()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        MainActor.assumeIsolated {
            releaseTiles()
        }
    }

    // MARK: - Content Updates

    func setAttributedText(_ attributed: NSAttributedString) {
        selectedUTF16Range = NSRange(location: NSNotFound, length: 0)
        highlightRanges = []
        highlightColor = nil
        lastVisibleCharRange = NSRange(location: NSNotFound, length: 0)
        textContentStorage.performEditingTransaction {
            textContentStorage.textStorage?.setAttributedString(attributed)
        }
        markContentDirty(needsRelayout: true)
    }

    func setBackgroundHighlights(_ ranges: [NSRange], color: NSColor) {
        highlightRanges = ranges
        highlightColor = color
        let docRange = textLayoutManager.documentRange
        textLayoutManager.removeRenderingAttribute(.backgroundColor, for: docRange)
        if let storage = textContentStorage.textStorage {
            let total = storage.length
            let startLoc = docRange.location
            for range in ranges where range.location >= 0 && NSMaxRange(range) <= total && range.length > 0 {
                guard let start = textContentStorage.location(startLoc, offsetBy: range.location),
                      let end = textContentStorage.location(start, offsetBy: range.length),
                      let textRange = NSTextRange(location: start, end: end) else { continue }
                textLayoutManager.addRenderingAttribute(.backgroundColor, value: color, for: textRange)
            }
        }
        renderVersion &+= 1
        needsDisplay = true
    }

    func clearForegroundRenderingAttributes() {
        textLayoutManager.removeRenderingAttribute(.foregroundColor, for: textLayoutManager.documentRange)
        renderVersion &+= 1
        needsDisplay = true
    }

    func applyForegroundColor(_ color: NSColor, forUTF16Range range: NSRange) {
        guard let storage = textContentStorage.textStorage,
              range.location >= 0, range.length > 0, NSMaxRange(range) <= storage.length else { return }
        let startLoc = textContentStorage.documentRange.location
        guard let start = textContentStorage.location(startLoc, offsetBy: range.location),
              let end = textContentStorage.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end) else { return }
        textLayoutManager.addRenderingAttribute(.foregroundColor, value: color, for: textRange)
    }

    func markTilesDirty() {
        renderVersion &+= 1
        needsDisplay = true
    }

    func scrollToBeginning() {
        scroll(NSPoint.zero)
        enclosingScrollView?.reflectScrolledClipView(enclosingScrollView!.contentView)
        needsDisplay = true
    }

    func scrollToUTF16Range(_ range: NSRange) {
        guard let storage = textContentStorage.textStorage,
              range.location >= 0, range.location < storage.length else { return }
        let docStart = textContentStorage.documentRange.location
        guard let loc = textContentStorage.location(docStart, offsetBy: range.location) else { return }
        textLayoutManager.ensureLayout(for: NSTextRange(location: loc))
        if let fragment = textLayoutManager.textLayoutFragment(for: loc) {
            let target = CGRect(
                x: textInset.width + fragment.layoutFragmentFrame.minX,
                y: textInset.height + fragment.layoutFragmentFrame.minY,
                width: max(1, fragment.layoutFragmentFrame.width),
                height: max(20, min(120, fragment.layoutFragmentFrame.height))
            )
            scrollToVisible(target)
            needsDisplay = true
        }
    }

    func releaseTiles() {
        for tile in tiles.values {
            tile.releaseSurface()
            tile.layer.removeFromSuperlayer()
        }
        tiles.removeAll()
        for tile in spareTiles {
            tile.releaseSurface()
            tile.layer.removeFromSuperlayer()
        }
        spareTiles.removeAll()
    }

    func markContentDirty(needsRelayout: Bool) {
        renderVersion &+= 1
        if needsRelayout {
            updateDocumentGeometry()
        }
        needsDisplay = true
    }

    // MARK: - Geometry & Viewport Layout

    func viewportDidChange() {
        guard !isUpdatingGeometry else { return }
        let clipWidth = enclosingScrollView?.contentView.bounds.width ?? bounds.width
        if wrapsLines, abs(clipWidth - lastViewportWidth) > 0.5, clipWidth > textInset.width * 2 + 1 {
            updateDocumentGeometry()
        }
        notifyVisibleCharacterRangeIfNeeded()
        needsDisplay = true
    }

    func updateDocumentGeometry() {
        guard !isUpdatingGeometry else { return }
        guard let scrollView = enclosingScrollView else { return }
        let viewport = scrollView.contentView.bounds.size
        guard viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > max(textInset.width * 2, 1),
              viewport.height > 0 else { return }

        isUpdatingGeometry = true
        defer { isUpdatingGeometry = false }

        lastViewportWidth = viewport.width
        let containerWidth: CGFloat = wrapsLines
            ? max(1, viewport.width - textInset.width * 2)
            : 100_000
        if abs(textContainer.size.width - containerWidth) > 0.5 || textContainer.size.height < 1_000_000 {
            textContainer.size = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        }

        let textLength = textContentStorage.textStorage?.length ?? 0
        if textLength <= Self.maxEagerLayoutLength {
            textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
        } else {
            let prefixEnd = min(textLength, Self.maxEagerLayoutLength)
            if let endLoc = textContentStorage.location(textContentStorage.documentRange.location, offsetBy: prefixEnd),
               let prefixRange = NSTextRange(location: textContentStorage.documentRange.location, end: endLoc) {
                textLayoutManager.ensureLayout(for: prefixRange)
            }
        }

        let used = textLayoutManager.usageBoundsForTextContainer
        let insets = scrollView.contentInsets
        let minHeight = max(1, viewport.height - insets.top - insets.bottom)
        let computedHeight: CGFloat
        if textLength <= Self.maxEagerLayoutLength {
            computedHeight = max(minHeight, ceil(used.maxY + textInset.height * 2))
        } else {
            let estimated = max(used.maxY + textInset.height * 2, minHeight)
            computedHeight = min(Self.maxDocumentHeight, ceil(estimated))
        }
        let computedWidth: CGFloat = wrapsLines
            ? viewport.width
            : max(viewport.width, ceil(used.maxX + textInset.width * 2))

        let newSize = NSSize(width: computedWidth, height: computedHeight)
        if abs(frame.width - newSize.width) > 0.5 || abs(frame.height - newSize.height) > 0.5 {
            setFrameSize(newSize)
        }
        notifyVisibleCharacterRangeIfNeeded()
    }

    func visibleUTF16CharacterRange() -> NSRange? {
        guard let storage = textContentStorage.textStorage, storage.length > 0 else { return nil }
        let vis = visibleRect
        guard vis.height > 0 else { return nil }
        let minY = max(0, vis.minY - textInset.height)
        let maxY = max(minY + 1, vis.maxY - textInset.height)
        var firstLoc: Int?
        var lastEnd: Int = 0
        let docStart = textContentStorage.documentRange.location
        let startPoint = CGPoint(x: 0, y: minY)
        textLayoutManager.ensureLayout(for: CGRect(x: 0, y: minY, width: max(1, textContainer.size.width), height: maxY - minY))
        let anchor = textLayoutManager.textLayoutFragment(for: startPoint)?.rangeInElement.location ?? docStart
        textLayoutManager.enumerateTextLayoutFragments(from: anchor, options: [.ensuresLayout]) { fragment in
            let f = fragment.layoutFragmentFrame
            if f.minY > maxY { return false }
            if f.maxY >= minY {
                let startOff = self.textContentStorage.offset(from: docStart, to: fragment.rangeInElement.location)
                let endOff = self.textContentStorage.offset(from: docStart, to: fragment.rangeInElement.endLocation)
                if firstLoc == nil { firstLoc = max(0, startOff) }
                lastEnd = max(lastEnd, min(storage.length, endOff))
            }
            return true
        }
        guard let start = firstLoc, lastEnd >= start else { return nil }
        return NSRange(location: start, length: lastEnd - start)
    }

    private func notifyVisibleCharacterRangeIfNeeded() {
        guard let onVisibleCharacterRangeChange else { return }
        guard let range = visibleUTF16CharacterRange() else { return }
        if !NSEqualRanges(range, lastVisibleCharRange) {
            lastVisibleCharRange = range
            onVisibleCharacterRangeChange(range)
        }
    }

    // MARK: - Zero-AGX Tiled CPU IOSurface Update

    override func updateLayer() {
        guard let rootLayer = layer else { return }
        let vis = visibleRect
        guard vis.width > 0.5, vis.height > 0.5, bounds.height > 0.5 else {
            releaseTiles()
            return
        }

        let scale = max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        let bandH = Self.tileHeight
        let minBand = max(0, Int(floor((vis.minY - bandH * 0.5) / bandH)))
        let maxBand = max(minBand, Int(floor((vis.maxY + bandH * 0.5) / bandH)))
        let maxValidBand = max(0, Int(ceil(bounds.height / bandH)) - 1)
        let clampedMax = min(maxBand, maxValidBand)
        let neededRange = minBand...max(minBand, clampedMax)

        // Retire tiles outside the visible viewport window.
        let toRetire = tiles.keys.filter { !neededRange.contains($0) }
        for idx in toRetire {
            if let tile = tiles.removeValue(forKey: idx) {
                tile.layer.isHidden = true
                if spareTiles.count < 2 {
                    spareTiles.append(tile)
                } else {
                    tile.releaseSurface()
                    tile.layer.removeFromSuperlayer()
                }
            }
        }

        let tileX: CGFloat
        let tileW: CGFloat
        if wrapsLines {
            tileX = 0
            tileW = ceil(bounds.width)
        } else {
            let chunkW: CGFloat = 128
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
            let tile = tiles[band] ?? dequeueTile(into: rootLayer)
            tiles[band] = tile
            tile.layer.isHidden = false
            tile.layer.frame = rect
            tile.layer.contentsScale = scale

            if tile.renderedVersion != renderVersion || tile.renderedRect != rect || tile.renderedScale != scale {
                render(tile: tile, rect: rect, scale: scale)
            }
        }
        CATransaction.commit()
    }

    private func dequeueTile(into rootLayer: CALayer) -> StripTile {
        if let reused = spareTiles.popLast() {
            if reused.layer.superlayer == nil {
                rootLayer.addSublayer(reused.layer)
            }
            return reused
        }
        let tile = StripTile()
        rootLayer.addSublayer(tile.layer)
        return tile
    }

    private func ensureSurface(for tile: StripTile, pixelWidth: Int, pixelHeight: Int) -> IOSurfaceRef? {
        if let existing = tile.surface, tile.pixelWidth == pixelWidth, tile.pixelHeight == pixelHeight {
            return existing
        }
        tile.releaseSurface()
        let bytesPerRow = ((pixelWidth * 4) + 63) & ~63
        let props: [CFString: Any] = [
            kIOSurfaceWidth: pixelWidth,
            kIOSurfaceHeight: pixelHeight,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfaceBytesPerRow: bytesPerRow,
            kIOSurfaceAllocSize: bytesPerRow * pixelHeight,
            kIOSurfacePixelFormat: Self.bgraPixelFormat,
        ]
        guard let created = IOSurfaceCreate(props as CFDictionary) else { return nil }
        IOSurfaceSetValue(created, kIOSurfaceColorSpace, CGColorSpace.displayP3)
        tile.surface = created
        tile.pixelWidth = pixelWidth
        tile.pixelHeight = pixelHeight
        return created
    }

    private func render(tile: StripTile, rect: CGRect, scale: CGFloat) {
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

        // Flip CGContext so y=0 is top of tile and coordinates are in points.
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let nsContext = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            defer { NSGraphicsContext.restoreGraphicsState() }

            self.drawTextBand(in: ctx, bandRect: rect)
        }

        tile.layer.contents = nil
        tile.layer.contents = surface
        tile.renderedRect = rect
        tile.renderedScale = scale
        tile.renderedVersion = renderVersion
    }

    private func drawTextBand(in ctx: CGContext, bandRect: CGRect) {
        let contentMinY = max(0, bandRect.minY - textInset.height)
        let contentMaxY = max(contentMinY, bandRect.maxY - textInset.height)
        guard contentMaxY >= 0 else { return }

        textLayoutManager.ensureLayout(for: CGRect(
            x: 0,
            y: contentMinY,
            width: max(1, textContainer.size.width),
            height: max(1, contentMaxY - contentMinY)
        ))

        let docStart = textContentStorage.documentRange.location
        let anchor = textLayoutManager.textLayoutFragment(for: CGPoint(x: 0, y: contentMinY))?.rangeInElement.location ?? docStart

        textLayoutManager.enumerateTextLayoutFragments(from: anchor, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > contentMaxY + 2 {
                return false
            }
            if frame.maxY < contentMinY - 2 {
                return true
            }

            let drawOriginX = self.textInset.width + frame.minX - bandRect.minX
            let drawOriginY = self.textInset.height + frame.minY - bandRect.minY

            // Draw selection background rects intersecting this fragment.
            if self.selectedUTF16Range.location != NSNotFound && self.selectedUTF16Range.length > 0 {
                self.drawSelection(for: fragment, docStart: docStart, originX: drawOriginX, originY: drawOriginY, in: ctx)
            }

            if frame.height <= 1024 {
                fragment.draw(at: CGPoint(x: drawOriginX, y: drawOriginY), in: ctx)
            } else {
                // Giant unwrapped paragraph (e.g. 20k chars without newlines): render ONLY the
                // ~8 line fragments intersecting this 128 pt tile on CPU.
                self.drawLargeFragmentLines(
                    fragment,
                    docStart: docStart,
                    originX: drawOriginX,
                    originY: drawOriginY,
                    localMinY: contentMinY - frame.minY,
                    localMaxY: contentMaxY - frame.minY,
                    in: ctx
                )
            }
            return true
        }
    }

    private func drawLargeFragmentLines(
        _ fragment: NSTextLayoutFragment,
        docStart: NSTextLocation,
        originX: CGFloat,
        originY: CGFloat,
        localMinY: CGFloat,
        localMaxY: CGFloat,
        in ctx: CGContext
    ) {
        let fragStartUTF16 = textContentStorage.offset(from: docStart, to: fragment.rangeInElement.location)
        let hasHighlights = !highlightRanges.isEmpty && highlightColor != nil

        for line in fragment.textLineFragments {
            let bounds = line.typographicBounds
            if bounds.minY > localMaxY + 2 { break }
            if bounds.maxY < localMinY - 2 { continue }

            if hasHighlights, let hlColor = highlightColor {
                let lineStart = fragStartUTF16 + line.characterRange.location
                let lineEnd = lineStart + line.characterRange.length
                ctx.saveGState()
                ctx.setFillColor(hlColor.cgColor)
                for range in highlightRanges {
                    let lo = max(lineStart, range.location)
                    let hi = min(lineEnd, NSMaxRange(range))
                    guard hi > lo else { continue }
                    let x0 = line.locationForCharacter(at: lo - fragStartUTF16).x
                    let x1 = line.locationForCharacter(at: hi - fragStartUTF16).x
                    let rect = CGRect(
                        x: originX + min(x0, x1),
                        y: originY + bounds.minY,
                        width: max(2, abs(x1 - x0)),
                        height: bounds.height
                    )
                    ctx.fill(rect)
                }
                ctx.restoreGState()
            }

            line.draw(at: CGPoint(x: originX + bounds.minX, y: originY + bounds.minY), in: ctx)
        }
    }

    private func drawSelection(
        for fragment: NSTextLayoutFragment,
        docStart: NSTextLocation,
        originX: CGFloat,
        originY: CGFloat,
        in ctx: CGContext
    ) {
        let fragStart = textContentStorage.offset(from: docStart, to: fragment.rangeInElement.location)
        let fragEnd = textContentStorage.offset(from: docStart, to: fragment.rangeInElement.endLocation)
        let selStart = max(fragStart, selectedUTF16Range.location)
        let selEnd = min(fragEnd, NSMaxRange(selectedUTF16Range))
        guard selEnd > selStart else { return }

        ctx.saveGState()
        ctx.setFillColor(NSColor.selectedTextBackgroundColor.cgColor)
        for line in fragment.textLineFragments {
            let lineStart = fragStart + line.characterRange.location
            let lineEnd = lineStart + line.characterRange.length
            let lo = max(selStart, lineStart)
            let hi = min(selEnd, lineEnd)
            guard hi > lo else { continue }
            let x0 = line.locationForCharacter(at: lo - fragStart).x
            let x1 = line.locationForCharacter(at: hi - fragStart).x
            let bounds = line.typographicBounds
            ctx.fill(CGRect(
                x: originX + min(x0, x1),
                y: originY + bounds.minY,
                width: max(2, abs(x1 - x0)),
                height: bounds.height
            ))
        }
        ctx.restoreGState()
    }

    // MARK: - Selection, Links & Copy

    private func characterIndex(at viewPoint: NSPoint) -> Int? {
        guard let storage = textContentStorage.textStorage, storage.length > 0 else { return nil }
        let pt = CGPoint(x: max(0, viewPoint.x - textInset.width), y: max(0, viewPoint.y - textInset.height))
        guard let fragment = textLayoutManager.textLayoutFragment(for: pt) else { return nil }
        let localX = pt.x - fragment.layoutFragmentFrame.minX
        let localY = pt.y - fragment.layoutFragmentFrame.minY
        let docStart = textContentStorage.documentRange.location
        let fragStart = textContentStorage.offset(from: docStart, to: fragment.rangeInElement.location)

        for line in fragment.textLineFragments {
            let b = line.typographicBounds
            if localY >= b.minY - 2 && localY <= b.maxY + 2 {
                let idxInFrag = line.characterIndex(for: CGPoint(x: max(0, localX - b.minX), y: b.height * 0.5))
                return min(storage.length, max(0, fragStart + idxInFrag))
            }
        }
        return min(storage.length, max(0, fragStart))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let idx = characterIndex(at: point) else {
            selectedUTF16Range = NSRange(location: NSNotFound, length: 0)
            markTilesDirty()
            return
        }

        if event.clickCount == 1,
           let storage = textContentStorage.textStorage,
           idx < storage.length,
           let rawLink = storage.attribute(.link, at: idx, effectiveRange: nil) {
            if let url = rawLink as? URL {
                NSWorkspace.shared.open(url)
                return
            } else if let str = rawLink as? String, let url = URL(string: str) {
                NSWorkspace.shared.open(url)
                return
            }
        }

        if event.clickCount >= 2, let storage = textContentStorage.textStorage, storage.length > 0 {
            let nsStr = storage.string as NSString
            let clamped = min(idx, max(0, storage.length - 1))
            if event.clickCount == 2 {
                selectedUTF16Range = nsStr.rangeOfComposedCharacterSequence(at: clamped)
                let start = nsStr.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: NSRange(location: 0, length: clamped))
                let wordStart = start.location == NSNotFound ? 0 : NSMaxRange(start)
                let end = nsStr.rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: NSRange(location: clamped, length: storage.length - clamped))
                let wordEnd = end.location == NSNotFound ? storage.length : end.location
                selectedUTF16Range = NSRange(location: wordStart, length: max(0, wordEnd - wordStart))
            } else {
                selectedUTF16Range = nsStr.paragraphRange(for: NSRange(location: clamped, length: 0))
            }
            dragAnchorIndex = nil
            markTilesDirty()
            return
        }

        dragAnchorIndex = idx
        selectedUTF16Range = NSRange(location: idx, length: 0)
        markTilesDirty()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor = dragAnchorIndex else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let idx = characterIndex(at: point) else { return }
        let lo = min(anchor, idx)
        let hi = max(anchor, idx)
        let next = NSRange(location: lo, length: hi - lo)
        if !NSEqualRanges(next, selectedUTF16Range) {
            selectedUTF16Range = next
            markTilesDirty()
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragAnchorIndex = nil
    }

    override func selectAll(_ sender: Any?) {
        guard let len = textContentStorage.textStorage?.length, len > 0 else { return }
        selectedUTF16Range = NSRange(location: 0, length: len)
        markTilesDirty()
    }

    @objc func copy(_ sender: Any?) {
        guard let storage = textContentStorage.textStorage,
              selectedUTF16Range.location != NSNotFound,
              selectedUTF16Range.length > 0,
              NSMaxRange(selectedUTF16Range) <= storage.length else { return }
        let attributed = willCopySelection?(selectedUTF16Range) ?? storage.attributedSubstring(from: selectedUTF16Range)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(attributed.string, forType: .string)
        if let rtf = try? attributed.data(
            from: NSRange(location: 0, length: attributed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ) {
            pb.setData(rtf, forType: .rtf)
        }
    }
}
