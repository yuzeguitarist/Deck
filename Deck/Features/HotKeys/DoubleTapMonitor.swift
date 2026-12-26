// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Notices a double tap of ⌥ or ⌘ in any app, without a permission. macOS tells no app the keys that others get, so while a double
/// tap is possible this looks at how many keys are down. Nothing shows which ones.
final class DoubleTapMonitor {
    private let modifiers: CGEventFlags
    private let onDoubleTap: () -> Void
    private var doubleTap = ModifierDoubleTap()
    private var events: EventMonitor?
    private var timer: DispatchSourceTimer?
    private var lastModifier: CGEventTimestamp = 0
    private var keysDown = 0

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
        keysDown = Self.countKeysDown()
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
        let now = Self.countKeysDown()
        if now > keysDown { doubleTap = ModifierDoubleTap() }
        keysDown = now
    }

    private static func countKeysDown() -> Int {
        let modifierKeys = 54...63
        return (0..<128).count { !modifierKeys.contains($0) && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
    }
}
