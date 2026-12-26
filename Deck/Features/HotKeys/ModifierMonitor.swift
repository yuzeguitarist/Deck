// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Modifier keys as macOS passes them to every app, which needs no permission. It stands in for an event tap that is missing
/// or silent.
final class ModifierMonitor {
    private let handler: (CGEvent) -> Void
    private var modifierMonitors: [Any] = []
    private var otherMonitors: [Any] = []
    private var watch = ModifierTapWatch()
    private let modifiersBefore = ModifierMonitor.count(.flagsChanged)
    private var modifiersInDeck: UInt32 = 0
    private var hasHeardOtherApps = false
    private var hasHeardKeys = false
    /// How many keys had been pressed at each of the last four modifier events, the length of a double tap.
    private var recentModifiers: [(keyCount: UInt32, isInDeck: Bool)] = []
    private var isConfirming = false

    init(_ handler: @escaping (CGEvent) -> Void) {
        self.handler = handler
        modifierMonitors = monitors(for: .flagsChanged) { [weak self] event, isInDeck in
            guard let self else { return }
            if isInDeck { modifiersInDeck &+= 1 } else { hasHeardOtherApps = true }
            watch.heardFromMonitor(at: event.timestamp)
            recentModifiers = recentModifiers.suffix(3) + [(Self.count(.keyDown), isInDeck)]
            handler(event)
        }
    }

    func stop() {
        hearsOtherKeys = false
        modifierMonitors.forEach(NSEvent.removeMonitor)
        modifierMonitors = []
    }

    // MARK: - The tap it stands in for

    func heardFromTap(_ event: CGEvent) {
        watch.heardFromTap(at: event.timestamp)
        hasHeardOtherApps = true
    }

    var isTapSilent: Bool { watch.isTapSilent }

    /// Modifier keys were pressed in other apps, but neither the monitor nor the tap was told.
    var isBlocked: Bool {
        !hasHeardOtherApps && Self.count(.flagsChanged) &- modifiersBefore > modifiersInDeck
    }

    // MARK: - Other keys

    /// Whether the handler gets clicks and, as far as macOS allows, keys as well. Every key then wakes Deck.
    var hearsOtherKeys = false {
        didSet {
            guard hearsOtherKeys != oldValue else { return }
            otherMonitors.forEach(NSEvent.removeMonitor)
            otherMonitors = hearsOtherKeys ? monitors(
                for: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event, isInDeck in
                if event.type == .keyDown, !isInDeck { self?.hasHeardKeys = true }
                self?.handler(event)
            } : []
        }
    }

    /// Calls `action` unless another key was pressed during the double tap that has just ended. Without the permission to
    /// control apps macOS tells only how many keys were pressed, and up to half a second late. In Deck the number counts as
    /// well, because a monitor does not hear the keys that another one of Deck takes.
    func confirmDoubleTap(_ action: @escaping () -> Void) {
        if hasHeardKeys, !recentModifiers.contains(where: \.isInDeck), AXIsProcessTrusted() { return action() }
        guard !isConfirming, let count = recentModifiers.first?.keyCount else { return }
        isConfirming = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            self?.isConfirming = false
            if Self.count(.keyDown) == count { action() }
        }
    }

    private func monitors(
        for events: NSEvent.EventTypeMask, _ hear: @escaping (_ event: CGEvent, _ isInDeck: Bool) -> Void
    ) -> [Any] {
        [
            NSEvent.addGlobalMonitorForEvents(matching: events) { event in
                if let event = event.cgEvent { hear(event, false) }
            },
            NSEvent.addLocalMonitorForEvents(matching: events) { event in
                if let event = event.cgEvent { hear(event, true) }
                return event
            },
        ].compactMap(\.self)
    }

    private static func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }
}
