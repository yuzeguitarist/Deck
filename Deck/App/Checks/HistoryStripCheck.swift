// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// History strip check for isolated debug runs (DECK_MEMOPT_SCENARIO=history-strip).
// Fails when a card keeps the state of another item, when a card's view does not move with its item, or
// when the strip traps while its edges spring back past the last card. Its window is never shown.

import AppKit
import ImageIO
import IOSurface
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum HistoryStripCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let cardSize: CGFloat = 200
    /// The state each item's card had when it was last drawn. A card that did not change is not drawn
    /// again, so it keeps its entry.
    fileprivate static var seen: [Int: UUID] = [:]

    static func run() async throws {
        // Each problem is printed when it is found, so that a trap later on still leaves them behind.
        var problems: [String] = [] {
            didSet {
                guard let problem = problems.last else { return }
                print("HISTORY_STRIP_PROBLEM \(problem)")
                fflush(stdout)
            }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 300), styleMask: .borderless, backing: .buffered, defer: false
        )
        let strip = HistoryStripView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        window.contentView = strip

        try await show([1, 2, 3], in: strip)
        let first = seen
        let before = cells(strip)
        guard before.count == 3 else {
            throw Failure(description: "three items have \(before.count) views")
        }

        // A clip comes in at the front, as a capture does while the panel is open.
        try await show([0, 1, 2, 3], in: strip)
        for id in 1...3 where seen[id] != first[id] {
            problems.append("item \(id) lost its state when a clip came in before it")
        }
        if let token = seen[0], first.values.contains(token) {
            problems.append("the new item took the state of another")
        }
        let after = cells(strip)
        for (x, view) in before where after[x + cardSize + Const.cardSpace] !== view {
            problems.append("the view at \(x) did not move with its item")
        }

        // Other items take the places, as a search does.
        let earlier = Set(seen.values)
        try await show([4, 5, 6], in: strip)
        for id in 4...6 where seen[id].map(earlier.contains) != false {
            problems.append("item \(id) took the state of an item that was there before")
        }

        // The edges spring back past the only card, also while it folds away. The clip view goes past the
        // content only while it springs back; a wider document lets it go there for the check.
        for (x, collapsing) in [(232.0, Set<Int>()), (300.0, []), (447.0, []), (16.0, [0])] {
            strip.update(configuration([7], collapsing: collapsing), transaction: Transaction())
            strip.layoutSubtreeIfNeeded()
            strip.scrollView.documentView?.setFrameSize(NSSize(width: 5000, height: 300))
            strip.scrollView.contentView.setBoundsOrigin(NSPoint(x: x, y: 0))
            if strip.scrollView.contentView.bounds.minX != x {
                problems.append("the strip could not be moved to \(x) to check its edges")
            }
            strip.scrollView.contentView.setBoundsOrigin(.zero)
            strip.needsLayout = true
            strip.layoutSubtreeIfNeeded()
        }

        // Vertical trackpad / Magic Mouse gestures rely on a local `.scrollWheel` event monitor to route
        // every event of the gesture horizontally; responsive scrolling would bypass the monitor after `.began`.
        if type(of: strip.scrollView).isCompatibleWithResponsiveScrolling {
            problems.append("the strip scroll view enables responsive scrolling, which bypasses vertical wheel routing")
        }
        try await checkVerticalWheelRouting(in: strip, window: window, problems: &problems)
        try await checkRealIOSurfaceOwnershipAndTextFlush(window: window, problems: &problems)

        if !problems.isEmpty { throw Failure(description: problems.joined(separator: "\n")) }
        print("HISTORY_STRIP_OK")
    }

    /// Exercises real `HorizontalHistoryCardView` + `CardSurfacePool` + `CardImageSurfaceNSView`
    /// + `CardTextSurfacePool` with actual BGRA8 `IOSurface` pixel-byte verification.
    private static func checkRealIOSurfaceOwnershipAndTextFlush(
        window: NSWindow,
        problems: inout [String]
    ) async throws {
        CardSurfacePool.shared.reopen()
        CardTextSurfacePool.shared.reopen()
        ClipItemThumbnailDecodeGate.shared.reopenPanel()

        let colors: [(r: UInt8, g: UInt8, b: UInt8)] = (0..<12).map { idx in
            let r = UInt8((idx * 53 + 30) % 230 + 15)
            let g = UInt8((idx * 97 + 70) % 230 + 15)
            let b = UInt8((idx * 151 + 110) % 230 + 15)
            return (r, g, b)
        }

        func makeSolidPNG(r: UInt8, g: UInt8, b: UInt8) -> Data {
            let w = 64, h = 64
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: cs, bitmapInfo: bitmapInfo
            ) else { return Data() }
            ctx.setFillColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            guard let img = ctx.makeImage() else { return Data() }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                return Data()
            }
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
            return data as Data
        }

        func readCenterRGB(_ surface: IOSurfaceRef, contentW: Int, contentH: Int) -> (r: UInt8, g: UInt8, b: UInt8)? {
            guard IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { return nil }
            defer { IOSurfaceUnlock(surface, .readOnly, nil) }
            let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
            let bpr = IOSurfaceGetBytesPerRow(surface)
            let cx = max(0, min(contentW - 1, contentW / 2))
            let cy = max(0, min(contentH - 1, contentH / 2))
            let off = cy * bpr + cx * 4
            // BGRA8 little-endian
            return (r: base[off + 2], g: base[off + 1], b: base[off])
        }

        let items: [ClipboardItem] = colors.enumerated().map { idx, c in
            let png = makeSolidPNG(r: c.r, g: c.g, b: c.b)
            return ClipboardItem(
                pasteboardType: .png,
                data: png,
                previewData: png,
                timestamp: Int64(Date().timeIntervalSince1970) - Int64(idx * 60),
                appPath: "",
                appName: "TestApp",
                searchText: "",
                contentLength: png.count,
                tagId: -1,
                id: Int64(idx + 1)
            )
        }

        // 1) Mount 12 simultaneously visible image cards (exceeds warm idle cap) and verify every
        // card's live IOSurface pixels strictly match its own RGB color with zero cross-card aliasing.
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 3200, height: 320))
        window.contentView = host
        var cards: [HorizontalHistoryCardView] = []
        for (idx, item) in items.enumerated() {
            let card = HorizontalHistoryCardView(frame: NSRect(x: CGFloat(idx) * 260, y: 0, width: 260, height: 260))
            host.addSubview(card)
            card.configure(
                item: item, cardSize: 240, trailingSpacing: 12,
                isSelected: false, quickPasteNumber: nil, queuePosition: nil, selectionNumber: nil,
                isBlurred: false, isFading: false, isWidthCollapsing: false, isPreviewActive: false,
                dwellGeneration: 1, backingScale: 2.0,
                onTap: { _ in }, onTogglePreview: { _ in }, onDelete: { _ in }
            )
            cards.append(card)
        }

        let deadline = ContinuousClock.now + .seconds(5)
        while cards.contains(where: { $0.imageSurfaceLease == nil }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        var seenSurfaceIDs: Set<IOSurfaceID> = []
        for (idx, card) in cards.enumerated() {
            guard let lease = card.imageSurfaceLease, let surf = card.imageSurfaceView.debugDisplayedSurface else {
                problems.append("image card \(idx) did not attach an IOSurface")
                continue
            }
            if lease.itemID != items[idx].uniqueId || card.imageSurfaceView.debugDisplayedLeaseItemID != items[idx].uniqueId {
                problems.append("image card \(idx) bound item mismatch: \(lease.itemID) vs \(items[idx].uniqueId)")
            }
            let sid = IOSurfaceGetID(surf)
            if !seenSurfaceIDs.insert(sid).inserted {
                problems.append("image card \(idx) aliased IOSurface ID \(sid) with another live card")
            }
            if let rgb = readCenterRGB(surf, contentW: lease.contentWidth, contentH: lease.contentHeight) {
                let expected = colors[idx]
                let dr = abs(Int(rgb.r) - Int(expected.r))
                let dg = abs(Int(rgb.g) - Int(expected.g))
                let db = abs(Int(rgb.b) - Int(expected.b))
                if max(dr, max(dg, db)) > 12 {
                    problems.append("image card \(idx) pixel mismatch: got \(rgb), expected \(expected)")
                }
            } else {
                problems.append("image card \(idx) could not lock IOSurface for pixel verification")
            }
        }

        // 2) Stale detached commitImage race: recycle card 0 to item 1 (warm hit after freeing card 1),
        // then fire a stale commitImage for item 0 using card 0's OLD bindingGeneration and verify
        // it is rejected and card 0's live IOSurface pixels still equal item 1's RGB color.
        let card0 = cards[0]
        let staleGen = card0.imageBindingGeneration
        cards[1].retireToPool()
        card0.configure(
            item: items[1], cardSize: 240, trailingSpacing: 12,
            isSelected: false, quickPasteNumber: nil, queuePosition: nil, selectionNumber: nil,
            isBlurred: false, isFading: false, isWidthCollapsing: false, isPreviewActive: false,
            dwellGeneration: 2, backingScale: 2.0,
            onTap: { _ in }, onTogglePreview: { _ in }, onDelete: { _ in }
        )
        if let wrongCG = NSImage(data: items[0].data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let bounds = HorizontalHistoryCardView.imagePixelBounds(cardSize: 240, scale: 2.0)
            let staleLease = CardSurfacePool.shared.commitImage(
                wrongCG, sourceSize: CGSize(width: 64, height: 64),
                for: items[0].uniqueId, cardID: card0.surfaceCardID,
                bindingGeneration: staleGen, targetPixelSize: bounds
            )
            if staleLease != nil {
                problems.append("stale detached commitImage unexpectedly succeeded after cell recycle")
            }
        }
        if let lease = card0.imageSurfaceLease, let surf = card0.imageSurfaceView.debugDisplayedSurface,
           let rgb = readCenterRGB(surf, contentW: lease.contentWidth, contentH: lease.contentHeight) {
            let expected = colors[1]
            if max(abs(Int(rgb.r) - Int(expected.r)), max(abs(Int(rgb.g) - Int(expected.g)), abs(Int(rgb.b) - Int(expected.b)))) > 12 {
                problems.append("stale detached commit corrupted recycled card 0 pixels: got \(rgb), expected \(expected)")
            }
        } else {
            problems.append("recycled card 0 lost its warm surface for item 1")
        }

        // 3) Off-window Card 0 blank-card regression check (`DeferredTextFlush` invariant):
        // configure while window == nil during active scroll, fire premature pre-commit flush,
        // then attach to window and verify BOTH header and body text surfaces render immediately.
        let textItem = ClipboardItem(
            pasteboardType: .string,
            data: Data("Off-window card 0 regression text".utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "ChatGPT",
            searchText: "Off-window card 0 regression text",
            contentLength: 33,
            tagId: -1,
            id: 999
        )
        CardTextSurfacePool.shared.noteScrollActivity()
        let offWindowCard = HorizontalHistoryCardView(frame: NSRect(x: 0, y: 0, width: 260, height: 260))
        offWindowCard.configure(
            item: textItem, cardSize: 240, trailingSpacing: 12,
            isSelected: false, quickPasteNumber: nil, queuePosition: nil, selectionNumber: nil,
            isBlurred: false, isFading: false, isWidthCollapsing: false, isPreviewActive: false,
            dwellGeneration: 1, backingScale: 2.0,
            onTap: { _ in }, onTogglePreview: { _ in }, onDelete: { _ in }
        )
        CardTextSurfacePool.shared.flushDeferredRenders()
        host.addSubview(offWindowCard)
        if offWindowCard.headerTextSurfaceLayer.contents == nil || offWindowCard.contentTextSurfaceLayer.contents == nil {
            problems.append("off-window card 0 stayed blank after premature flush + window attachment")
        }

        // 4) Panel close teardown check: zero leaked slots or bindings.
        for card in cards { card.retireToPool() }
        offWindowCard.retireToPool()
        CardSurfacePool.shared.drainAndReleaseAll()
        CardTextSurfacePool.shared.drainAndReleaseAll()
        let stats = CardSurfacePool.shared.debugStats()
        if stats.totalSlots != 0 || stats.ownedSlots != 0 || stats.activeBindings != 0 {
            problems.append("CardSurfacePool retained state after panel close: \(stats)")
        }
    }

    private static func checkVerticalWheelRouting(
        in strip: HistoryStripView,
        window: NSWindow,
        problems: inout [String]
    ) async throws {
        typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else {
            problems.append("could not resolve CGEventSetWindowLocation for scroll check")
            return
        }
        let setWindowLocation = unsafeBitCast(symbol, to: SetWindowLocation.self)

        strip.update(configuration(Array(1...20)), transaction: Transaction())
        strip.layoutSubtreeIfNeeded()
        strip.scrollView.contentView.setBoundsOrigin(.zero)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        var monitorCalls = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event.window === window else { return event }
            monitorCalls += 1
            let dy = event.scrollingDeltaY
            guard abs(dy) > 0.01, let cg = event.cgEvent?.copy() else { return event }
            let routedDelta = Int64((-dy).rounded())
            let wholeLines = routedDelta / 10
            let coarseDelta = wholeLines == 0 ? routedDelta.signum() : wholeLines
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
            cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: coarseDelta)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(routedDelta) / 10)
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: routedDelta)
            return NSEvent(cgEvent: cg) ?? event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }

        let gesture: [(dy: Int32, phase: Int64)] = [(20, 1)] + Array(repeating: (20, 2), count: 8) + [(0, 4)]
        for step in gesture {
            guard let cg = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: step.dy, wheel2: 0, wheel3: 0
            ) else { continue }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: step.phase)
            if let field = CGEventField(rawValue: 51) {
                cg.setIntegerValueField(field, value: Int64(window.windowNumber))
            }
            setWindowLocation(cg, CGPoint(x: 200, y: 150))
            if let event = NSEvent(cgEvent: cg) {
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        try await Task.sleep(for: .milliseconds(100))

        let originX = strip.scrollView.contentView.bounds.minX
        if monitorCalls != gesture.count {
            problems.append("vertical gesture hit scroll monitor \(monitorCalls) of \(gesture.count) times")
        }
        if originX < 160 {
            problems.append("vertical gesture only scrolled strip to \(originX) pt")
        }
    }

    private static func configuration(_ ids: [Int], collapsing: Set<Int> = []) -> HistoryStripView.Configuration {
        HistoryStripView.Configuration(
            ids: ids.map(AnyHashable.init), cardSize: cardSize, collapsing: collapsing, raised: []
        ) { place in
            AnyView(Probe(id: ids[place]))
        }
    }

    private static func show(_ ids: [Int], in strip: HistoryStripView) async throws {
        strip.update(configuration(ids), transaction: Transaction())
        strip.layoutSubtreeIfNeeded()
        for view in strip.scrollView.documentView?.subviews ?? [] where !view.isHidden {
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        }
        strip.window?.displayIfNeeded()
        let deadline = ContinuousClock.now + .seconds(2)
        while ids.contains(where: { seen[$0] == nil }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let drawn = ids.filter { seen[$0] != nil }
        if drawn.count != ids.count {
            throw Failure(description: "\(ids.count) items drew \(drawn.count) cards")
        }
    }

    /// The views that show a card, by the left edge of their slot.
    private static func cells(_ strip: HistoryStripView) -> [CGFloat: NSView] {
        let views = strip.scrollView.documentView?.subviews.filter { !$0.isHidden } ?? []
        return Dictionary(views.map { ($0.frame.minX, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// A card that tells which state it has.
private struct Probe: View {
    let id: Int
    @State private var token = UUID()

    var body: some View {
        let _ = HistoryStripCheck.seen[id] = token
        Color.clear
    }
}
#endif
