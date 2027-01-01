// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import SwiftUI

extension PanelCheck {
    /// What the bars of the vertical panel do with the list between them.
    static func verticalBars() async throws {
        viewModel.usesCompactRows = false
        try await open(.vertical)
        guard let window = panel.window, let content = window.contentView else { throw Failure(description: "no vertical panel") }
        // Low enough that the list scrolls on every display.
        let frame = window.frame
        defer { window.setFrame(frame, display: true) }
        window.setFrame(NSRect(x: frame.minX, y: frame.maxY - 520, width: frame.width, height: 520), display: true)
        try await settle()
        try await softEnds(in: content)
        try await lastTag(in: content)
        try await closingSearch(in: window)
        try previewPlace(beside: window)
    }

    private static func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }

    /// Rows at rest are sharp at both ends of the list. The others are blurred below the bars.
    private static func softEnds(in content: NSView) async throws {
        guard let strip = views(VerticalHistoryStripView.self, in: content).first,
              let blur = views(ScrollEndsBlur.self, in: strip).first else { throw Failure(description: "the vertical list has no soft ends") }
        let clip = strip.scrollView.contentView
        /// The rows that a blur touches, among those that are not wholly behind a bar.
        func blurredRows(_ edge: Edge) -> Int {
            guard let end = blur.subviews.compactMap({ $0 as? ProgressiveBlurView }).first(where: { ($0.edge == .top) == (edge == .top) }) else { return 0 }
            let area = end.convert(end.bounds, to: nil)
            return views(VerticalHistoryRowView.self, in: strip).filter { !$0.isHidden && $0.convert($0.bounds, to: nil).intersects(area) }.count
        }
        for (place, edge, other) in [(0, Edge.top, Edge.bottom), (CGFloat.greatestFiniteMagnitude, .bottom, .top)] {
            let wanted = NSRect(origin: NSPoint(x: 0, y: min(place, clip.documentRect.maxY)), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
            try await settle()
            expect(blurredRows(edge) == 0, "rows at rest are blurred at the \(edge)")
            expect(blurredRows(other) > 0, "no row is blurred at the \(other)")
        }
        clip.scroll(to: .zero)
        try await settle()
    }

    /// The last tag comes into sight when it is chosen, also when it has no items and the list goes.
    private static func lastTag(in content: NSView) async throws {
        func bar() -> NSScrollView? {
            views(NSScrollView.self, in: content).first { $0.frame.height < Const.verticalFloatingTopBarHeight && ($0.documentView?.frame.width ?? 0) > $0.frame.width }
        }
        guard let before = bar(), let tag = viewModel.tags.last, let first = viewModel.tags.first else {
            throw Failure(description: "the tags fit into the vertical panel, so nothing scrolls")
        }
        viewModel.selectTag(tag)
        guard await MemOptBenchmark.wait(5, { !viewModel.hasPendingSearch && store.items.isEmpty }) else { throw Failure(description: "the last tag has items") }
        try await settle(800)
        expect(bar() === before, "the tags are made anew when the list gives way to the empty page")
        expect((bar()?.contentView.bounds.minX ?? 0) > 1, "the chosen last tag stays cut off")
        viewModel.selectTag(first)
        guard await MemOptBenchmark.wait(5, { store.items.count == itemCount }) else { throw Failure(description: "the items do not come back") }
        try await settle()
    }

    private static func closingSearch(in window: NSWindow) async throws {
        viewModel.focusArea = .search
        viewModel.refreshSearchFocus()
        viewModel.query = "Item 3"
        viewModel.onSearchChanged()
        guard await MemOptBenchmark.wait(5, { !viewModel.hasPendingSearch }) else { throw Failure(description: "the search does not end") }
        try await settle(600)
        guard let strip = window.contentView.flatMap({ views(VerticalHistoryStripView.self, in: $0).first }) else { throw Failure(description: "nothing found") }
        let list = strip.convert(strip.bounds, to: nil)
        let place = NSPoint(
            x: list.maxX - 11 - SearchCloseButton.size / 2,
            y: list.maxY - Const.verticalFloatingTopBarTopPadding - Const.verticalFloatingTopBarHeight / 2
        )
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
        try await settle(600)
        expect(viewModel.query.isEmpty && viewModel.focusArea == .history, "the button beside the search does not close it")
        viewModel.clearQuery()
        viewModel.focusArea = .history
        guard await MemOptBenchmark.wait(5, { store.items.count == itemCount }) else { throw Failure(description: "the items do not come back") }
        try await settle()
    }

    private static func previewPlace(beside window: NSWindow) throws {
        MainWindowController.shared.preview.show(item: try item(1), relativeTo: window)
        defer { MainWindowController.shared.preview.hide() }
        guard let preview = NSApp.windows.first(where: { $0.isVisible && $0 is ClearGlassPanel }) else { throw Failure(description: "no preview") }
        expect(abs(preview.frame.midY - window.frame.midY) < 1, "the preview is not in the middle of the vertical panel")
    }
}
#endif
