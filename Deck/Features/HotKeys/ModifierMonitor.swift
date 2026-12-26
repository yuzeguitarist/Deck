// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Modifier keys as macOS passes them to every app, which needs no permission. It stands in for an event tap that is missing
/// or silent.
final class ModifierMonitor {
    private let handler: (CGEvent) -> Void
    private let onPress: () -> Void
    private var monitors: [Any] = []
    private var watch = ModifierTapWatch()
    private let modifiersBefore = ModifierMonitor.count(.flagsChanged)
    private var modifiersInDeck: UInt32 = 0
    private var hasHeardOtherApps = false
    /// The last four modifier events, the length of a double tap, and how many keys had been pressed at each.
    private var recentModifiers: [(time: CGEventTimestamp, keyCount: UInt32)] = []
    private var presses = PressWatch()
    private var pressTimer: DispatchSourceTimer?
    private var isConfirming = false

    /// - Parameter onPress: While `watchesPresses` is on, another key or a mouse button was pressed soon after a modifier key.
    init(onPress: @escaping () -> Void = {}, _ handler: @escaping (CGEvent) -> Void) {
        self.handler = handler
        self.onPress = onPress
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                guard let self, let event = event.cgEvent else { return }
                hasHeardOtherApps = true
                hear(event)
            },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                guard let self, let cgEvent = event.cgEvent else { return event }
                modifiersInDeck &+= 1
                hear(cgEvent)
                return event
            },
        ].compactMap(\.self)
    }

    func stop() {
        watchesPresses = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func hear(_ event: CGEvent) {
        watch.heardFromMonitor(at: event.timestamp)
        recentModifiers = recentModifiers.suffix(3) + [(event.timestamp, Self.count(.keyDown))]
        if watchesPresses { watchPresses() }
        handler(event)
    }

    // MARK: - The tap it stands in for

    func heardFromTap(_ event: CGEvent) {
        watch.heardFromTap(at: event.timestamp)
        hasHeardOtherApps = true
    }

    var isTapSilent: Bool { watch.isTapSilent }

    /// Modifier keys were pressed in other apps, but neither the monitor nor the tap was told. A few may have gone to an open
    /// menu, which no monitor hears either.
    var isBlocked: Bool {
        !hasHeardOtherApps && Self.count(.flagsChanged) &- modifiersBefore > modifiersInDeck &+ 4
    }

    // MARK: - Other keys

    var watchesPresses = false {
        didSet {
            guard watchesPresses != oldValue else { return }
            if watchesPresses { watchPresses() } else { stopWatchingPresses() }
        }
    }

    /// Looks from now on until something is pressed, or until the modifier keys have rested for too long to be a double tap.
    private func watchPresses() {
        _ = look()
        guard pressTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + 0.01, repeating: 0.01, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let rest = DispatchTime.now().uptimeNanoseconds - (recentModifiers.last?.time ?? 0)
            if look() || TimeInterval(rest) / TimeInterval(NSEC_PER_SEC) > NSEvent.doubleClickInterval { stopWatchingPresses() }
        }
        timer.resume()
        pressTimer = timer
    }

    private func stopWatchingPresses() {
        pressTimer?.cancel()
        pressTimer = nil
    }

    private func look() -> Bool {
        let modifierKeys = 54...63
        let keys = (0..<128).filter { !modifierKeys.contains($0) && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
        let buttons = [CGMouseButton.left, .right, .center]
            .filter { CGEventSource.buttonState(.combinedSessionState, button: $0) }
            .map { 128 + Int($0.rawValue) }
        let isPress = presses.look(at: DispatchTime.now().uptimeNanoseconds, held: Set(keys + buttons))
        if isPress { onPress() }
        return isPress
    }

    /// Calls `action` unless something else was pressed during the double tap that has just ended. Where the looks cannot tell,
    /// the number of pressed keys does, up to half a second late.
    func confirmDoubleTap(_ action: @escaping () -> Void) {
        guard let start = recentModifiers.first else { return }
        _ = look()
        switch presses.answer(since: start.time) {
        case .undisturbed:
            action()
        case .disturbed:
            break
        case .unknown:
            guard !isConfirming else { return }
            isConfirming = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                guard let self else { return }
                isConfirming = false
                if Self.count(.keyDown) == start.keyCount { action() }
            }
        }
    }

    private static func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }
}
