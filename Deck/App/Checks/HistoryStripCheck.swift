// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        try await checkWheelRouting(in: strip, window: window, problems: &problems)
        try checkWheelJitter()
        try checkFractionalWheelRouting()
        try checkHistoryMotion()
        try checkRemoval()
        try await checkRealIOSurfaceOwnershipAndTextFlush(window: window, problems: &problems)

        if !problems.isEmpty { throw Failure(description: problems.joined(separator: "\n")) }
        print("HISTORY_STRIP_OK")
    }

    /// SwiftUI takes a list out of its window while it renders. Whoever waits for events then makes it render again inside that, which crashes.
    private static func checkRemoval() throws {
        var hasWaited = false
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.entry.rawValue, true, 0) { _, _ in hasWaited = true }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let frame = NSRect(x: 0, y: 0, width: 800, height: 300)
        for strip in [HistoryStripView(frame: frame), VerticalHistoryStripView(frame: frame)] as [NSView] {
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView?.addSubview(strip)
            hasWaited = false
            strip.removeFromSuperview()
            guard !hasWaited else { throw Failure(description: "\(type(of: strip)) waits for events while it leaves its window") }
        }
    }

    /// Inspect the installed Core Animation transactions before the run loop can advance them.
    private static func checkHistoryMotion() throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let document = NSView(frame: scroll.bounds)
        scroll.documentView = document
        let neighbour = VerticalHistoryRowView(frame: NSRect(x: 240, y: 140, width: 80, height: 50))
        let restored = HorizontalHistoryCardView(frame: neighbour.frame)
        restored.cardRect = restored.bounds
        let offscreen = NSView(frame: neighbour.frame.offsetBy(dx: scroll.bounds.width, dy: 0))
        for cell in [neighbour, restored, offscreen] {
            cell.wantsLayer = true
            document.addSubview(cell)
        }
        offscreen.alphaValue = 0
        func id(_ cell: NSView) -> Int64 { cell === neighbour ? 1 : cell === restored ? 2 : 3 }
        func acceptsClick(_ cell: NSView) -> Bool {
            cell.hitTest(NSPoint(x: cell.frame.midX, y: cell.frame.midY)) != nil
        }
        func animation(_ view: NSView, _ path: String) -> CABasicAnimation? {
            guard let layer = view.layer else { return nil }
            return layer.animationKeys()?.compactMap { layer.animation(forKey: $0) as? CABasicAnimation }.first { $0.keyPath == path }
        }
        let edit = HistoryEdit(publication: 1, animated: true)
        let reduced = HistoryEdit(publication: 1, animated: false)
        let cells = [0: neighbour]
        guard HistoryEditAnimation(nil, in: scroll, cells: cells, id: id) == nil,
              HistoryEditAnimation(edit.after(edit), in: scroll, cells: cells, id: id) == nil,
              HistoryEditAnimation(reduced, in: scroll, cells: cells, id: id) == nil else {
            throw Failure(description: "an unrelated refresh replayed an edit")
        }
        let steps = [CGPoint(x: 190, y: 0), CGPoint(x: 0, y: 71)]
        for (step, fraction) in steps.flatMap({ step in [1.0, 0.25, 2.0].map { (step, $0) } }) {
            let delta = CGPoint(x: step.x * fraction, y: step.y * fraction)
            let start = neighbour.frame.origin
            let move = HistoryEditAnimation(edit.after(nil), in: scroll, cells: cells, id: id)
            neighbour.setFrameOrigin(CGPoint(x: start.x - delta.x, y: start.y - delta.y))
            move?.play(in: scroll, pitch: hypot(step.x, step.y), cells: [0: restored, 1: neighbour, 2: offscreen], id: id) {}
            guard animation(offscreen, "opacity") == nil else {
                throw Failure(description: "an edit overrode visibility while scrolling a new cell into view")
            }
            guard move?.keeps(1) == true, move?.keeps(2) == false,
                  let shift = animation(neighbour, "position"), shift.isAdditive,
                  shift.duration == Const.hideDuration * min(1, fraction),
                  (shift.fromValue as? NSValue)?.pointValue == delta, (shift.toValue as? NSValue)?.pointValue == .zero,
                  let fade = animation(restored, "opacity"), (fade.fromValue as? NSNumber)?.floatValue == 0,
                  (fade.toValue as? NSNumber)?.floatValue == 1, fade.beginTime >= shift.beginTime + shift.duration else {
                throw Failure(description: "the returning clip did not wait for its slot along \(delta)")
            }
            for cell in [neighbour, restored] as [NSView] {
                guard !acceptsClick(cell) else {
                    throw Failure(description: "a click on unoccupied space would activate \(type(of: cell)) during an edit")
                }
                HistoryEditAnimation.reset(cell)
                guard animation(cell, "position") == nil, animation(cell, "opacity") == nil, acceptsClick(cell) else {
                    throw Failure(description: "a reused view inherited an animation")
                }
            }
            neighbour.setFrameOrigin(start)
        }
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
                isPreviewActive: false,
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
            isPreviewActive: false,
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
            isPreviewActive: false,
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

    private static func checkWheelRouting(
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
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func post(
            x: Int32 = 0, y: Int32, phase: Int64 = 0, momentum: Int64 = 0, units: CGScrollEventUnit = .pixel
        ) async throws {
            guard let cg = CGEvent(
                scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0
            ) else { throw Failure(description: "could not create a scroll event") }
            cg.flags = []
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            if let field = CGEventField(rawValue: 51) {
                cg.setIntegerValueField(field, value: Int64(window.windowNumber))
            }
            setWindowLocation(cg, CGPoint(x: 200, y: 150))
            guard let event = NSEvent(cgEvent: cg) else { throw Failure(description: "could not bridge a scroll event") }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(15))
        }

        func waitForX(_ expected: CGFloat) async -> CGFloat {
            _ = await MemOptBenchmark.wait(2) { strip.scrollView.contentView.bounds.minX == expected }
            return strip.scrollView.contentView.bounds.minX
        }

        // Measure the strip's native AppKit response before installing Deck's monitor.
        func diagonalTravel() async throws -> CGFloat {
            strip.scrollView.contentView.setBoundsOrigin(.zero)
            for _ in 0..<6 { try await post(x: -24, y: 20) }
            return await waitForX(144)
        }
        let nativeX = try await diagonalTravel()
        // Compare both directions away from the edges, where clipping cannot hide a reversal.
        func roundTrip(x: Int32 = 0, y: Int32 = 0, units: CGScrollEventUnit = .pixel) async throws -> [CGFloat] {
            strip.scrollView.contentView.setBoundsOrigin(NSPoint(x: nativeX, y: 0))
            try await post(x: x, y: y, units: units)
            let first = await waitForX(nativeX - 28)
            try await post(x: -x, y: -y, units: units)
            return [first, await waitForX(nativeX)]
        }
        let reference = try await roundTrip(x: 28)
        strip.scrollView.contentView.setBoundsOrigin(.zero)

        let interaction = HistoryListInteractionState()
        var monitorCalls = 0
        var nativeHorizontalEvents = 0
        var projectedTies: [CGFloat] = []
        var momentumDeltas: [CGFloat] = []
        var preservedPhases = true
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event.window === window else { return event }
            monitorCalls += 1
            let delta = HistoryListView.horizontalScrollDelta(for: event)
            let routed = HistoryListView.routeHorizontalWheelEvent(event, horizontalDelta: delta, interaction: interaction)
            if event.scrollingDeltaX != 0 && routed === event { nativeHorizontalEvents += 1 }
            if event.scrollingDeltaX != 0, abs(event.scrollingDeltaX) == abs(event.scrollingDeltaY),
               let routed, routed.scrollingDeltaY == 0 {
                projectedTies.append(routed.scrollingDeltaX)
            }
            if let routed, !routed.momentumPhase.isEmpty { momentumDeltas.append(routed.scrollingDeltaX) }
            if routed?.phase != event.phase || routed?.momentumPhase != event.momentumPhase {
                preservedPhases = false
            }
            return routed
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }

        let gesture: [(dy: Int32, phase: Int64)] = [(-20, 1)] + Array(repeating: (-20, 2), count: 8) + [(0, 4)]
        for step in gesture {
            try await post(y: step.dy, phase: step.phase)
        }
        let originX = await waitForX(180)
        if originX != 180 {
            problems.append("vertical gesture scrolled strip to \(originX) pt instead of 180")
        }
        try await post(y: -15, momentum: 1)
        try await post(y: -10, momentum: 2)
        try await post(y: 0, momentum: 3)
        let expectedCalls = gesture.count + 3
        _ = await MemOptBenchmark.wait(2) { monitorCalls >= expectedCalls }
        if monitorCalls != expectedCalls || !preservedPhases || momentumDeltas != [-15, -10, 0] {
            problems.append("wheel routing saw \(monitorCalls)/\(expectedCalls) events, preserved phases: \(preservedPhases), momentum X: \(momentumDeltas)")
        }

        // The smaller Y component must not reverse or slow AppKit's horizontal movement.
        let diagonalX = try await diagonalTravel()
        if nativeHorizontalEvents != 6 {
            problems.append("only \(nativeHorizontalEvents) of 6 horizontal-dominant events passed through unchanged")
        }
        if nativeX != 144 || diagonalX != nativeX {
            problems.append("diagonal input moved Deck \(diagonalX) pt and AppKit \(nativeX) pt, expected 144")
        }
        try await post(x: -8, y: 20)
        let reverseX = await waitForX(diagonalX - 20)
        if reverseX != diagonalX - 20 {
            problems.append("vertical-dominant input did not move the strip back 20 pt")
        }
        try await post(y: -1, units: .line)
        if await waitForX(reverseX + 28) != reverseX + 28 {
            problems.append("one wheel detent did not advance the strip 28 pt")
        }
        let vertical = try await roundTrip(y: 28)
        let wheel = try await roundTrip(y: 1, units: .line)
        let horizontalWheel = try await roundTrip(x: 1, units: .line)
        let diagonal = try await roundTrip(x: 28, y: -28)
        if diagonal != reference || projectedTies != [28, -28] {
            problems.append("equal axes must resolve to horizontal motion alone, got \(projectedTies)")
        }
        if reference != [nativeX - 28, nativeX] || vertical != reference || wheel != reference || horizontalWheel != reference {
            problems.append("native X \(reference), precise Y \(vertical), line Y \(wheel), line X \(horizontalWheel) should agree")
        }
    }

    private static func checkWheelJitter() throws {
        let interaction = HistoryListInteractionState()
        for axis: CGEventField in [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2] {
            for (phase, momentum): (Int64, Int64) in [(0, 0), (1, 0), (2, 0), (4, 0), (8, 0), (0, 1), (0, 2), (0, 3)] {
                guard let cg = CGEvent(
                    scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0
                ) else { throw Failure(description: "could not create a scroll event") }
                cg.flags = []
                cg.setDoubleValueField(axis, value: -0.001)
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
                guard let event = NSEvent(cgEvent: cg), event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else {
                    throw Failure(description: "expected a fractional wheel event")
                }
                let delta = HistoryListView.horizontalScrollDelta(for: event)
                let routed = HistoryListView.routeHorizontalWheelEvent(event, horizontalDelta: delta, interaction: interaction)
                guard delta == 0, (routed?.scrollingDeltaX ?? 0) == 0, (routed?.scrollingDeltaY ?? 0) == 0,
                      (routed == nil) == (event.phase.isEmpty && event.momentumPhase.isEmpty),
                      (routed?.phase ?? []) == event.phase, (routed?.momentumPhase ?? []) == event.momentumPhase else {
                    throw Failure(description: "filtered wheel motion reached AppKit or lost its phase")
                }
            }
        }
    }

    private static func checkFractionalWheelRouting() throws {
        let interaction = HistoryListInteractionState()
        func route(x: Int32 = 0, phase: CGScrollPhase? = nil, at milliseconds: UInt64) throws -> CGFloat {
            guard let cg = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -1, wheel2: x, wheel3: 0
            ) else { throw Failure(description: "could not create a scroll event") }
            cg.timestamp = milliseconds * 1_000_000
            if let phase { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
            guard let event = NSEvent(cgEvent: cg) else { throw Failure(description: "could not bridge a scroll event") }
            // Quartz stores whole points. Supply the fractional vertical travel at the routing boundary.
            let delta = HistoryWheelDelta.points(x: event.scrollingDeltaX, y: -0.25, precise: true)
            let routed = HistoryListView.routeHorizontalWheelEvent(event, horizontalDelta: delta, interaction: interaction)
            return routed?.scrollingDeltaX ?? 0
        }

        var total: CGFloat = 0
        for t: UInt64 in [0, 20, 40, 60] {
            total += try route(at: t)
            total += try route(x: -2, at: t + 10)
        }
        guard total == -9 else { throw Failure(description: "alternating axes delivered \(total) pt instead of -9") }

        _ = try route(at: 80)
        _ = try route(x: -2, phase: .ended, at: 90)
        guard try route(at: 100) == 0, try route(at: 400) == 0 else {
            throw Failure(description: "fractional travel escaped its gesture or burst")
        }

        // Native events can extend a live burst, but cannot revive travel after an idle gap.
        for (times, expected): ([UInt64], CGFloat) in [([100, 200, 300], -1), ([300], 0)] {
            interaction.resetRoutedScroll()
            _ = try route(at: 0)
            for time in times { _ = try route(x: -2, at: time) }
            let delta = try route(at: 310)
            guard delta == expected else {
                throw Failure(description: "native events at \(times) ms left \(delta) pt instead of \(expected)")
            }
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
