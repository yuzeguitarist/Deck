// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

/// How much of the room for the bar below the cards is in use, from 0 to 1. It changes with every frame, and the
/// cards follow it as they follow the panel's height while that is dragged.
@MainActor
@Observable
final class PanelBarSpace: NSObject {
    private(set) var share: CGFloat = 1
    @ObservationIgnored private var goal: CGFloat = 1
    @ObservationIgnored private var start: (share: CGFloat, time: CFTimeInterval)?
    @ObservationIgnored private var link: CADisplayLink?

    private static let duration: CFTimeInterval = 0.32

    func set(isNeeded: Bool, on screen: NSScreen?) {
        let goal: CGFloat = isNeeded ? 1 : 0
        guard goal != self.goal else { return }
        self.goal = goal
        guard let screen, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finish()
            return
        }
        start = (share, CACurrentMediaTime())
        guard link == nil else { return }
        let link = screen.displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let start else { return finish() }
        let progress = min(1, max(0, (link.targetTimestamp - start.time) / Self.duration))
        guard progress < 1 else { return finish() }
        // Sets off at once and settles softly.
        let eased = 1 - pow(1 - progress, 3)
        share = start.share + (goal - start.share) * eased
    }

    private func finish() {
        link?.invalidate()
        link = nil
        start = nil
        share = goal
    }
}
