// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// History strip check for isolated debug runs (DECK_MEMOPT_SCENARIO=history-strip).
// Fails when a card keeps the state of another item, when a card's view does not move with its item, or
// when the strip traps while its edges spring back past the last card. Its window is never shown.

import AppKit
import SwiftUI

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

        if !problems.isEmpty { throw Failure(description: problems.joined(separator: "\n")) }
        print("HISTORY_STRIP_OK")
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
