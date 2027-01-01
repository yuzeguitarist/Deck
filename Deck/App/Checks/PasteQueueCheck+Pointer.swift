// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension PasteQueueCheck {
    /// A pointer of the check's own. It tells the tracking areas of the stack and of what stands beside it what AppKit
    /// tells them for the pointer of the Mac, which stays where it is.
    final class Pointer {
        private let capsule: NSWindow
        private var inside: [(window: NSWindow, area: NSTrackingArea)] = []
        private(set) var place = NSPoint.zero

        init(over capsule: NSWindow) {
            self.capsule = capsule
        }

        func move(to point: NSPoint) {
            place = point
            let isOverCapsule = PasteQueueHUDController.shared.capsuleFrame.contains(point)
            let windows = [capsule] + (isOverCapsule ? [] : capsule.childWindows ?? [])
            let now = windows.filter(\.isVisible).flatMap { window in
                window.contentView.map { areas(in: $0, at: window.convertPoint(fromScreen: point)) }?.map { (window, $0) } ?? []
            }
            for (window, area) in inside where !now.contains(where: { $0.1 === area }) {
                send(.mouseExited, #selector(NSResponder.mouseExited(with:)), to: area, in: window)
            }
            for (window, area) in now where !inside.contains(where: { $0.area === area }) {
                send(.mouseEntered, #selector(NSResponder.mouseEntered(with:)), to: area, in: window)
            }
            inside = now.map { (window: $0.0, area: $0.1) }
            for (window, area) in now where area.options.contains(.mouseMoved) {
                send(.mouseMoved, #selector(NSResponder.mouseMoved(with:)), to: area, in: window)
            }
        }

        /// Rests on a place as a hand does, never quite still, until something has happened. That can take a while: macOS
        /// lets SwiftUI pause for seconds in windows that are not seen.
        func rest(on point: NSPoint, until hasHappened: () -> Bool) async throws {
            for step in 0..<1_500 {
                move(to: NSPoint(x: point.x + CGFloat(step % 2), y: point.y))
                try await Task.sleep(for: .milliseconds(20))
                if hasHappened() { return }
            }
        }

        /// Moves as a hand does, in steps of a few milliseconds.
        func glide(to end: NSPoint, for milliseconds: Int = 160) async throws {
            let start = place
            let steps = max(1, milliseconds / 8)
            for step in 1...steps {
                let part = CGFloat(step) / CGFloat(steps)
                move(to: NSPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
                try await Task.sleep(for: .milliseconds(8))
            }
        }

        private func areas(in view: NSView, at point: NSPoint) -> [NSTrackingArea] {
            guard !view.isHidden else { return [] }
            let local = view.convert(point, from: nil)
            let own = view.trackingAreas.filter { area in
                // SwiftUI and the capsule follow the pointer. What AppKit adds for itself needs the pointer of the Mac.
                area.owner != nil && (area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect).contains(local)
                    && area.options.contains(.activeAlways)
            }
            return own + view.subviews.flatMap { areas(in: $0, at: point) }
        }

        private func send(_ type: NSEvent.EventType, _ selector: Selector, to area: NSTrackingArea, in window: NSWindow) {
            let location = window.convertPoint(fromScreen: place)
            let time = ProcessInfo.processInfo.systemUptime
            let event = type == .mouseMoved
                ? NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0
                )
                : NSEvent.enterExitEvent(
                    with: type, location: location, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil
                )
            guard let event, let owner = area.owner as? NSObject, owner.responds(to: selector) else { return }
            owner.perform(selector, with: event)
        }
    }

    /// How long the main thread works without a pause. It counts the time of the processor, so other apps do not matter.
    nonisolated final class Busy: @unchecked Sendable {
        private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "deck.check.busy", qos: .userInteractive))
        @MainActor private var last: UInt64 = 0
        @MainActor private var longest: UInt64 = 0

        init() {
            timer.schedule(deadline: .now(), repeating: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.look() } }
            }
            timer.resume()
        }

        @MainActor private func look() {
            let now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            longest = max(longest, now - last)
            last = now
        }

        /// The longest stretch in milliseconds since the last answer.
        @MainActor func answer() -> Double {
            look()
            defer { longest = 0 }
            return Double(longest) / 1_000_000
        }

        deinit { timer.cancel() }
    }
}
#endif
