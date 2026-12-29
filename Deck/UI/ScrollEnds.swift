// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// What a scrolling content does where bars lie over its upper and lower end. The blur belongs to the scroll
/// view, between the content and the scroll bars, so a scroll bar is never blurred.
struct ScrollEnds: Equatable {
    struct End: Equatable {
        /// How far from the edge the content comes to rest.
        var rest: CGFloat = 0
        /// How far from the edge the scroll bars end.
        var scrollers: CGFloat = 0
        /// The height over which the content is blurred. Zero where nothing or something else blurs it.
        var blur: CGFloat = 0
    }

    var top = End()
    var bottom = End()

    func apply(to scrollView: NSScrollView) {
        scrollView.automaticallyAdjustsContentInsets = false
        let insets = scrollView.contentInsets
        if insets.top != top.rest || insets.bottom != bottom.rest {
            scrollView.contentInsets = NSEdgeInsets(top: top.rest, left: 0, bottom: bottom.rest, right: 0)
        }
        // They count from the insets of the content.
        scrollView.scrollerInsets = NSEdgeInsets(top: top.scrollers - top.rest, left: 0, bottom: bottom.scrollers - bottom.rest, right: 0)
        let blur = scrollView.subviews.lazy.compactMap { $0 as? ScrollEndsBlur }.first ?? ScrollEndsBlur(in: scrollView)
        blur.heights = (top.blur, bottom.blur)
    }
}

/// Lies over the content of a scroll view and below its scroll bars.
final class ScrollEndsBlur: NSView {
    var heights: (top: CGFloat, bottom: CGFloat) = (0, 0) {
        didSet { needsLayout = heights != oldValue || needsLayout }
    }

    private let top = ProgressiveBlurView(edge: .top)
    private let bottom = ProgressiveBlurView(edge: .bottom)

    fileprivate init(in scrollView: NSScrollView) {
        super.init(frame: scrollView.bounds)
        addSubview(top)
        addSubview(bottom)
        scrollView.addSubview(self, positioned: .above, relativeTo: scrollView.contentView)
        // A scroll view resizes only its own parts, neither by masks nor by constraints.
        scrollView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(fill), name: NSView.frameDidChangeNotification, object: scrollView)
    }

    @objc private func fill() {
        frame = superview?.bounds ?? .zero
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        top.frame = NSRect(x: 0, y: bounds.height - heights.top, width: bounds.width, height: heights.top)
        bottom.frame = NSRect(x: 0, y: 0, width: bounds.width, height: heights.bottom)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
