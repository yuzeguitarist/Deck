// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        guard animated,
              !reduceMotion,
              let win = view.window else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            slideContainer.layer?.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }

        let offset = slideTranslation(for: win.frame)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        slideContainer.layer?.transform = offset
        CATransaction.commit()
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
        fade.duration = Const.showDuration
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
        guard let win = view.window else {
            completion?()
            return
        }

        let offset = slideTranslation(for: win.frame)

        if duration <= 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            slideContainer.layer?.transform = presented ? CATransform3DIdentity : offset
            CATransaction.commit()
            completion?()
            return
        }

        let fromTransform = presented ? offset : CATransform3DIdentity
        let toTransform = presented ? CATransform3DIdentity : offset

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        slideContainer.layer?.transform = fromTransform
        CATransaction.commit()

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: fromTransform)
        anim.toValue = NSValue(caTransform3D: toTransform)
        anim.duration = duration
        anim.timingFunction = Self.slideTimingFunction(presented: presented)
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.slideContainer.layer?.transform = toTransform
            self.slideContainer.layer?.removeAllAnimations()
            CATransaction.commit()
            completion?()
        }
        slideContainer.layer?.add(anim, forKey: "slideTransition")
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

    private static func slideTimingFunction(presented: Bool) -> CAMediaTimingFunction {
        if presented {
            return CAMediaTimingFunction(controlPoints: 0.16, 0.82, 0.18, 1.0)
        }
        return CAMediaTimingFunction(controlPoints: 0.42, 0.0, 0.58, 1.0)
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
