// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

/// Deck's icon on its way to another window: a small window that moves with every frame of the display.
@MainActor
final class IconFlight: NSObject {
    /// Room for the shadow.
    private static let margin: CGFloat = 44

    let window: NSPanel
    private let icon = CALayer()
    private let start: CGRect
    private var path: IconFlightPath?
    private var begin: CFTimeInterval = 0
    private var link: CADisplayLink?
    private var onArrival: CheckedContinuation<Void, Never>?

    /// The icon waits at `start`, over the same icon of the window there. That window may be covered or put away before the flight.
    init(from start: CGRect, like guide: NSPanel) {
        self.start = start
        window = NSPanel(
            contentRect: start.insetBy(dx: -Self.margin, dy: -Self.margin), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        super.init()
        window.level = guide.level
        window.collectionBehavior = guide.collectionBehavior
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let view = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
        view.wantsLayer = true
        window.contentView = view
        let isDark = guide.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        icon.contents = AppIconView.loadImage(isDark: isDark)
        icon.contentsGravity = .resizeAspect
        icon.minificationFilter = .trilinear
        icon.shadowColor = .black
        icon.shadowRadius = 14
        icon.shadowOffset = CGSize(width: 0, height: -10)
        view.layer?.addSublayer(icon)
        show(IconFlightPath.Pose(center: CGPoint(x: start.midX, y: start.midY), side: start.width, height: 0))
        window.orderFrontRegardless()
    }

    func duration(to end: CGRect) -> Double {
        IconFlightPath(start: start, end: end).duration
    }

    /// Returns when the icon is in its place. The window there has to show the same icon then; this one fades.
    func fly(to end: CGRect) async {
        guard let view = window.contentView else { return }
        let path = IconFlightPath(start: start, end: end)
        self.path = path
        begin = 0
        window.orderFrontRegardless()
        let link = view.displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
        // A display that sleeps has no frames.
        DispatchQueue.main.asyncAfter(deadline: .now() + path.duration + 0.5) { [weak self] in self?.finish() }
        await withCheckedContinuation { onArrival = $0 }
    }

    func leave() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            window.animator().alphaValue = 0
        } completionHandler: { [window] in
            MainActor.assumeIsolated { window.orderOut(nil) }
        }
    }

    /// Until it flies.
    func hide() {
        window.orderOut(nil)
    }

    func cancel() {
        finish()
        window.orderOut(nil)
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let path else { return }
        // The time of the first frame that is shown, so that nothing before it is skipped.
        if begin == 0 { begin = link.targetTimestamp }
        let time = link.targetTimestamp - begin
        show(path.pose(after: min(time, path.duration)))
        if time >= path.duration { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        onArrival?.resume()
        onArrival = nil
    }

    private func show(_ pose: IconFlightPath.Pose) {
        let size = window.frame.size
        let origin = CGPoint(x: pose.center.x - size.width / 2, y: pose.center.y - size.height / 2)
        // A window stands on whole points; the icon makes up for the rest.
        let place = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        icon.position = CGPoint(x: size.width / 2 + origin.x - place.x, y: size.height / 2 + origin.y - place.y)
        icon.bounds = CGRect(x: 0, y: 0, width: pose.side, height: pose.side)
        icon.shadowOpacity = Float(pose.height * 0.3)
        CATransaction.commit()
        window.setFrameOrigin(place)
    }
}
