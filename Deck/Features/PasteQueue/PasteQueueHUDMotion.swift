// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore
import SwiftUI

/// Critically damped motion curves, spring parameters, and interaction dead zones for the Paste Stack HUD.
nonisolated enum PasteQueueHUDMotion {
    // MARK: - Window Physics (AppKit CADisplayLink + SwiftUI.Spring)

    static let windowEntranceSpring = Spring(duration: 0.24, bounce: 0.0)
    static let windowResizeSpring = Spring(duration: 0.24, bounce: 0.0)
    static let windowResizeRapidSpring = Spring(duration: 0.16, bounce: 0.0)

    static let entranceRisePoints: Double = 8.0
    static let entranceStartScale: Double = 0.96
    static let entranceAlphaDuration: TimeInterval = 0.15

    static let doneHoldDuration: TimeInterval = 0.28
    static let doneDismissDuration: TimeInterval = 0.18
    static let doneDismissEndScale: Double = 0.96
    static let doneDismissDropPoints: Double = 4.0

    static let earlyDismissDuration: TimeInterval = 0.12
    static let earlyDismissEndScale: Double = 0.97

    // Reduce Motion durations (crossfade-only, zero spatial travel/scale)
    static let reduceMotionEntranceDuration: TimeInterval = 0.12
    static let reduceMotionDoneHoldDuration: TimeInterval = 0.18
    static let reduceMotionDoneDismissDuration: TimeInterval = 0.10
    static let reduceMotionEarlyDismissDuration: TimeInterval = 0.08

    // MARK: - SwiftUI Row & Micro-Interaction Curves

    static let rowInsert = Animation.spring(duration: 0.22, bounce: 0.0)
    static let rowExit = Animation.timingCurve(0.32, 0.0, 0.67, 0.0, duration: 0.14)
    static let rowExitRapid = Animation.timingCurve(0.32, 0.0, 0.67, 0.0, duration: 0.09)
    static let rowPromote = Animation.snappy(duration: 0.18, extraBounce: 0)
    static let orderReverse = Animation.spring(duration: 0.26, bounce: 0.0)
    static let pillToggle = Animation.snappy(duration: 0.16, extraBounce: 0)
    static let pressDown = Animation.easeOut(duration: 0.06)

    static let arrivalSweepAttack = Animation.timingCurve(0.0, 0.0, 0.2, 1.0, duration: 0.07)
    static let arrivalSweepDecay = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)
    static let coalescePulseIn = Animation.easeOut(duration: 0.075)
    static let coalescePulseOut = Animation.easeOut(duration: 0.125)

    static let hoverIn = Animation.timingCurve(0.0, 0.0, 0.2, 1.0, duration: 0.08)
    static let hoverOut = Animation.timingCurve(0.0, 0.0, 0.2, 1.0, duration: 0.12)
    static let toastSwap = Animation.spring(duration: 0.20, bounce: 0.0)
    static let readyBreath = Animation.spring(duration: 0.40, bounce: 0.0)

    static let dragLift = Animation.spring(duration: 0.20, bounce: 0.0)
    static let dragSwap = Animation.spring(duration: 0.22, bounce: 0.0)

    static let reduceMotionCrossfade = Animation.easeOut(duration: 0.10)
    static let windowDragDeadZone: CGFloat = 4.0
    static let rowReorderDeadZone: CGFloat = 6.0

    #if DEBUG
    /// Opt-in flag for isolated motion benchmarks so `MemOptIsolation` still exercises full 120Hz animation paths.
    nonisolated(unsafe) static var debugBypassMemOptSnap = false
    #endif

    @MainActor
    static var shouldReduceMotion: Bool {
        #if DEBUG
        if MemOptIsolation.isActive && !debugBypassMemOptSnap { return true }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

#if DEBUG
@MainActor
final class PasteQueueHUDMotionTelemetry {
    static let shared = PasteQueueHUDMotionTelemetry()

    private(set) var rawFrameDtMs: [Double] = []
    private(set) var stepWorkMs: [Double] = []
    private(set) var frameCommitMs: [Double] = []
    var setFrameCalls: Int = 0
    private(set) var rootBodyEvals: Int = 0
    private(set) var rowBodyEvals: Int = 0

    private var activeFrameStartNs: UInt64 = 0
    private var beforeWaitingObserver: CFRunLoopObserver?

    func reset() {
        rawFrameDtMs.removeAll(keepingCapacity: true)
        stepWorkMs.removeAll(keepingCapacity: true)
        frameCommitMs.removeAll(keepingCapacity: true)
        setFrameCalls = 0
        rootBodyEvals = 0
        rowBodyEvals = 0
        activeFrameStartNs = 0
    }

    func startCommitObserver() {
        guard beforeWaitingObserver == nil else { return }
        // Order 3_000_000 runs AFTER Core Animation's CATransaction commit observer (order 2_000_000),
        // capturing the full main-thread cost of step() + SwiftUI layout + CA display/commit.
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            3_000_000
        ) { _, _ in
            MainActor.assumeIsolated {
                let telemetry = PasteQueueHUDMotionTelemetry.shared
                guard telemetry.activeFrameStartNs != 0 else { return }
                let endNs = DispatchTime.now().uptimeNanoseconds
                telemetry.frameCommitMs.append(Double(endNs - telemetry.activeFrameStartNs) / 1_000_000.0)
                telemetry.activeFrameStartNs = 0
            }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            beforeWaitingObserver = observer
        }
    }

    func stopCommitObserver() {
        if let observer = beforeWaitingObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            beforeWaitingObserver = nil
        }
        activeFrameStartNs = 0
    }

    func recordTick(timestamp: CFTimeInterval, rawDtMs: Double, stepStartNs: UInt64, stepWorkMs workMs: Double) {
        _ = timestamp
        // Skip first tick after displayLink restart if rawDt is tiny (< 1ms) or a multi-second idle gap.
        if rawDtMs > 1.0 && rawDtMs < 100.0 {
            rawFrameDtMs.append(rawDtMs)
        }
        stepWorkMs.append(workMs)
        activeFrameStartNs = stepStartNs
    }

    func noteRootBodyEval() {
        rootBodyEvals += 1
    }

    func noteRowBodyEval() {
        rowBodyEvals += 1
    }
}
#endif
