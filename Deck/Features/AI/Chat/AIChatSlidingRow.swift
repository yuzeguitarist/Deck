// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A row that can be wider than its place. It is pushed sideways and swings back from beyond its ends.
/// The content watches what it shows by itself: handed a new one, it would drop what goes without a
/// fade.
struct AIChatSlidingRow<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context: Context) -> AIChatSlidingView<Content> {
        AIChatSlidingView(content)
    }

    func updateNSView(_ view: AIChatSlidingView<Content>, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AIChatSlidingView<Content>, context: Context) -> CGSize? {
        let needed = nsView.row.fittingSize
        return CGSize(width: proposal.width ?? needed.width, height: needed.height)
    }
}

/// The content in its full width, whatever room there is, which it tells when it changes.
struct AIChatSlidingContent<Content: View>: View {
    final class Watch {
        var onWidth: ((CGFloat) -> Void)?
    }

    let content: Content
    let watch: Watch

    var body: some View {
        content
            .fixedSize()
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { watch.onWidth?($0) }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// For checks, which do not know what is in it.
protocol AIChatSliding: NSView {
    var slide: AIChatSlide { get }
}

final class AIChatSlidingView<Content: View>: NSView, AIChatSliding {
    private(set) var slide = AIChatSlide()
    fileprivate let row: AIChatHostingView<AIChatSlidingContent<Content>>
    private let fade = CAGradientLayer()
    private var width: CGFloat = 0
    private var timer: AIChatFrameTimer?
    private var isSideways = false
    /// Whether fingers push the row. It does not swing back from under them.
    private var isHeld = false
    /// What the fingers leave of their speed is spent once the row swings.
    private var isSpent = false
    private var lastPush: TimeInterval = 0
    private var drag: TouchDrag?
    private var fingerDistance: CGFloat = 0

    /// How far the row runs out at its ends, which is the empty room it begins and ends with.
    private static var fadeWidth: CGFloat { AIChatMetrics.buttonInset }

    init(_ content: Content) {
        let watch = AIChatSlidingContent<Content>.Watch()
        row = AIChatHostingView(rootView: AIChatSlidingContent(content: content, watch: watch))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.mask = fade
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [0, 1, 1, 0].map { CGColor(gray: 0, alpha: $0) }
        // Its height is asked for.
        row.sizingOptions = [.intrinsicContentSize]
        watch.onWidth = { [weak self] in self?.contentChanged(to: $0) }
        addSubview(row)
        drag = TouchDrag(on: self, towards: { abs($0.width) > abs($0.height) }) { [weak self] in self?.follow($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    private func contentChanged(to new: CGFloat) {
        let isLonger = width > 0 && new > width + 1
        width = new
        slide.fit(new, in: bounds.width)
        // What is added comes into sight, and what was taken away leaves no gap.
        if isLonger, slide.limit > 0 { slide.goToEnd() } else if !isHeld { slide.release() }
        if slide.isSwinging { swing() }
        move()
    }

    override func layout() {
        super.layout()
        slide.fit(width, in: bounds.width)
        if !isHeld { slide.release() }
        if slide.isSwinging { swing() }
        move()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        if bounds.width > 0 {
            let edge = min(Self.fadeWidth / bounds.width, 0.5)
            fade.locations = [0, edge as NSNumber, 1 - edge as NSNumber, 1]
        }
        CATransaction.commit()
    }

    private func move() {
        let scale = window?.backingScaleFactor ?? 2
        // As wide as the place at least: what is taken away fades where it was.
        row.frame = CGRect(x: (-slide.offset * scale).rounded() / scale, y: 0, width: max(width, bounds.width), height: bounds.height)
    }

    private func swing() {
        guard !AIChatMotion.isReduced else {
            while slide.advance(by: 1.0 / 60) {}
            return
        }
        guard timer == nil else { return }
        timer = AIChatFrameTimer(in: self) { [weak self] elapsed in
            guard let self else { return false }
            let goesOn = self.slide.advance(by: elapsed)
            self.move()
            if !goesOn { self.timer = nil }
            return goesOn
        }
    }

    private func stop() {
        timer?.stop()
        timer = nil
        slide.hold()
    }

    override func scrollWheel(with event: NSEvent) {
        // The wheel of a mouse only says how far, without a beginning and an end.
        let isWheel = event.phase.isEmpty && event.momentumPhase.isEmpty
        if event.phase == .mayBegin || event.phase == .began || isWheel {
            // A gesture keeps the direction it began in.
            isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            isSpent = false
            if isSideways || event.phase == .mayBegin { stop() }
            isHeld = isSideways && event.phase == .began
            lastPush = event.timestamp - 1.0 / 60
        }
        let pause = event.timestamp - lastPush
        let isOver = event.phase == .ended || event.phase == .cancelled
        if isOver { isHeld = false }
        guard isSideways else {
            if isOver { release(after: pause) }
            nextResponder?.scrollWheel(with: event)
            return
        }
        guard event.momentumPhase.isEmpty || !isSpent else { return }
        // The end of a gesture comes without a distance and says nothing about its speed.
        if event.scrollingDeltaX != 0 {
            slide.push(by: -event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 12), in: min(max(pause, 1.0 / 240), 0.1))
            lastPush = event.timestamp
        }
        if isWheel || isOver || !event.momentumPhase.isEmpty { release(after: isOver ? pause : 0) }
        move()
    }

    /// Follows a finger, which comes without scroll events.
    private func follow(_ phase: TouchDrag.Phase) {
        let now = ProcessInfo.processInfo.systemUptime
        switch phase {
        case .began:
            stop()
            (isHeld, isSpent, fingerDistance, lastPush) = (true, false, 0, now - 1.0 / 60)
        case .moved(let distance):
            slide.push(by: fingerDistance - distance.width, in: min(max(now - lastPush, 1.0 / 240), 0.1))
            (fingerDistance, lastPush) = (distance.width, now)
            move()
        case .ended, .cancelled:
            isHeld = false
            release(after: now - lastPush)
        }
    }

    private func release(after pause: TimeInterval) {
        slide.release(after: pause)
        guard slide.isSwinging else { return }
        isSpent = true
        swing()
        move()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            isHeld = false
            stop()
        }
    }
}
