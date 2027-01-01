// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Lies behind a view and hears a finger that rests on it for a moment and then drags. A finger that sets out sooner
/// scrolls. The pointer goes past this.
struct TouchHoldArea: NSViewRepresentable {
    /// Where a finger is, from the upper left of the view, and on the screen.
    struct Finger {
        let start: CGPoint
        let place: CGPoint
        let placeOnScreen: CGPoint
    }

    let rest: TimeInterval
    /// Whether nothing else gets the finger from then on. Else it still opens the menu of what is under it.
    var isExclusive = true
    /// Whether a finger that comes down there, in the window, is meant.
    var accepts: (NSPoint) -> Bool = { _ in true }
    let onHold: (TouchDrag.Phase, Finger) -> Void

    func makeNSView(context: Context) -> Area { Area(rest: rest, isExclusive: isExclusive) }

    func updateNSView(_ area: Area, context: Context) {
        (area.accepts, area.onHold) = (accepts, onHold)
    }

    final class Area: NSView {
        private let rest: TimeInterval
        private let isExclusive: Bool
        var accepts: (NSPoint) -> Bool = { _ in true }
        var onHold: (TouchDrag.Phase, Finger) -> Void = { _, _ in }
        private var drag: TouchDrag?

        init(rest: TimeInterval, isExclusive: Bool) {
            (self.rest, self.isExclusive) = (rest, isExclusive)
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            return nil
        }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            drag = window?.contentView.map { content in
                TouchDrag(on: content, afterResting: rest, isExclusive: isExclusive, from: { [weak self] place in
                    self.map { $0.shows(place) && $0.accepts(place) } ?? false
                }) { [weak self] in self?.tell($0) }
            }
        }

        private func tell(_ phase: TouchDrag.Phase) {
            guard let window, let drag else { return }
            let place = convert(window.convertPoint(fromScreen: drag.placeOnScreen), from: nil)
            onHold(phase, Finger(start: convert(drag.start, from: nil), place: place, placeOnScreen: drag.placeOnScreen))
        }
    }
}
