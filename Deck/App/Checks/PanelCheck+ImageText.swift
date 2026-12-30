// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Selecting the text of an image in its preview (DECK_MEMOPT_SCENARIO=panel): dragging over words selects them
// and ⌘C copies them, and a double click beside the text enlarges the image.

import AppKit
import VisionKit

extension PanelCheck {
    /// The preview shows the image "Invoice 4711" over "Due on Friday", which leaves its lower third empty.
    static func selectText(in preview: NSWindow, _ folder: URL?) async throws {
        guard let content = preview.contentView, let overlay = views(of: ImageAnalysisOverlayView.self, in: content).first else {
            throw Failure(description: "text in the image preview can't be selected")
        }
        guard await MemOptBenchmark.wait(20, { overlay.analysis != nil }) else { throw Failure(description: "no text found in the image preview") }
        /// A place in the image, from its top left corner, as a part of its size.
        func place(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            let frame = overlay.convert(overlay.bounds, to: nil)
            return NSPoint(x: frame.minX + frame.width * x, y: frame.maxY - frame.height * y)
        }

        for (y, words) in [(0.26, "Invoice"), (0.53, "Due on")] {
            send(.leftMouseDown, at: place(0.075, y), to: preview)
            for step in 1...10 { send(.leftMouseDragged, at: place(0.075 + 0.0225 * CGFloat(step), y), to: preview) }
            send(.leftMouseUp, at: place(0.3, y), to: preview)
            try await settle(600)
            expect(overlay.selectedText == words, "dragging over “\(words)” in the image selects “\(overlay.selectedText)”")
            try await picture("image-text-\(words.prefix(3).lowercased())", of: preview, folder)
            try await press(KeyCode.c, "c", .command)
            let copied = ClipboardService.shared.pasteboard.string(forType: .string)
            expect(copied == words, "⌘C copies “\(copied ?? "no text")” instead of “\(words)” from the image")
            overlay.resetSelection()
            try await settle()
        }

        let width = overlay.frame.width
        for count in 1...2 {
            send(.leftMouseDown, at: place(0.5, 0.85), to: preview, count: count)
            send(.leftMouseUp, at: place(0.5, 0.85), to: preview, count: count)
        }
        try await settle(900)
        expect(overlay.selectedText.isEmpty && overlay.frame.width > width * 1.5, "a double click beside the text does not enlarge the image")
    }

    private static func send(_ type: NSEvent.EventType, at place: NSPoint, to window: NSWindow, count: Int = 1) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }
}
#endif
