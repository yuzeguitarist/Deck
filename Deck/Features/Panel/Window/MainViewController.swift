// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class MainViewController: NSViewController {
    private(set) var isPresented: Bool = false
    let backdropLuminanceMonitor = PanelBackdropLuminanceMonitor()
    
    private let slideContainer: NSView = MainViewController.makeSlideContainer()
    private let geometryHost = PanelGeometryHostView()
    private var geometryLeadingConstraint: NSLayoutConstraint?
    private var geometryTrailingConstraint: NSLayoutConstraint?
    private var geometryTopConstraint: NSLayoutConstraint?
    private var geometryBottomConstraint: NSLayoutConstraint?
    
    private var hostingView: NSHostingView<DeckContentView>?

    #if DEBUG
    var reduceMotionOverride: Bool?
    #endif

    private var reduceMotion: Bool {
        #if DEBUG
        if let reduceMotionOverride { return reduceMotionOverride }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// A pinned panel stays open behind the keyboard, and its cards can be dragged without a click first.
    private final class PanelHostingView: NSHostingView<DeckContentView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            layer?.removeAnimation(forKey: "transition")
        }
    }

    private static func makeHostingView() -> NSHostingView<DeckContentView> {
        let v = PanelHostingView(rootView: DeckContentView())
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.clear.cgColor
        v.layer?.contentsFormat = .RGBA8Uint
        v.layer?.drawsAsynchronously = false
        return v
    }
    
    override func loadView() {
        view = NSView()
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.masksToBounds = false
        view.layer?.cornerRadius = 0
        
        view.addSubview(slideContainer)
        NSLayoutConstraint.activate([
            slideContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            slideContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            slideContainer.topAnchor.constraint(equalTo: view.topAnchor),
            slideContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        
        slideContainer.addSubview(geometryHost)
        let leading = geometryHost.leadingAnchor.constraint(equalTo: slideContainer.leadingAnchor)
        let trailing = geometryHost.trailingAnchor.constraint(equalTo: slideContainer.trailingAnchor)
        let top = geometryHost.topAnchor.constraint(equalTo: slideContainer.topAnchor)
        let bottom = geometryHost.bottomAnchor.constraint(equalTo: slideContainer.bottomAnchor)
        geometryLeadingConstraint = leading
        geometryTrailingConstraint = trailing
        geometryTopConstraint = top
        geometryBottomConstraint = bottom
        NSLayoutConstraint.activate([leading, trailing, top, bottom])
    }
    
    /// Calls `completion` when the panel can be used, while the last part of its way still follows, or when it is
    /// out of sight.
    func setPresented(_ presented: Bool, animated: Bool, completion: (() -> Void)? = nil) {
        guard presented != isPresented else {
            completion?()
            return
        }
        
        isPresented = presented
        // Respect Reduce Motion: skip slide animation when enabled.
        let duration: CFTimeInterval = (animated && !reduceMotion)
            ? (presented ? Const.showDuration : Const.hideDuration)
            : 0
        let store = DeckDataStore.shared
        guard presented, duration > 0, store.isPreparingInitialPresentation else {
            animateSlide(presented: presented, duration: duration, completion: completion)
            return
        }

        // On a cold open let the first page join the slide, up to one display refresh.
        // A slow store must still be able to show its loading state.
        var started = false
        let start: @MainActor @Sendable () -> Void = { [weak self] in
            guard !started else { return }
            started = true
            self?.animateSlide(presented: true, duration: duration, completion: completion)
        }
        withObservationTracking {
            _ = store.isPreparingInitialPresentation
        } onChange: {
            DispatchQueue.main.async { start() }
        }
        let refreshRate = view.window?.screen?.maximumFramesPerSecond ?? 60
        DispatchQueue.main.asyncAfter(deadline: .now() + 1 / Double(max(60, refreshRate))) { start() }
    }
    
    /// Pre-set the slide container to its off-screen transform so the content
    /// is visually hidden when the window becomes visible via orderFront.
    func prepareForPresentationAnimation(animated: Bool) {
        guard !isPresented, let win = view.window else { return }
        moveSlideContainer(to: animated && !reduceMotion ? slideTranslation(for: win.frame) : CATransform3DIdentity)
    }

    /// Insets the real rounded panel inside a slightly larger transparent animation host.
    ///
    /// The extra host gutter lets the slide animation clip against the screen edge
    /// instead of a smaller artificial window rect, so the rounded panel moves as one
    /// complete surface during both presentation and dismissal.
    func updatePanelContentInsets(_ insets: NSEdgeInsets) {
        loadViewIfNeeded()
        geometryLeadingConstraint?.constant = insets.left
        geometryTrailingConstraint?.constant = -insets.right
        geometryTopConstraint?.constant = insets.top
        geometryBottomConstraint?.constant = -insets.bottom
        view.layoutSubtreeIfNeeded()
    }

    func startBackdropLuminanceMonitoring(onLumaChange: @escaping (Double) -> Void) {
        loadViewIfNeeded()
        // WindowServer composites the probe too. Keep it inside the same rounded, sliding surface as the glass.
        guard let layer = geometryHost.layer else { return }
        backdropLuminanceMonitor.start(in: layer, onLumaChange: onLumaChange)
    }

    func stopBackdropLuminanceMonitoring() {
        backdropLuminanceMonitor.stop()
        geometryHost.layer?.removeAnimation(forKey: "transition")
    }

    func transitionBackdropAppearance() {
        guard isPresented, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.24
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        geometryHost.layer?.add(fade, forKey: "transition")
    }

    /// Removes AppKit/SwiftUI's implicit 0.6s `CATransition` attached to `NSHostingView`'s
    /// backing layer on appearance changes so glass, toolbar items, and cards switch atomically.
    func stripAppearanceTransitionAnimations() {
        func strip(_ layer: CALayer?) {
            guard let layer else { return }
            layer.removeAnimation(forKey: "transition")
        }
        strip(hostingView?.layer)
        strip(hostingView?.superview?.layer)
        strip(geometryHost.layer)
        strip(slideContainer.layer)
        strip(view.layer)
        if let sublayers = geometryHost.layer?.sublayers {
            for sub in sublayers {
                strip(sub)
                if let nested = sub.sublayers {
                    for child in nested {
                        strip(child)
                    }
                }
            }
        }
    }

    // MARK: - Slide Animation (CALayer transform)

    private func animateSlide(presented: Bool, duration: CFTimeInterval, completion: (() -> Void)?) {
        if presented {
            installHostingView()
        }
        guard let win = view.window, let layer = slideContainer.layer else {
            completion?()
            return
        }

        let offset = slideTranslation(for: win.frame)
        let (start, goal) = presented ? (offset, CATransform3DIdentity) : (CATransform3DIdentity, offset)
        guard duration > 0 else {
            moveSlideContainer(to: goal)
            completion?()
            return
        }

        // The container stands in its place, and slides are added to it. A panel that is closed while it still comes in
        // has two of them, so it slows down before it turns around.
        let slide = Self.makeSlide(presented: presented, duration: duration)
        slide.keyPath = "transform"
        slide.isAdditive = true
        slide.fromValue = start
        slide.toValue = goal
        slide.fillMode = .both
        // The exit keeps the panel out of sight until the next entrance.
        slide.isRemovedOnCompletion = presented
        // Moves nothing. Core Animation counts from the first picture, however long that takes to draw.
        let clock = CABasicAnimation()
        clock.duration = duration

        // All in one transaction, so no picture shows the panel in its place before its slide. And each under a name of
        // its own: without one, the window server takes a new slide for the last one, which is over already.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DIdentity
        layer.add(slide, forKey: UUID().uuidString)
        CATransaction.begin()
        CATransaction.setCompletionBlock { completion?() }
        layer.add(clock, forKey: UUID().uuidString)
        CATransaction.commit()
        CATransaction.commit()
    }

    private static func makeSlide(presented: Bool, duration: CFTimeInterval) -> CABasicAnimation {
        guard presented else {
            let exit = CABasicAnimation()
            exit.duration = duration
            exit.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return exit
        }
        // Gathers speed and settles without a bounce, slowly enough for the eye to follow so large a surface.
        let entrance = CASpringAnimation(perceptualDuration: 0.2, bounce: 0)
        entrance.duration = entrance.settlingDuration
        return entrance
    }

    /// Puts the slide container there at once and ends its slides.
    private func moveSlideContainer(to transform: CATransform3D) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        slideContainer.layer?.removeAllAnimations()
        slideContainer.layer?.transform = transform
        CATransaction.commit()
    }

    private func slideTranslation(for frame: NSRect) -> CATransform3D {
        if DeckViewModel.shared.layoutMode == .vertical {
            let dx = DeckViewModel.shared.verticalPanelSide == .left
                ? -frame.width : frame.width
            return CATransform3DMakeTranslation(dx, 0, 0)
        } else {
            return CATransform3DMakeTranslation(0, -frame.height, 0)
        }
    }

    private static func makeSlideContainer() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.clear.cgColor
        return v
    }

    private func installHostingView() {
        CardSurfacePool.shared.reopen()
        CardTextSurfacePool.shared.reopen()
        let host = hostingView ?? Self.makeHostingView()
        hostingView = host
        geometryHost.installContentView(host)
    }

    func releasePanelContentForMemory() {
        guard !isPresented else { return }
        backdropLuminanceMonitor.stop()
        geometryHost.uninstallContentView()
        hostingView = nil
    }
}
