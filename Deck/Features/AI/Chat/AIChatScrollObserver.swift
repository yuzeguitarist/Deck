// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

// Keep scroll requests from invalidating the transcript, composer, and sidebar.
struct AIChatScrollRequestObserver: ViewModifier {
    @ObservedObject var requests: AIChatScrollRequests
    let onRequest: (AIChatScrollRequest) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: requests.latest) { _, request in onRequest(request) }
    }
}

final class AIChatScrollRuntime {
    var isPinnedToBottom = true
    var pendingScrollTask: Task<Void, Never>?
    var pendingScrollRequest: AIChatScrollRequest?

    func cancelPendingScroll() {
        pendingScrollTask?.cancel()
        pendingScrollTask = nil
        pendingScrollRequest = nil
    }
}

struct AIChatScrollObserver: NSViewRepresentable {
    let onResolve: (NSScrollView) -> Void
    let onBoundsChange: (NSScrollView) -> Void
    let onUserScrollAwayFromBottom: (NSScrollView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onResolve: onResolve,
            onBoundsChange: onBoundsChange,
            onUserScrollAwayFromBottom: onUserScrollAwayFromBottom
        )
    }

    func makeNSView(context: Context) -> FinderView {
        FinderView(coordinator: context.coordinator)
    }

    func updateNSView(_ nsView: FinderView, context: Context) {
        context.coordinator.onResolve = onResolve
        context.coordinator.onBoundsChange = onBoundsChange
        context.coordinator.onUserScrollAwayFromBottom = onUserScrollAwayFromBottom
        // Avoid locateNearbyScrollView() + full attach on every SwiftUI tick (e.g. streaming text).
        if let enc = nsView.enclosingScrollView, context.coordinator.attachedScrollView === enc {
            return
        }
        if nsView.enclosingScrollView == nil,
           let attached = context.coordinator.attachedScrollView,
           attached.window === nsView.window,
           nsView.isDescendant(of: attached) {
            return
        }
        nsView.resolveIfNeeded()
    }

    static func dismantleNSView(_ nsView: FinderView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var onResolve: (NSScrollView) -> Void
        var onBoundsChange: (NSScrollView) -> Void
        var onUserScrollAwayFromBottom: (NSScrollView) -> Void
        /// Last scroll view passed to `attach`; used to skip redundant resolve during parent redraws.
        private(set) weak var attachedScrollView: NSScrollView?
        private weak var scrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?
        private var liveScrollStartObserver: NSObjectProtocol?
        private var liveScrollObserver: NSObjectProtocol?
        private var liveScrollEndObserver: NSObjectProtocol?
        private var scrollWheelMonitor: Any?
        private var lastLiveScrollDistanceToBottom: CGFloat?

        init(
            onResolve: @escaping (NSScrollView) -> Void,
            onBoundsChange: @escaping (NSScrollView) -> Void,
            onUserScrollAwayFromBottom: @escaping (NSScrollView) -> Void
        ) {
            self.onResolve = onResolve
            self.onBoundsChange = onBoundsChange
            self.onUserScrollAwayFromBottom = onUserScrollAwayFromBottom
        }

        @MainActor
        deinit {
            detach()
        }

        func attach(to scrollView: NSScrollView) {
            guard self.scrollView !== scrollView else { return }
            detach()

            self.scrollView = scrollView
            self.attachedScrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let self, let scrollView else { return }
                    self.onBoundsChange(scrollView)
                }
            }
            liveScrollStartObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let self, let scrollView else { return }
                    self.lastLiveScrollDistanceToBottom = Self.distanceToBottom(of: scrollView)
                }
            }
            liveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                MainActor.assumeIsolated {
                    guard let self, let scrollView else { return }
                    self.lockIfUserMovedAwayFromBottom(scrollView)
                }
            }
            liveScrollEndObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.lastLiveScrollDistanceToBottom = nil
                }
            }
            // Local monitor is required for trackpad deltas when `didLiveScroll` does not fire; scope is this
            // scroll view’s window + hit-testing to the scroll view bounds (not global).
            scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak scrollView] event in
                guard let self, let scrollView else { return event }
                guard event.window === scrollView.window else { return event }

                let locationInScrollView = scrollView.convert(event.locationInWindow, from: nil)
                guard scrollView.bounds.contains(locationInScrollView) else { return event }

                let distanceBeforeScroll = Self.distanceToBottom(of: scrollView)
                Task { @MainActor [weak self, weak scrollView] in
                    guard let self, let scrollView, self.attachedScrollView === scrollView else { return }
                    let distanceAfterScroll = Self.distanceToBottom(of: scrollView)
                    if distanceAfterScroll > distanceBeforeScroll + 0.5 {
                        self.onUserScrollAwayFromBottom(scrollView)
                    }
                }
                return event
            }

            onResolve(scrollView)
            onBoundsChange(scrollView)
        }

        private func lockIfUserMovedAwayFromBottom(_ scrollView: NSScrollView) {
            let currentDistanceToBottom = Self.distanceToBottom(of: scrollView)
            defer {
                lastLiveScrollDistanceToBottom = currentDistanceToBottom
            }

            guard let lastLiveScrollDistanceToBottom else { return }
            if currentDistanceToBottom > lastLiveScrollDistanceToBottom + 0.5 {
                onUserScrollAwayFromBottom(scrollView)
            }
        }

        private static func distanceToBottom(of scrollView: NSScrollView) -> CGFloat {
            guard let documentView = scrollView.documentView else { return 0 }
            return max(0, documentView.frame.maxY - scrollView.contentView.bounds.maxY)
        }

        func detach() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            if let liveScrollStartObserver {
                NotificationCenter.default.removeObserver(liveScrollStartObserver)
            }
            if let liveScrollObserver {
                NotificationCenter.default.removeObserver(liveScrollObserver)
            }
            if let liveScrollEndObserver {
                NotificationCenter.default.removeObserver(liveScrollEndObserver)
            }
            if let scrollWheelMonitor {
                NSEvent.removeMonitor(scrollWheelMonitor)
            }
            boundsObserver = nil
            liveScrollStartObserver = nil
            liveScrollObserver = nil
            liveScrollEndObserver = nil
            scrollWheelMonitor = nil
            lastLiveScrollDistanceToBottom = nil
            scrollView = nil
            attachedScrollView = nil
        }
    }

    final class FinderView: NSView {
        private weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(frame: .zero)
            isHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                coordinator?.detach()
            } else {
                resolveIfNeeded()
            }
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            resolveIfNeeded()
        }

        func resolveIfNeeded() {
            guard window != nil, let scrollView = enclosingScrollView ?? locateNearbyScrollView() else {
                return
            }
            coordinator?.attach(to: scrollView)
        }

        private func locateNearbyScrollView() -> NSScrollView? {
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? NSScrollView {
                    return scrollView
                }
                for sibling in view.subviews where sibling !== self {
                    if let scrollView = Self.firstScrollView(in: sibling) {
                        return scrollView
                    }
                }
                ancestor = view.superview
            }
            if let windowContentView = window?.contentView {
                return Self.firstScrollView(in: windowContentView)
            }
            return nil
        }

        private static func firstScrollView(in view: NSView) -> NSScrollView? {
            if let scrollView = view as? NSScrollView {
                return scrollView
            }
            for subview in view.subviews {
                if let scrollView = firstScrollView(in: subview) {
                    return scrollView
                }
            }
            return nil
        }
    }
}
