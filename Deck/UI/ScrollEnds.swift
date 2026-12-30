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
        /// How much of the blur reaches beyond where the content comes to rest. That part comes in with the
        /// content that scrolls below the bar, so what is at rest stays sharp.
        var blurBeyondRest: CGFloat = 0
    }

    var top = End()
    var bottom = End()
    /// Whether the content also vanishes towards the edges, as in the system's soft edges. Pictures and icons
    /// leave spots of color under a bar when they are only blurred.
    var fades = false

    func apply(to scrollView: NSScrollView) {
        scrollView.automaticallyAdjustsContentInsets = false
        let insets = scrollView.contentInsets
        if insets.top != top.rest || insets.bottom != bottom.rest {
            scrollView.contentInsets = NSEdgeInsets(top: top.rest, left: 0, bottom: bottom.rest, right: 0)
        }
        // They count from the insets of the content.
        scrollView.scrollerInsets = NSEdgeInsets(top: top.scrollers - top.rest, left: 0, bottom: bottom.scrollers - bottom.rest, right: 0)
        let blur = scrollView.subviews.lazy.compactMap { $0 as? ScrollEndsBlur }.first ?? ScrollEndsBlur(in: scrollView)
        blur.ends = self
        blur.needsLayout = true
    }
}

/// Lies over the content of a scroll view and below its scroll bars.
final class ScrollEndsBlur: NSView {
    fileprivate var ends = ScrollEnds()

    private let top = ProgressiveBlurView(edge: .top)
    private let bottom = ProgressiveBlurView(edge: .bottom)
    private let fade = CAGradientLayer()

    fileprivate init(in scrollView: NSScrollView) {
        super.init(frame: scrollView.bounds)
        addSubview(top)
        addSubview(bottom)
        scrollView.addSubview(self, positioned: .above, relativeTo: scrollView.contentView)
        // A scroll view resizes only its own parts, neither by masks nor by constraints.
        scrollView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(fill), name: NSView.frameDidChangeNotification, object: scrollView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(follow), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @objc private func fill() {
        frame = superview?.bounds ?? .zero
    }

    @objc private func follow() {
        guard ends.top.blurBeyondRest > 0 || ends.bottom.blurBeyondRest > 0 else { return }
        needsLayout = true
    }

    /// How far the content reaches beyond where it rests at either end.
    private var scrolledPast: (top: CGFloat, bottom: CGFloat) {
        guard let clip = (superview as? NSScrollView)?.contentView else { return (0, 0) }
        let document = clip.documentRect
        let (low, high) = (clip.bounds.minY - document.minY, document.maxY - clip.bounds.maxY)
        return clip.isFlipped ? (low + ends.top.rest, high + ends.bottom.rest) : (high + ends.top.rest, low + ends.bottom.rest)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        let past = scrolledPast
        func reach(of end: ScrollEnds.End, past: CGFloat) -> CGFloat {
            end.blur - end.blurBeyondRest + min(max(past, 0), end.blurBeyondRest)
        }
        // They keep their heights and move in from outside.
        let (above, below) = (reach(of: ends.top, past: past.top), reach(of: ends.bottom, past: past.bottom))
        top.frame = NSRect(x: 0, y: bounds.height - above, width: bounds.width, height: ends.top.blur)
        bottom.frame = NSRect(x: 0, y: below - ends.bottom.blur, width: bounds.width, height: ends.bottom.blur)
        layoutFade(above: above, below: below)
    }

    private func layoutFade(above: CGFloat, below: CGFloat) {
        guard let layer = superview?.layer, ends.fades, bounds.height > above + below else {
            superview?.layer?.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let steps = (0...8).map { CGFloat($0) / 8 }
        let ease = { (way: CGFloat) in NSColor(white: 0, alpha: way * way * (3 - 2 * way)).cgColor }
        // From the top of the screen to the bottom.
        let isDownwards = layer.contentsAreFlipped()
        fade.startPoint = CGPoint(x: 0.5, y: isDownwards ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: isDownwards ? 1 : 0)
        fade.colors = steps.map(ease) + steps.reversed().map(ease)
        fade.locations = (steps.map { $0 * above / bounds.height } + steps.reversed().map { 1 - $0 * below / bounds.height }).map { $0 as NSNumber }
        fade.frame = layer.bounds
        layer.mask = fade
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
