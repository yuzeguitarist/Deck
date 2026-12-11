// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

/// Calls back before every frame the screen shows, until told to stop.
final class AIChatFrameTimer: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    /// Gets the time since the frame before, and returns whether there is more to do.
    private let onFrame: (TimeInterval) -> Bool

    init(in view: NSView, onFrame: @escaping (TimeInterval) -> Bool) {
        self.onFrame = onFrame
        super.init()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = last.map { link.targetTimestamp - $0 } ?? link.duration
        last = link.targetTimestamp
        // After a hiccup it goes on from where it was instead of jumping ahead.
        if !onFrame(min(elapsed, 1.0 / 30)) { stop() }
    }

    func stop() {
        link?.invalidate()
        link = nil
    }
}

/// Whether things move in the chat window.
enum AIChatMotion {
    /// Set by checks instead of the system setting, so that their results are the same on every Mac.
    static var isReducedInCheck: Bool?

    static var isReduced: Bool { isReducedInCheck ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}
