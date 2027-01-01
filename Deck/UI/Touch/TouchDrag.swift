// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Follows a finger that drags something, until it is released. It stands beside the code that follows the mouse,
/// which never reaches this. See `TouchMonitor`.
final class TouchDrag: NSObject, NSGestureRecognizerDelegate {
    enum Phase {
        case began
        /// How far the finger is from where it came down, on the screen: the window may move with it.
        case moved(CGSize)
        case ended
        /// macOS took the finger for something else, such as a menu or Mission Control.
        case cancelled
    }

    /// The smallest a target for a finger may be, in points.
    static let targetSize: CGFloat = 36

    /// Where in the window the finger came down.
    private(set) var start = NSPoint.zero
    private var startOnScreen = NSPoint.zero
    private let recognizer: NSGestureRecognizer
    private let accepts: (NSPoint) -> Bool
    private let isMeant: (CGSize) -> Bool
    private let outranks: (NSGestureRecognizer) -> Bool
    private let onDrag: (Phase) -> Void

    private init(
        _ recognizer: NSGestureRecognizer, on view: NSView, from accepts: @escaping (NSPoint) -> Bool, towards isMeant: @escaping (CGSize) -> Bool,
        before outranks: @escaping (NSGestureRecognizer) -> Bool, _ onDrag: @escaping (Phase) -> Void
    ) {
        (self.recognizer, self.accepts, self.isMeant, self.outranks, self.onDrag) = (recognizer, accepts, isMeant, outranks, onDrag)
        super.init()
        recognizer.listensToTouchesOnly()
        recognizer.target = self
        recognizer.action = #selector(dragged)
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
    }

    /// - Parameters:
    ///   - accepts: Whether a finger that comes down there, in the window, may drag.
    ///   - isMeant: Whether a finger that sets out in this direction drags, and does not scroll.
    ///   - outranks: Which others wait until this is not a drag. Scrolling always should.
    convenience init(
        on view: NSView, from accepts: @escaping (NSPoint) -> Bool = { _ in true }, towards isMeant: @escaping (CGSize) -> Bool = { _ in true },
        before outranks: @escaping (NSGestureRecognizer) -> Bool = { $0 is NSPanGestureRecognizer }, _ onDrag: @escaping (Phase) -> Void
    ) {
        self.init(FirmPanRecognizer(), on: view, from: accepts, towards: isMeant, before: outranks, onDrag)
    }

    /// Takes hold once the finger has rested for a moment. One that sets out sooner scrolls. With `isExclusive` nothing else
    /// gets the finger from then on; else one that goes on resting opens the menu of what is under it.
    convenience init(
        on view: NSView, afterResting duration: TimeInterval, isExclusive: Bool, from accepts: @escaping (NSPoint) -> Bool,
        _ onDrag: @escaping (Phase) -> Void
    ) {
        let press = isExclusive ? HoldRecognizer() : FirmPressRecognizer()
        press.minimumPressDuration = duration
        self.init(press, on: view, from: accepts, towards: { _ in true }, before: { _ in false }, onDrag)
    }

    deinit {
        MainActor.assumeIsolated { recognizer.view?.removeGestureRecognizer(recognizer) }
    }

    var placeOnScreen: NSPoint {
        recognizer.view?.window?.convertPoint(toScreen: recognizer.location(in: nil)) ?? startOnScreen
    }

    private var distance: CGSize {
        CGSize(width: placeOnScreen.x - startOnScreen.x, height: placeOnScreen.y - startOnScreen.y)
    }

    @objc private func dragged() {
        switch recognizer.state {
        case .began:
            onDrag(.began)
            onDrag(.moved(distance))
        case .changed: onDrag(.moved(distance))
        case .ended: onDrag(.ended)
        case .cancelled: onDrag(.cancelled)
        default: break
        }
    }

    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldReceive touch: NSTouch) -> Bool {
        let place = touch.location(in: nil)
        guard let window = recognizer.view?.window, accepts(place) else { return false }
        (start, startOnScreen) = (place, window.convertPoint(toScreen: place))
        return true
    }

    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldBeRequiredToFailBy other: NSGestureRecognizer) -> Bool {
        outranks(other)
    }

    /// The menu of what is under a resting finger opens while this already has hold of it.
    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool {
        recognizer is NSPressGestureRecognizer && !(recognizer is HoldRecognizer) && other is NSPressGestureRecognizer
    }

    func gestureRecognizerShouldBegin(_ recognizer: NSGestureRecognizer) -> Bool {
        isMeant(distance)
    }
}
