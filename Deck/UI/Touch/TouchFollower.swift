// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Watches one finger and never recognizes anything. So it waits for no other recognizer, and none waits for it:
/// SwiftUI's buttons let others act only after they gave up themselves.
final class TouchFollower: NSGestureRecognizer {
    enum Phase {
        case came, moved, left
        /// macOS took the finger for something else.
        case lost
    }

    private let onTouch: (Phase, NSPoint) -> Void
    private var finger: (any NSObjectProtocol)?
    private var place = NSPoint.zero

    init(_ onTouch: @escaping (Phase, NSPoint) -> Void) {
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func canBePrevented(by other: NSGestureRecognizer) -> Bool { false }
    override func canPrevent(_ other: NSGestureRecognizer) -> Bool { false }

    override func location(in view: NSView?) -> NSPoint { view?.convert(place, from: nil) ?? place }

    override func touchesBegan(with event: NSEvent) {
        guard let touch = event.touches(matching: .began, in: view).first else { return }
        // One finger at a time. The last one may have gone without a word, when macOS made it the mouse.
        let isHere = event.touches(matching: .touching, in: view).contains { $0.identity.isEqual(finger) }
        guard !isHere else { return }
        finger = touch.identity
        tell(.came, touch)
    }

    override func touchesMoved(with event: NSEvent) { follow(event, .moved, as: .moved) }

    override func touchesEnded(with event: NSEvent) { follow(event, .ended, as: .left) }

    override func touchesCancelled(with event: NSEvent) { follow(event, .cancelled, as: .lost) }

    private func follow(_ event: NSEvent, _ matching: NSTouch.Phase, as phase: Phase) {
        guard let touch = event.touches(matching: matching, in: view).first(where: { $0.identity.isEqual(finger) }) else { return }
        tell(phase, touch)
        if phase != .moved { state = .failed }
    }

    private func tell(_ phase: Phase, _ touch: NSTouch) {
        place = touch.location(in: nil)
        onTouch(phase, place)
    }

    override func reset() {
        super.reset()
        finger = nil
    }
}
