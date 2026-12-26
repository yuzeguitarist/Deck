// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Events of all apps, Deck included, to look at but not to change. Modifier keys and clicks need no permission.
final class EventMonitor {
    private var monitors: [Any]

    init(_ events: NSEvent.EventTypeMask, _ handler: @escaping (CGEvent) -> Void) {
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: events) { event in event.cgEvent.map(handler) },
            NSEvent.addLocalMonitorForEvents(matching: events) { event in
                event.cgEvent.map(handler)
                return event
            },
        ].compactMap(\.self)
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}
