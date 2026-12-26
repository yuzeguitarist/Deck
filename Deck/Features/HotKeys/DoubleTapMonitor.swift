// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Notices a double tap of ⌥ or ⌘ in any app, without a permission. macOS tells no app the keys that others get, so while a double
/// tap is possible this looks at how many keys were pressed. Nothing here learns which ones.
final class DoubleTapMonitor {
    private let modifiers: CGEventFlags
    private let onDoubleTap: () -> Void
    private var doubleTap = ModifierDoubleTap()
    private var events: EventMonitor?
    private var timer: DispatchSourceTimer?
    private var lastModifier: CGEventTimestamp = 0
    private var presses = 0

    init(for modifiers: CGEventFlags, onDoubleTap: @escaping () -> Void) {
        self.modifiers = modifiers
        self.onDoubleTap = onDoubleTap
        events = EventMonitor([.flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] in self?.hear($0) }
    }

    func stop() {
        events?.stop()
        stopLooking()
    }

    private func hear(_ event: CGEvent) {
        if event.type == .flagsChanged {
            lastModifier = DispatchTime.now().uptimeNanoseconds
            if timer == nil { startLooking() } else { look() }
        }
        if doubleTap.handle(event, enabled: modifiers, interval: NSEvent.doubleClickInterval) { onDoubleTap() }
    }

    /// Every 10 ms, a fraction of the shortest press, until the modifier keys have rested for too long.
    private func startLooking() {
        presses = Self.countPresses()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + 0.01, repeating: 0.01, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            look()
            let rest = TimeInterval(DispatchTime.now().uptimeNanoseconds - lastModifier) / TimeInterval(NSEC_PER_SEC)
            if rest > NSEvent.doubleClickInterval { stopLooking() }
        }
        timer.resume()
        self.timer = timer
    }

    private func stopLooking() {
        timer?.cancel()
        timer = nil
    }

    /// Another key makes it a shortcut. The last key that was typed before may still be down and does not count.
    private func look() {
        let now = Self.countPresses()
        if now > presses { doubleTap = ModifierDoubleTap() }
        presses = now
    }

    /// Grows with every press. macOS 27 is up to half a second late with its count of the presses, but shows every key that is down.
    /// Before, the count is exact, and keys that a system shortcut takes, such as ⌘Space, are not shown.
    private static func countPresses() -> Int {
        guard #available(macOS 27, *) else {
            return Int(CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown))
        }
        let modifierKeys = 54...63
        return (0..<128).count { !modifierKeys.contains($0) && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
    }
}
