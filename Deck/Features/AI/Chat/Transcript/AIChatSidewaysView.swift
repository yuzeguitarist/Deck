// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// A text whose lines are not broken to the width of the conversation.
protocol AIChatWideText: AIChatTextView {
    /// The size of all of it, when there is room for `width`.
    func size(in width: CGFloat) -> CGSize
}

/// Shows a wide text and scrolls it sideways; every other scroll is for the conversation around it.
final class AIChatSidewaysView<Text: AIChatWideText>: NSScrollView {
    let textView: Text
    /// Empty room on both sides of the text and below it, where the scroll bar stands.
    private let margin: CGSize
    private var content = CGSize.zero
    private var isSideways = false
    private let fade = CAGradientLayer()
    private var lastFadeState: (left: Bool, right: Bool, width: CGFloat)?

    /// What a text without room below it gets for the scroll bar.
    private static var barRoom: CGFloat { 6 }

    init(_ textView: Text, margin: CGSize = .zero) {
        self.textView = textView
        self.margin = margin
        super.init(frame: .zero)
        textView.start.x = margin.width
        drawsBackground = false
        horizontalScroller = AIChatScrollBar(isHorizontal: true)
        hasHorizontalScroller = true
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        // Clear of the round corners.
        scrollerInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        documentView = textView
        wantsLayer = true
        layer?.drawsAsynchronously = false
        layer?.contentsFormat = .RGBA8Uint
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    /// The size of the whole text, when there is room for `width`.
    func size(in width: CGFloat) -> CGSize {
        var size = textView.size(in: width - margin.width * 2)
        size.width += margin.width * 2
        size.height += margin.height
        if margin.height == 0, size.width > width + 1 { size.height += Self.barRoom }
        if size != content {
            content = size
            needsLayout = true
        }
        return size
    }

    override func layout() {
        super.layout()
        let frame = NSRect(x: 0, y: 0, width: max(content.width, contentView.bounds.width), height: content.height)
        if textView.frame != frame { textView.frame = frame }
        if textView.visibleRect.height > 0.5 {
            textView.needsDisplay = true
            textView.layer?.setNeedsDisplay()
        }
        updateFade()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        updateFade()
    }

    /// A line that goes on beyond an edge runs out there, so that it does not look as if it ended.
    private func updateFade() {
        let visible = contentView.bounds
        let left = visible.minX > 1
        let right = textView.frame.width - visible.maxX > 1
        let width = bounds.width
        if let prev = lastFadeState, prev.left == left, prev.right == right, abs(prev.width - width) < 0.5 {
            return
        }
        lastFadeState = (left, right, width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if left || right, width > 0 {
            let edge = min(28 / width, 0.5)
            fade.frame = bounds
            fade.locations = [0, edge as NSNumber, 1 - edge as NSNumber, 1]
            fade.colors = [left ? 0 : 1, 1, 1, right ? 0 : 1].map { CGColor(gray: 0, alpha: $0) }
            layer?.mask = fade
        } else {
            layer?.mask = nil
        }
        CATransaction.commit()
    }

    override func scrollWheel(with event: NSEvent) {
        // A gesture keeps the direction it began in.
        if event.phase == .began || event.phase == .mayBegin || event.phase.isEmpty && event.momentumPhase.isEmpty {
            isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && textView.frame.width > contentView.bounds.width + 1
        }
        if isSideways {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}
