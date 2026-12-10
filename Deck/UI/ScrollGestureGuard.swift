// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Ends the scrolling of a view that goes away under the fingers.
///
/// AppKit follows a scroll gesture with every frame of the display until an event says that it is over.
/// When the window closes first, that event goes elsewhere, and AppKit waits for it as long as the app runs.
final class ScrollGestureGuard {
    static let shared = ScrollGestureGuard()

    /// The views that are being scrolled, and how often each was told to stop.
    private var scrolled: [(view: NSScrollView, attempts: Int)] = []
    private var timer: Timer?

    func start() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrollingBegan), name: NSScrollView.willStartLiveScrollNotification, object: nil)
        center.addObserver(self, selector: #selector(scrollingEnded), name: NSScrollView.didEndLiveScrollNotification, object: nil)
    }

    @objc private func scrollingBegan(_ notification: Notification) {
        guard let view = notification.object as? NSScrollView, !scrolled.contains(where: { $0.view === view }) else { return }
        scrolled.append((view, 0))
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, target: self, selector: #selector(check), userInfo: nil, repeats: true)
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func scrollingEnded(_ notification: Notification) {
        scrolled.removeAll { $0.view === notification.object as? NSScrollView }
        stopIfDone()
    }

    @objc private func check() {
        // `end(_:isPosted:)` can synchronously trigger `scrollingEnded` and mutate `scrolled`.
        for view in scrolled.map(\.view) {
            guard let index = scrolled.firstIndex(where: { $0.view === view }),
                  scrolled[index].view.window?.isVisible != true else { continue }
            scrolled[index].attempts += 1
            let isPosted = scrolled[index].attempts > 1
            end(view, isPosted: isPosted)
        }
        scrolled.removeAll { $0.attempts > 2 }
        stopIfDone()
    }

    private func stopIfDone() {
        guard scrolled.isEmpty else { return }
        timer?.invalidate()
        timer = nil
    }

    /// The fingers are lifted, and nothing glides on. A view that takes its events from the window server
    /// itself only notices what is posted, which needs the permission to control the Mac.
    private func end(_ view: NSScrollView, isPosted: Bool) {
        for (phase, momentum) in [(CGScrollPhase.ended.rawValue, 0), (0, CGMomentumScrollPhase.end.rawValue)] {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0) else { return }
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
            if isPosted {
                event.postToPid(ProcessInfo.processInfo.processIdentifier)
            } else if let event = NSEvent(cgEvent: event) {
                view.scrollWheel(with: event)
            }
        }
    }
}
