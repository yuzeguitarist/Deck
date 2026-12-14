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

/// Drives bottom-anchored upward growth, entrance, and dismissal at 120Hz with 0.0 idle wakeups.
///
/// Uses a fixed transition stage window (padded for native Liquid Glass / layer shadows) so
/// active `CADisplayLink` ticks animate `PasteQueueHUDSurfaceView` directly on Core Animation
/// layers without calling `NSWindow.setFrame` per frame. On settle, snaps back to the exact
/// tight capsule frame (`316 x targetHeight`) so dragging, placement, and window checks stay exact.
@MainActor
final class PasteQueueHUDWindowAnimator {
    private weak var window: NSWindow?
    private weak var surfaceView: PasteQueueHUDSurfaceView?
    private let onStageExpandedChanged: @MainActor (Bool) -> Void

    /// Mutated exclusively on `@MainActor`; marked `nonisolated(unsafe)` so Swift 6 `deinit` can invalidate safely.
    private nonisolated(unsafe) var displayLink: CADisplayLink?
    private var displayLinkScreenID: CGDirectDisplayID?
    private let proxy = HUDDisplayLinkProxy()

    /// Logical persisted/default bottom-left anchor before top-edge clamping.
    var anchorOrigin: CGPoint = .zero
    private var cachedVisibleScreens: [CGRect] = []
    private var isUserDragging = false

    // Fixed transition stage envelope (avoids per-frame NSWindow.setFrame during 120Hz motion)
    private var isStageExpanded = false
    private var stageFrame: CGRect = .zero
    private var lastAppliedSurfaceFrame: CGRect = .zero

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

    init(
        window: NSWindow,
        surfaceView: PasteQueueHUDSurfaceView,
        onStageExpandedChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.window = window
        self.surfaceView = surfaceView
        self.onStageExpandedChanged = onStageExpandedChanged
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
        if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap {
            snapImmediately(height: targetH, alpha: 1.0, scale: 1.0, yOffset: 0)
            window.orderFront(nil)
            return
        }
        #endif

        if PasteQueueHUDMotion.shouldReduceMotion {
            // Reduce Motion: ZERO CADisplayLink, ZERO spatial travel/scale — lightweight AppKit opacity fade only.
            if wasDismissing && window.isVisible {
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
            let liveAlpha = currentLiveAlpha(window: window)
            targetHeight = targetH
            activeHeightSpring = PasteQueueHUDMotion.windowEntranceSpring
            targetYOffset = 0
            targetScale = 1.0
            let envelope = capsuleRect(height: currentHeight, yOffset: currentYOffset)
                .union(capsuleRect(height: targetH, yOffset: 0))
            prepareStageEnvelope(for: envelope)
            startAlphaRamp(from: liveAlpha, to: 1.0, duration: PasteQueueHUDMotion.entranceAlphaDuration)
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

        let envelope = capsuleRect(height: targetH, yOffset: currentYOffset)
            .union(capsuleRect(height: targetH, yOffset: 0))
        prepareStageEnvelope(for: envelope)
        window.alphaValue = 1.0
        applyFrameAndVisuals(height: currentHeight, yOffset: currentYOffset, scale: currentScale, alpha: 0.0)
        window.orderFront(nil)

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

        // Pre-allocate stage height up to the full populated HUD ceiling (294pt) so multi-item
        // copy/paste bursts never trigger intermediate NSWindow.setFrame calls mid-flight.
        let maxHUDHeight = Double(PasteQueueHUDMetrics.height(for: .items(count: PasteQueueHUDMetrics.maxVisibleRows + 1)))
        let envelope = capsuleRect(height: currentHeight, yOffset: currentYOffset)
            .union(capsuleRect(height: newH, yOffset: targetYOffset))
            .union(capsuleRect(height: maxHUDHeight, yOffset: 0))
        prepareStageEnvelope(for: envelope)
        ensureDisplayLink()
    }

    // MARK: - Dismissal

    func dismiss(style: PasteQueueHUDDismissalStyle, completion: @escaping @MainActor () -> Void) {
        guard let window else {
            completion()
            return
        }

        #if DEBUG
        if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap {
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

        let liveAlpha = currentLiveAlpha(window: window)
        dismissStartScale = currentScale
        dismissStartYOffset = currentYOffset
        switch style {
        case .completedDone:
            targetScale = PasteQueueHUDMotion.doneDismissEndScale
            targetYOffset = -PasteQueueHUDMotion.doneDismissDropPoints
            startAlphaRamp(from: liveAlpha, to: 0.0, duration: PasteQueueHUDMotion.doneDismissDuration)
        case .earlyManual:
            targetScale = PasteQueueHUDMotion.earlyDismissEndScale
            targetYOffset = 0
            startAlphaRamp(from: liveAlpha, to: 0.0, duration: PasteQueueHUDMotion.earlyDismissDuration)
        case .immediate:
            break
        }

        let envelope = capsuleRect(height: currentHeight, yOffset: currentYOffset)
            .union(capsuleRect(height: targetHeight, yOffset: targetYOffset))
        prepareStageEnvelope(for: envelope)
        window.alphaValue = 1.0
        ensureDisplayLink()
    }

    /// Pauses animator frame writes while the pointer is actively dragging the HUD window.
    func beginUserDrag() {
        isUserDragging = true
        if isStageExpanded && !isDismissing {
            // Collapse the padded transition stage immediately so window dragging tracks exact capsule bounds.
            let liveAlpha = window.map { currentLiveAlpha(window: $0) } ?? 1.0
            stopDisplayLink()
            currentYOffset = 0
            targetYOffset = 0
            yOffsetVelocity = 0
            currentScale = 1.0
            targetScale = 1.0
            scaleVelocity = 0
            let settled = capsuleRect(height: currentHeight.rounded(), yOffset: 0)
            collapseStageToSettledFrame(settled, alpha: liveAlpha)
        }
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
                let envelope = capsuleRect(height: currentHeight, yOffset: 0)
                    .union(capsuleRect(height: targetHeight, yOffset: 0))
                prepareStageEnvelope(for: envelope)
                ensureDisplayLink()
            }
        }
    }

    /// Re-clamps the visible window when display geometry changes (e.g., monitor disconnected).
    func resyncForScreenChange() {
        cachedVisibleScreens = NSScreen.screens.map(\.visibleFrame)
        guard let window, window.isVisible, !isDismissing, !isUserDragging else { return }
        if displayLink == nil {
            let settled = capsuleRect(height: currentHeight.rounded(), yOffset: 0)
            collapseStageToSettledFrame(settled, alpha: nil)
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
        guard let window else { return }
        let currentScreenID = screenDisplayID(for: window)
        if displayLink != nil, displayLinkScreenID == currentScreenID {
            return
        }
        stopDisplayLink()
        lastTimestamp = CACurrentMediaTime()
        let link = window.displayLink(target: proxy, selector: #selector(HUDDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        displayLinkScreenID = currentScreenID
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkScreenID = nil
    }

    private func screenDisplayID(for window: NSWindow) -> CGDirectDisplayID? {
        guard let number = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    private func startAlphaRamp(from: Double, to: Double, duration: TimeInterval) {
        alphaStart = from
        alphaTarget = to
        alphaElapsed = 0
        alphaDuration = max(0.001, duration)
    }

    private func currentLiveAlpha(window: NSWindow) -> Double {
        if isStageExpanded, let layer = surfaceView?.layer {
            return Double(layer.opacity)
        }
        return Double(window.alphaValue)
    }

    fileprivate func step(_ link: CADisplayLink) {
        guard let window else {
            stopDisplayLink()
            return
        }

        #if DEBUG
        let stepStartNs = PasteQueueHUDMotion.debugBypassMemOptSnap ? DispatchTime.now().uptimeNanoseconds : 0
        #endif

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

        #if DEBUG
        if PasteQueueHUDMotion.debugBypassMemOptSnap {
            let stepEndNs = DispatchTime.now().uptimeNanoseconds
            PasteQueueHUDMotionTelemetry.shared.recordTick(
                timestamp: now,
                rawDtMs: rawDt * 1000.0,
                stepStartNs: stepStartNs,
                stepWorkMs: Double(stepEndNs - stepStartNs) / 1_000_000.0
            )
        }
        #endif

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

    // MARK: - Stage Envelope & Layer-Composited Frame Application

    private func capsuleRect(height: Double, yOffset: Double) -> CGRect {
        let screens = cachedVisibleScreens.isEmpty ? NSScreen.screens.map(\.visibleFrame) : cachedVisibleScreens
        let clampedH = max(PasteQueueHUDMetrics.emptyReadyHeight, CGFloat(height))
        let size = CGSize(width: PasteQueueHUDMetrics.width, height: clampedH)
        let origin = PasteQueueHUDPlacement.origin(anchoredAt: anchorOrigin, size: size, on: screens)
        return CGRect(origin: CGPoint(x: origin.x, y: origin.y + CGFloat(yOffset)), size: size)
    }

    private func prepareStageEnvelope(for requiredCapsuleUnion: CGRect) {
        guard let window, let surfaceView, !isUserDragging else { return }
        let inset = PasteQueueHUDSurfaceView.transitionShadowInset
        let needed = requiredCapsuleUnion
            .insetBy(dx: -inset, dy: -inset)
            .integral
        if isStageExpanded && stageFrame.contains(needed) {
            return
        }

        let nextStage = isStageExpanded ? stageFrame.union(needed).integral : needed
        let liveAlpha = currentLiveAlpha(window: window)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if !isStageExpanded {
            isStageExpanded = true
            onStageExpandedChanged(true)
            window.hasShadow = false
            surfaceView.setTransitionShadowActive(true)
            surfaceView.layer?.opacity = Float(max(0, min(1, liveAlpha)))
            window.alphaValue = 1.0
        }

        stageFrame = nextStage
        if window.frame != nextStage {
            #if DEBUG
            if PasteQueueHUDMotion.debugBypassMemOptSnap {
                PasteQueueHUDMotionTelemetry.shared.setFrameCalls += 1
            }
            #endif
            window.setFrame(nextStage, display: false)
        }

        // Immediately re-position surfaceView inside the newly expanded stage so there is zero frame jump.
        applyFrameAndVisuals(height: currentHeight, yOffset: currentYOffset, scale: currentScale, alpha: nil)

        CATransaction.commit()
    }

    private func collapseStageToSettledFrame(_ settledFrame: CGRect, alpha: Double?) {
        guard let window, let surfaceView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let wasExpanded = isStageExpanded
        isStageExpanded = false
        if wasExpanded {
            onStageExpandedChanged(false)
        }
        stageFrame = settledFrame
        surfaceView.setTransitionShadowActive(false)
        surfaceView.layer?.transform = CATransform3DIdentity
        surfaceView.layer?.opacity = 1.0

        let localBounds = NSRect(origin: .zero, size: settledFrame.size)
        if surfaceView.frame != localBounds {
            surfaceView.frame = localBounds
            lastAppliedSurfaceFrame = localBounds
        }

        if window.frame != settledFrame {
            #if DEBUG
            if PasteQueueHUDMotion.debugBypassMemOptSnap {
                PasteQueueHUDMotionTelemetry.shared.setFrameCalls += 1
            }
            #endif
            window.setFrame(settledFrame, display: false)
        }
        if let alpha {
            window.alphaValue = CGFloat(max(0, min(1, alpha)))
        }
        if !window.hasShadow {
            window.hasShadow = true
        }
        window.invalidateShadow()

        CATransaction.commit()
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
        let settled = capsuleRect(height: height.rounded(), yOffset: 0)
        collapseStageToSettledFrame(settled, alpha: nil)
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
        let settled = capsuleRect(height: height.rounded(), yOffset: yOffset.rounded())
        collapseStageToSettledFrame(settled, alpha: alpha)
    }

    private func applyFrameAndVisuals(height: Double, yOffset: Double, scale: Double, alpha: Double?) {
        guard let window, let surfaceView else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if !isUserDragging {
            let backingScale = max(1.0, Double(window.backingScaleFactor))
            let alignedH = max(
                Double(PasteQueueHUDMetrics.emptyReadyHeight),
                (height * backingScale).rounded() / backingScale
            )
            // Compute the un-offset screen frame so yOffset is handled purely on GPU CATransform3D.
            let baseScreenRect = capsuleRect(height: alignedH, yOffset: 0)
            let localOrigin = CGPoint(
                x: baseScreenRect.origin.x - stageFrame.origin.x,
                y: baseScreenRect.origin.y - stageFrame.origin.y
            )
            let targetSurfaceFrame = NSRect(origin: localOrigin, size: baseScreenRect.size)

            if targetSurfaceFrame != lastAppliedSurfaceFrame {
                surfaceView.layer?.transform = CATransform3DIdentity
                surfaceView.frame = targetSurfaceFrame
                lastAppliedSurfaceFrame = targetSurfaceFrame
            }

            if abs(scale - 1.0) > 0.0001 || abs(yOffset) > 0.001 {
                let anchorX = targetSurfaceFrame.width * 0.5
                var transform = CATransform3DMakeTranslation(0, CGFloat(yOffset), 0)
                if abs(scale - 1.0) > 0.0001 {
                    transform = CATransform3DTranslate(transform, anchorX, 0, 0)
                    transform = CATransform3DScale(transform, CGFloat(scale), CGFloat(scale), 1)
                    transform = CATransform3DTranslate(transform, -anchorX, 0, 0)
                }
                surfaceView.layer?.transform = transform
            } else if let current = surfaceView.layer?.transform, !CATransform3DIsIdentity(current) {
                surfaceView.layer?.transform = CATransform3DIdentity
            }
        }

        if let alpha {
            let clampedAlpha = max(0, min(1, alpha))
            if isStageExpanded {
                surfaceView.layer?.opacity = Float(clampedAlpha)
            } else {
                window.alphaValue = CGFloat(clampedAlpha)
            }
        }

        CATransaction.commit()
    }
}
