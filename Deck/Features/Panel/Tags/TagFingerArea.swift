// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore
import SwiftUI

/// Lies behind the row of tags. A finger that rests on it takes the glass of the selection and slides it along, and the
/// row scrolls when it comes to an end. A finger that sets out at once scrolls, and never does both.
struct TagFingerArea: NSViewRepresentable {
    /// The places count from the start of the row.
    enum Phase {
        case held(at: CGFloat, visible: ClosedRange<CGFloat>)
        case left
        case lost
    }

    let isEnabled: Bool
    let onFinger: (Phase) -> Void

    func makeNSView(context: Context) -> Area { Area() }

    func updateNSView(_ area: Area, context: Context) {
        area.isEnabled = isEnabled
        area.onFinger = onFinger
    }

    final class Area: NSView {
        /// Longer than a tap.
        private static let rest: TimeInterval = 0.18
        /// How much longer a finger rests until the menu of the tag opens.
        private static let restForMenu: Duration = .milliseconds(520)
        private static let slip: CGFloat = 8
        /// So close to an end of the row a finger scrolls it, the faster the closer, in points and points per second.
        private static let scrollZone: CGFloat = 48
        private static let scrollSpeed: CGFloat = 640

        var isEnabled = true
        var onFinger: (Phase) -> Void = { _ in }
        private var drag: TouchDrag?
        private var hasGlass = false
        private var hasSlid = false
        private var waiting: Task<Void, Never>?
        private var link: CADisplayLink?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            letGo(.lost)
            drag = window?.contentView.map { content in
                TouchDrag(on: content, afterResting: Self.rest, isExclusive: true, from: { [weak self] place in
                    self.map { $0.isEnabled && $0.shows(place) } ?? false
                }) { [weak self] in self?.follow($0) }
            }
        }

        private func follow(_ phase: TouchDrag.Phase) {
            switch phase {
            case .began:
                (hasGlass, hasSlid) = (true, false)
                waiting = Task { [weak self] in
                    try? await Task.sleep(for: Self.restForMenu)
                    if !Task.isCancelled { self?.openMenu() }
                }
            case .moved(let distance):
                guard hasGlass else { return }
                if !hasSlid, abs(distance.width) > Self.slip {
                    hasSlid = true
                    waiting?.cancel()
                    link = displayLink(target: self, selector: #selector(scrollAtEnds))
                    link?.add(to: .main, forMode: .common)
                }
                tell()
            case .ended: letGo(.left)
            case .cancelled: letGo(.lost)
            }
        }

        /// From here on the finger belongs to the menu, if the tag has one.
        private func openMenu() {
            guard hasGlass, let window, let drag, TagChipContextMenuHostView.openMenu(at: drag.start, in: window) else { return }
            letGo(.lost)
        }

        private func letGo(_ phase: Phase) {
            waiting?.cancel()
            link?.invalidate()
            (waiting, link) = (nil, nil)
            guard hasGlass else { return }
            hasGlass = false
            onFinger(phase)
        }

        private func tell() {
            guard let window, let drag, let clip = enclosingScrollView?.contentView else { return }
            let place = convert(window.convertPoint(fromScreen: drag.placeOnScreen), from: nil).x
            let visible = convert(clip.bounds, from: clip)
            onFinger(.held(at: place, visible: visible.minX...visible.maxX))
        }

        @objc private func scrollAtEnds(_ link: CADisplayLink) {
            guard let window, let drag, let scrollView = enclosingScrollView, let row = scrollView.documentView else { return }
            let clip = scrollView.contentView
            let place = scrollView.convert(window.convertPoint(fromScreen: drag.placeOnScreen), from: nil).x
            let toStart = min(1, max(0, (Self.scrollZone - place) / Self.scrollZone))
            let toEnd = min(1, max(0, (place - scrollView.bounds.width + Self.scrollZone) / Self.scrollZone))
            let step = (toEnd - toStart) * Self.scrollSpeed * (link.targetTimestamp - link.timestamp)
            let goal = min(max(clip.bounds.minX + step, 0), max(0, row.frame.width - clip.bounds.width))
            guard step != 0, goal != clip.bounds.minX else { return }
            clip.scroll(to: NSPoint(x: goal, y: clip.bounds.minY))
            scrollView.reflectScrolledClipView(clip)
            tell()
        }
    }
}
