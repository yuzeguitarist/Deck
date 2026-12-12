// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Ends the scrolling of a view that goes away under the fingers.
///
/// AppKit follows a scroll gesture with every frame of the display until an event says that it is over.
/// When the window closes first, that event goes elsewhere, and AppKit waits for it as long as the app runs.
final class ScrollGestureGuard {
    static let shared = ScrollGestureGuard()

    private struct TrackedScroll {
        weak var view: NSScrollView?
        var attempts: Int
    }

    /// The views that are being scrolled, and how often each was told to stop.
    private var scrolled: [TrackedScroll] = []
    private var timer: Timer?

    func start() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scrollingBegan), name: NSScrollView.willStartLiveScrollNotification, object: nil)
        center.addObserver(self, selector: #selector(scrollingEnded), name: NSScrollView.didEndLiveScrollNotification, object: nil)
    }

    /// Synchronously terminates any active scroll gesture and momentum animation in `window`
    /// before the window orders out or detaches its view hierarchy.
    func endAllScrolling(in window: NSWindow) {
        discardQueuedScrollEvents(for: window)

        var seen: Set<ObjectIdentifier> = []
        if let root = window.contentView {
            var stack: [NSView] = [root]
            while let current = stack.popLast() {
                if let scrollView = current as? NSScrollView {
                    let id = ObjectIdentifier(scrollView)
                    if seen.insert(id).inserted {
                        endScrolling(in: scrollView)
                    }
                }
                stack.append(contentsOf: current.subviews)
            }
        }
        for entry in scrolled {
            guard let scrollView = entry.view, scrollView.window === window || scrollView.window == nil else { continue }
            let id = ObjectIdentifier(scrollView)
            if seen.insert(id).inserted {
                endScrolling(in: scrollView)
            }
        }
        scrolled.removeAll { $0.view == nil }
        stopIfDone()
    }

    /// Synchronously terminates live scroll / momentum tracking on a single scroll view.
    func endScrolling(in view: NSScrollView) {
        if let window = view.window {
            discardQueuedScrollEvents(for: window)
        }
        end(view, isPosted: false)
        let clipView = view.contentView
        let origin = clipView.bounds.origin
        clipView.setBoundsOrigin(origin)
        view.reflectScrolledClipView(clipView)
        scrolled.removeAll { $0.view == nil || $0.view === view }
        stopIfDone()
    }

    private func discardQueuedScrollEvents(for window: NSWindow) {
        var deferred: [NSEvent] = []
        while let event = NSApp.nextEvent(matching: .scrollWheel, until: .distantPast, inMode: .default, dequeue: true) {
            if event.window !== window {
                deferred.append(event)
            }
        }
        for event in deferred.reversed() {
            NSApp.postEvent(event, atStart: true)
        }
    }

    @objc private func scrollingBegan(_ notification: Notification) {
        guard let view = notification.object as? NSScrollView else { return }
        scrolled.removeAll { $0.view == nil }
        guard !scrolled.contains(where: { $0.view === view }) else { return }
        scrolled.append(TrackedScroll(view: view, attempts: 0))
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, target: self, selector: #selector(check), userInfo: nil, repeats: true)
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func scrollingEnded(_ notification: Notification) {
        scrolled.removeAll { $0.view == nil || $0.view === notification.object as? NSScrollView }
        stopIfDone()
    }

    @objc private func check() {
        scrolled.removeAll { $0.view == nil }
        // `end(_:isPosted:)` can synchronously trigger `scrollingEnded` and mutate `scrolled`.
        for view in scrolled.compactMap(\.view) {
            guard let index = scrolled.firstIndex(where: { $0.view === view }),
                  scrolled[index].view?.window?.isVisible != true else { continue }
            scrolled[index].attempts += 1
            let isPosted = scrolled[index].attempts > 1
            end(view, isPosted: isPosted)
        }
        scrolled.removeAll { $0.view == nil || $0.attempts > 2 }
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
        let windowNumber = view.window?.windowNumber ?? 0
        for (phase, momentum) in [
            (CGScrollPhase.ended.rawValue, 0),
            (CGScrollPhase.cancelled.rawValue, 0),
            (0, CGMomentumScrollPhase.end.rawValue),
        ] {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0) else { return }
            event.timestamp = CGEventTimestamp(DispatchTime.now().uptimeNanoseconds)
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum))
            if windowNumber != 0 {
                for field in [51, 91, 92] as [UInt32] {
                    if let cgField = CGEventField(rawValue: field) {
                        event.setIntegerValueField(cgField, value: Int64(windowNumber))
                    }
                }
            }
            if isPosted {
                event.postToPid(ProcessInfo.processInfo.processIdentifier)
            } else if let event = NSEvent(cgEvent: event) {
                view.scrollWheel(with: event)
            }
        }
    }
}
