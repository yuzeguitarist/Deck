// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Hears the fingers on a view, until it is released. A display hands its touches to gesture recognizers only, so
/// event monitors and `sendEvent` miss them. The mouse and the trackpad never reach this.
final class TouchMonitor: NSObject, NSGestureRecognizerDelegate {
    private let recognizer: NSGestureRecognizer
    /// Whether what is under the finger gets the touch as well.
    private let isShared: Bool
    private let accepts: (NSPoint) -> Bool
    private let action: (NSPoint) -> Void

    private init(
        _ recognizer: NSGestureRecognizer, on view: NSView, isShared: Bool,
        accepts: @escaping (NSPoint) -> Bool = { _ in true }, action: @escaping (NSPoint) -> Void
    ) {
        (self.recognizer, self.isShared, self.accepts, self.action) = (recognizer, isShared, accepts, action)
        super.init()
        recognizer.listensToTouchesOnly()
        recognizer.target = self
        recognizer.action = #selector(recognized)
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
    }

    deinit {
        MainActor.assumeIsolated { recognizer.view?.removeGestureRecognizer(recognizer) }
    }

    /// Tells of every tap. What is under the finger gets it too. Places are in the window.
    static func taps(on view: NSView, _ action: @escaping (NSPoint) -> Void) -> TouchMonitor {
        TouchMonitor(NSClickGestureRecognizer(), on: view, isShared: true, action: action)
    }

    /// Tells of a finger that stays where `accepts` says, and keeps it from what is under it.
    static func holds(
        on view: NSView, for duration: TimeInterval, where accepts: @escaping (NSPoint) -> Bool = { _ in true }, _ action: @escaping (NSPoint) -> Void
    ) -> TouchMonitor {
        let press = HoldRecognizer()
        press.minimumPressDuration = duration
        return TouchMonitor(press, on: view, isShared: false, accepts: accepts, action: action)
    }

    /// Tells of a finger as soon as it comes down. What is under it gets it too, unless there is a `TouchShield`.
    static func touches(on view: NSView, _ action: @escaping (NSPoint) -> Void) -> TouchMonitor {
        follow(on: view) { phase, place in
            // It may be released by this, which has to wait until the touch is handed out.
            if phase == .came { DispatchQueue.main.async { action(place) } }
        }
    }

    /// Follows a finger from where it comes down to where it leaves, whoever else uses it meanwhile.
    static func follow(on view: NSView, _ action: @escaping (TouchFollower.Phase, NSPoint) -> Void) -> TouchMonitor {
        TouchMonitor(TouchFollower(action), on: view, isShared: true) { _ in }
    }

    @objc private func recognized() {
        // A tap ends at once, and a press begins.
        guard recognizer.state == .began || recognizer is NSClickGestureRecognizer && recognizer.state == .ended else { return }
        action(recognizer.location(in: nil))
    }

    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldReceive touch: NSTouch) -> Bool {
        accepts(touch.location(in: nil))
    }

    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool {
        isShared
    }
}

/// Keeps fingers from what is below it, while something stands above the window that a touch only closes.
final class TouchShield: NSView {
    init(over view: NSView) {
        super.init(frame: view.bounds)
        autoresizingMask = [.width, .height]
        view.addSubview(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }
}

/// SwiftUI's own recognizers begin as soon as a finger is on a button. They do not stop this one, which then ends them.
/// Only a finger that already scrolls or drags never rests: one that stops a list on its way goes on with the list.
class FirmPressRecognizer: NSPressGestureRecognizer {
    override func canBePrevented(by other: NSGestureRecognizer) -> Bool { other is NSPanGestureRecognizer }
    /// By default a press waits until a drag is ruled out, which a resting finger never does.
    override func shouldRequireFailure(of other: NSGestureRecognizer) -> Bool { false }
}

/// Takes the finger from everyone else. SwiftUI's buttons and this would wait for each other, so it ends them.
final class HoldRecognizer: FirmPressRecognizer {
    private let others = NSHashTable<NSGestureRecognizer>.weakObjects()

    override func shouldBeRequiredToFail(by other: NSGestureRecognizer) -> Bool {
        // That one only watches, and a menu that opens now goes on with what it sees.
        guard !(other is TouchFollower) else { return false }
        others.add(other)
        return true
    }

    override var state: State {
        didSet {
            guard state == .began else { return }
            for other in others.allObjects where other.isEnabled && [.possible, .began, .changed].contains(other.state) {
                // This is how a recognizer is made to let go.
                other.isEnabled = false
                other.isEnabled = true
            }
        }
    }

    override func reset() {
        super.reset()
        others.removeAllObjects()
    }
}

/// See `FirmPressRecognizer`.
final class FirmPanRecognizer: NSPanGestureRecognizer {
    override func canBePrevented(by other: NSGestureRecognizer) -> Bool { false }
}

extension NSGestureRecognizer {
    /// Leaves the mouse and the trackpad to the code that takes their events.
    func listensToTouchesOnly() {
        allowedTouchTypes = .direct
        (self as? NSClickGestureRecognizer)?.buttonMask = 0
        (self as? NSPressGestureRecognizer)?.buttonMask = 0
        (self as? NSPanGestureRecognizer)?.buttonMask = 0
    }
}
