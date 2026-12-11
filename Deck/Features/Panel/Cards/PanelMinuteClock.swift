// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Observation

/// Single shared 60-second clock replacing per-card SwiftUI `TimelineView(.everyMinute)` schedulers.
///
/// Runs only while the clipboard panel is visible; stops immediately on panel hide so background
/// idle emits zero timer wakeups.
@Observable
final class PanelMinuteClock {
    static let shared = PanelMinuteClock()

    private(set) var minuteTick: Int = 0
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var listeners: [UUID: () -> Void] = [:]

    private init() {}

    func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(5))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.minuteTick &+= 1
            for listener in self.listeners.values {
                listener()
            }
        }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func addListener(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = handler
        return id
    }

    func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }
}
