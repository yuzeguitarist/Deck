// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore
import SwiftUI

/// Breaks `CADisplayLink`'s strong retain on its target.
@MainActor
private final class HUDDisplayLinkProxy: NSObject {
    weak var owner: PasteQueueHUDWindowAnimator?

    @objc func tick(_ link: CADisplayLink) {
        owner?.step(link)
    }
}

/// Drives bottom-anchored upward growth, entrance, and dismissal at 60/120Hz with 0.0 idle wakeups.
@MainActor
final class PasteQueueHUDWindowAnimator {
    private weak var window: NSWindow?
    private let onScaleChanged: @MainActor (CGFloat) -> Void
    /// Mutated exclusively on `@MainActor`; marked `nonisolated(unsafe)` so Swift 6 `deinit` can invalidate safely.
    private nonisolated(unsafe) var displayLink: CADisplayLink?
    private let proxy = HUDDisplayLinkProxy()

    /// Logical persisted/default bottom-left anchor before top-edge clamping.
    var anchorOrigin: CGPoint = .zero
    private var cachedVisibleScreens: [CGRect] = []
    private var isUserDragging = false
    private var lastReportedScale: Double = 1.0

    // Live spring states (continuous across mid-flight interruptions)
    private var currentHeight: Double = PasteQueueHUDMetrics.emptyReadyHeight
    private var targetHeight: Double = PasteQueueHUDMetrics.emptyReadyHeight
    private var heightVelocity: Double = 0
    private var activeHeightSpring: Spring = PasteQueueHUDMotion.windowResizeSpring

    private var currentYOffset: Double = 0
    private var targetYOffset: Double = 0
    private var yOffsetVelocity: Double = 0

    private var currentScale: Double = 1.0
    private var targetScale: Double = 1.0
    private var scaleVelocity: Double = 0

    // Linear-to-eased alpha & dismissal channels
    private var alphaStart: Double = 1.0
    private var alphaTarget: Double = 1.0
    private var alphaElapsed: TimeInterval = 0
    private var alphaDuration: TimeInterval = 0
    private var dismissStartScale: Double = 1.0
    private var dismissStartYOffset: Double = 0.0
    private var reduceMotionFadeGeneration: UInt64 = 0

    private(set) var isDismissing = false
    private var onDismissComplete: (() -> Void)?
    private var lastTimestamp: CFTimeInterval = 0

    // Rapid-fire cadence detector (tightens resize spring during 4–5/sec bursts)
    private var recentResizeTimestamps: [CFTimeInterval] = []

    init(window: NSWindow, onScaleChanged: @escaping @MainActor (CGFloat) -> Void) {
        self.window = window
        self.onScaleChanged = onScaleChanged
        self.proxy.owner = self
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: - Entrance

    func present(state: PasteQueueHUDDisplayState, anchor: CGPoint) {
        guard let window else { return }
        let wasDismissing = isDismissing
        isDismissing = false
        onDismissComplete = nil
        reduceMotionFadeGeneration &+= 1
        anchorOrigin = anchor
        cachedVisibleScreens = NSScreen.screens.map(\.visibleFrame)

        let targetH = Double(PasteQueueHUDMetrics.height(for: state))

        #if DEBUG
        if MemOptIsolation.isActive {
            snapImmediately(height: targetH, alpha: 1.0, scale: 1.0, yOffset: 0)
            window.orderFront(nil)
            return
        }
        #endif

        if PasteQueueHUDMotion.shouldReduceMotion {
            // Reduce Motion: ZERO CADisplayLink, ZERO spatial travel/scale — lightweight AppKit opacity fade only.
            if wasDismissing && window.isVisible {
                // Interrupted mid-dismissal: preserve live alpha instead of flashing abruptly to 0.
                snapFramePreservingAlpha(height: targetH)
            } else {
                snapImmediately(height: targetH, alpha: 0.0, scale: 1.0, yOffset: 0)
                window.orderFront(nil)
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = PasteQueueHUDMotion.reduceMotionEntranceDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1.0
            }
            return
        }

        if wasDismissing && window.isVisible {
            // Interrupted mid-dismissal: smoothly reverse from live state without flashing.
            targetHeight = targetH
            activeHeightSpring = PasteQueueHUDMotion.windowEntranceSpring
            targetYOffset = 0
            targetScale = 1.0
            startAlphaRamp(from: Double(window.alphaValue), to: 1.0, duration: PasteQueueHUDMotion.entranceAlphaDuration)
            ensureDisplayLink()
            return
        }

        // Fresh entrance from anchored bottom corner
        currentHeight = targetH
        targetHeight = targetH
        heightVelocity = 0
        activeHeightSpring = PasteQueueHUDMotion.windowEntranceSpring

        currentYOffset = -PasteQueueHUDMotion.entranceRisePoints
        targetYOffset = 0
        yOffsetVelocity = 0

        currentScale = PasteQueueHUDMotion.entranceStartScale
        targetScale = 1.0
        scaleVelocity = 0

        applyFrameAndVisuals(height: currentHeight, yOffset: currentYOffset, scale: currentScale, alpha: 0.0)
        window.orderFront(nil)
        window.invalidateShadow()

        startAlphaRamp(from: 0.0, to: 1.0, duration: PasteQueueHUDMotion.entranceAlphaDuration)
        ensureDisplayLink()
    }

    // MARK: - Upward Growth / Shrink

    func resize(to state: PasteQueueHUDDisplayState) {
        guard let window else { return }
        let newH = Double(PasteQueueHUDMetrics.height(for: state))
        guard abs(newH - targetHeight) > 0.5 || abs(newH - currentHeight) > 0.5 else { return }

        cachedVisibleScreens = NSScreen.screens.map(\.visibleFrame)

        if PasteQueueHUDMotion.shouldReduceMotion || !window.isVisible {
            if !window.isVisible {
                snapImmediately(height: newH, alpha: 1.0, scale: 1.0, yOffset: 0)
            } else if !isDismissing {
                // Preserve any in-flight Reduce Motion entrance alpha fade instead of freezing window.alphaValue.
                snapFramePreservingAlpha(height: newH)
            } else {
                targetHeight = newH
            }
            return
        }

        if isUserDragging {
            targetHeight = newH
            return
        }

        let now = CACurrentMediaTime()
        recentResizeTimestamps = recentResizeTimestamps.filter { now - $0 < 0.30 }
        recentResizeTimestamps.append(now)

        activeHeightSpring = recentResizeTimestamps.count >= 2
            ? PasteQueueHUDMotion.windowResizeRapidSpring
            : PasteQueueHUDMotion.windowResizeSpring
        targetHeight = newH
        ensureDisplayLink()
    }

    // MARK: - Dismissal

    func dismiss(style: PasteQueueHUDDismissalStyle, completion: @escaping @MainActor () -> Void) {
        guard let window else {
            completion()
            return
        }

        #if DEBUG
        if MemOptIsolation.isActive {
            stopDisplayLink()
            isDismissing = false
            onDismissComplete = nil
            window.orderOut(nil)
            snapImmediately(height: targetHeight, alpha: 1.0, scale: 1.0, yOffset: 0)
            completion()
            return
        }
        #endif

        if style == .immediate || !window.isVisible {
            stopDisplayLink()
            isDismissing = false
            onDismissComplete = nil
            window.orderOut(nil)
            snapImmediately(height: targetHeight, alpha: 1.0, scale: 1.0, yOffset: 0)
            completion()
            return
        }

        isDismissing = true
        onDismissComplete = completion
        cachedVisibleScreens = NSScreen.screens.map(\.visibleFrame)

        if PasteQueueHUDMotion.shouldReduceMotion {
            // Reduce Motion: ZERO CADisplayLink, ZERO scale/drop — clean AppKit opacity fade only.
            stopDisplayLink()
            reduceMotionFadeGeneration &+= 1
            let generation = reduceMotionFadeGeneration
            let duration = style == .completedDone
                ? PasteQueueHUDMotion.reduceMotionDoneDismissDuration
                : PasteQueueHUDMotion.reduceMotionEarlyDismissDuration
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.isDismissing, self.reduceMotionFadeGeneration == generation else { return }
                    self.isDismissing = false
                    self.window?.orderOut(nil)
                    self.snapImmediately(height: self.targetHeight, alpha: 1.0, scale: 1.0, yOffset: 0)
                    let done = self.onDismissComplete
                    self.onDismissComplete = nil
                    done?()
                }
            })
            return
        }

        dismissStartScale = currentScale
        dismissStartYOffset = currentYOffset
        switch style {
        case .completedDone:
            targetScale = PasteQueueHUDMotion.doneDismissEndScale
            targetYOffset = -PasteQueueHUDMotion.doneDismissDropPoints
            startAlphaRamp(from: Double(window.alphaValue), to: 0.0, duration: PasteQueueHUDMotion.doneDismissDuration)
        case .earlyManual:
            targetScale = PasteQueueHUDMotion.earlyDismissEndScale
            targetYOffset = 0
            startAlphaRamp(from: Double(window.alphaValue), to: 0.0, duration: PasteQueueHUDMotion.earlyDismissDuration)
        case .immediate:
            break
        }
        ensureDisplayLink()
    }

    /// Pauses animator frame writes while the pointer is actively dragging the HUD window.
    func beginUserDrag() {
        isUserDragging = true
    }

    /// Updates the persisted anchor live during a user drag without fighting pointer movement.
    func syncAfterDrag(origin: CGPoint) {
        anchorOrigin = origin
        cachedVisibleScreens = NSScreen.screens.map(\.visibleFrame)
    }

    /// Resumes animator control once a user drag finishes or cancels, reconciling any queued resize.
    func endUserDrag(origin: CGPoint) {
        isUserDragging = false
        anchorOrigin = origin
        cachedVisibleScreens = NSScreen.screens.map(\.visibleFrame)
        guard let window, window.isVisible, !isDismissing else { return }
        if abs(window.frame.height - targetHeight) > 0.5 || abs(currentHeight - targetHeight) > 0.5 {
            if PasteQueueHUDMotion.shouldReduceMotion || abs(currentHeight - targetHeight) <= 0.5 {
                snapFramePreservingAlpha(height: targetHeight)
            } else {
                ensureDisplayLink()
            }
        }
    }

    /// Re-clamps the visible window when display geometry changes (e.g., monitor disconnected).
    func resyncForScreenChange() {
        cachedVisibleScreens = NSScreen.screens.map(\.visibleFrame)
        guard let window, window.isVisible, !isDismissing, !isUserDragging else { return }
        if displayLink == nil {
            // Pass alpha: nil so an active Reduce Motion NSAnimationContext opacity fade is never frozen.
            applyFrameAndVisuals(height: currentHeight, yOffset: currentYOffset, scale: currentScale, alpha: nil)
            window.invalidateShadow()
        }
    }

    func cancelAll() {
        stopDisplayLink()
        reduceMotionFadeGeneration &+= 1
        isUserDragging = false
        isDismissing = false
        onDismissComplete = nil
    }

    // MARK: - DisplayLink Loop (Active ONLY During Transitions)

    private func ensureDisplayLink() {
        guard displayLink == nil, let window else { return }
        lastTimestamp = CACurrentMediaTime()
        let link = window.displayLink(target: proxy, selector: #selector(HUDDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func startAlphaRamp(from: Double, to: Double, duration: TimeInterval) {
        alphaStart = from
        alphaTarget = to
        alphaElapsed = 0
        alphaDuration = max(0.001, duration)
    }

    fileprivate func step(_ link: CADisplayLink) {
        guard let window else {
            stopDisplayLink()
            return
        }

        let now = link.timestamp
        let rawDt = now - lastTimestamp
        lastTimestamp = now
        // Clamp dt to [4.1ms, 33.3ms] so frame hitches never destabilize integration.
        let dt = min(max(rawDt, 1.0 / 240.0), 1.0 / 30.0)

        // 1. Advance alpha / dismissal ramp.
        alphaElapsed = min(alphaElapsed + dt, alphaDuration)
        let t = alphaDuration > 0 ? (alphaElapsed / alphaDuration) : 1.0
        let easedT = isDismissing ? (t * t) : (1.0 - (1.0 - t) * (1.0 - t))
        let alpha = alphaStart + (alphaTarget - alphaStart) * easedT

        // 2. Advance geometry channels: phase-locked ease-in on dismissal, analytical Spring on entrance/resize.
        activeHeightSpring.update(value: &currentHeight, velocity: &heightVelocity, target: targetHeight, deltaTime: dt)
        if isDismissing {
            currentScale = dismissStartScale + (targetScale - dismissStartScale) * easedT
            currentYOffset = dismissStartYOffset + (targetYOffset - dismissStartYOffset) * easedT
        } else {
            PasteQueueHUDMotion.windowEntranceSpring.update(value: &currentYOffset, velocity: &yOffsetVelocity, target: targetYOffset, deltaTime: dt)
            PasteQueueHUDMotion.windowEntranceSpring.update(value: &currentScale, velocity: &scaleVelocity, target: targetScale, deltaTime: dt)
        }

        applyFrameAndVisuals(height: currentHeight, yOffset: currentYOffset, scale: currentScale, alpha: alpha)

        // 3. Convergence check.
        let heightSettled = abs(currentHeight - targetHeight) < 0.25 && abs(heightVelocity) < 0.5
        let ySettled = abs(currentYOffset - targetYOffset) < 0.15 && abs(yOffsetVelocity) < 0.5
        let scaleSettled = abs(currentScale - targetScale) < 0.001 && abs(scaleVelocity) < 0.01
        let alphaSettled = alphaElapsed >= alphaDuration

        let done = isDismissing ? alphaSettled : (heightSettled && ySettled && scaleSettled && alphaSettled)
        guard done else { return }

        stopDisplayLink()

        if isDismissing {
            isDismissing = false
            window.orderOut(nil)
            // Restore pristine identity transform & anchor so next show() starts cleanly.
            snapImmediately(height: targetHeight, alpha: 1.0, scale: 1.0, yOffset: 0)
            let completion = onDismissComplete
            onDismissComplete = nil
            completion?()
        } else {
            snapImmediately(height: targetHeight, alpha: alphaTarget, scale: targetScale, yOffset: targetYOffset)
        }
    }

    private func snapFramePreservingAlpha(height: Double) {
        stopDisplayLink()
        currentHeight = height
        targetHeight = height
        heightVelocity = 0
        currentYOffset = 0
        targetYOffset = 0
        yOffsetVelocity = 0
        currentScale = 1.0
        targetScale = 1.0
        scaleVelocity = 0
        applyFrameAndVisuals(height: height, yOffset: 0, scale: 1.0, alpha: nil)
        window?.invalidateShadow()
    }

    private func snapImmediately(height: Double, alpha: Double, scale: Double, yOffset: Double) {
        stopDisplayLink()
        currentHeight = height
        targetHeight = height
        heightVelocity = 0
        currentYOffset = yOffset
        targetYOffset = yOffset
        yOffsetVelocity = 0
        currentScale = scale
        targetScale = scale
        scaleVelocity = 0
        alphaStart = alpha
        alphaTarget = alpha
        alphaElapsed = 1
        alphaDuration = 1
        applyFrameAndVisuals(height: height, yOffset: yOffset, scale: scale, alpha: alpha)
        window?.invalidateShadow()
    }

    private func applyFrameAndVisuals(height: Double, yOffset: Double, scale: Double, alpha: Double?) {
        guard let window else { return }
        if !isUserDragging {
            let screens = cachedVisibleScreens.isEmpty ? NSScreen.screens.map(\.visibleFrame) : cachedVisibleScreens
            let size = CGSize(width: PasteQueueHUDMetrics.width, height: max(PasteQueueHUDMetrics.emptyReadyHeight, height.rounded()))
            let clampedOrigin = PasteQueueHUDPlacement.origin(anchoredAt: anchorOrigin, size: size, on: screens)
            let visualOrigin = CGPoint(x: clampedOrigin.x, y: (clampedOrigin.y + yOffset).rounded())
            let frame = NSRect(origin: visualOrigin, size: size)

            if window.frame != frame {
                window.setFrame(frame, display: true)
            }
        }
        if let alpha {
            window.alphaValue = CGFloat(max(0, min(1, alpha)))
        }
        if abs(scale - lastReportedScale) > 0.0001 {
            lastReportedScale = scale
            onScaleChanged(CGFloat(scale))
        }
    }
}
