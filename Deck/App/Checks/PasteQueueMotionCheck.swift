// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Isolated 120Hz Paste Stack HUD motion benchmark (DECK_MEMOPT_SCENARIO=paste-queue-motion).
// Drives entrance, growth (40 -> 294pt), order reverse, Aa toggle, rapid-fire paste shrink,
// and completion dismissal on the primary ProMotion display while measuring CADisplayLink pacing,
// full main-thread frame commit latency (including SwiftUI + CA commit), NSWindow.setFrame count,
// and SwiftUI body evaluations.

import AppKit
import Carbon
import Foundation

@MainActor
enum PasteQueueMotionCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["DECK_MEMOPT_PASTEBOARD"] != nil, environment["CFFIXED_USER_HOME"] != nil else {
            throw Failure(description: "set DECK_MEMOPT_PASTEBOARD and CFFIXED_USER_HOME for paste-queue-motion")
        }

        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }

        NSApp.setActivationPolicy(.accessory)
        SmartRuleService.shared.debugSuspendRuleEvaluation = true
        PasteQueueHUDMotion.debugBypassMemOptSnap = true
        let telemetry = PasteQueueHUDMotionTelemetry.shared
        telemetry.reset()
        telemetry.startCommitObserver()

        defer {
            telemetry.stopCommitObserver()
            PasteQueueHUDMotion.debugBypassMemOptSnap = false
            SmartRuleService.shared.debugSuspendRuleEvaluation = false
            PasteQueueService.shared.closeQueue(style: .immediate)
        }

        guard let primaryScreen = NSScreen.screens.first else {
            throw Failure(description: "no screen available")
        }
        let visible = primaryScreen.visibleFrame
        let anchor = NSPoint(
            x: (visible.maxX - PasteQueueHUDMetrics.width - 24).rounded(),
            y: (visible.minY + 24).rounded()
        )
        DeckUserDefaults.pasteQueueHUDPosition = anchor
        DeckUserDefaults.pasteStackInterceptsCommandV = true
        DeckUserDefaults.pasteStackOrder = .oldestFirst

        let queue = PasteQueueService.shared
        let controller = PasteQueueHUDController.shared
        controller.createWindow()
        guard let capsule = controller.window else {
            throw Failure(description: "capsule has no window")
        }
        capsule.ignoresMouseEvents = true

        // Warmup SwiftUI view tree once so measurements capture steady-state transition motion.
        queue.startPasteStackFromMenuBar()
        try await Task.sleep(for: .milliseconds(320))
        queue.closeQueue(style: .immediate)
        try await Task.sleep(for: .milliseconds(100))

        telemetry.reset()

        let samples: [(ClipboardItem, Bool)] = [
            (PasteQueueCheck.makeTextItem("Alex Rivera — Q4 Architecture Review"), false),
            (PasteQueueCheck.makeImageItem(), true),
            (PasteQueueCheck.makeTextItem("https://github.com/yuzeguitarist/Deck/issues/278"), false),
            (PasteQueueCheck.makeTextItem("#FF9500"), false),
            (PasteQueueCheck.makeTextItem("func parseSnapshotPayload(_ snapshot: Snapshot) -> Payload?"), false),
            (PasteQueueCheck.makeFileItem("/System/Applications/Notes.app"), false),
            (PasteQueueCheck.makeTextItem("Shipping address line 2, One Apple Park Way, Cupertino"), false),
            (PasteQueueCheck.makeTextItem("Invoice 2026-114 · Paid in full"), false)
        ]

        // 2 complete realistic Paste Stack sessions back-to-back (~4.8s total) for tight 120Hz stats.
        let layoutVKeyCode = Int(queue.cachedVKeyCode)
        for cycle in 0..<2 {
            // 1. Entrance (Ready 40pt)
            queue.startPasteStackFromMenuBar()
            try await Task.sleep(for: .milliseconds(300))

            // 2. Live copy growth: 40 -> 102 -> 136 -> 170 -> 204 -> 238 -> 272 -> 294 -> 294
            for (idx, sample) in samples.enumerated() {
                queue.handlePasteStackCapture(
                    PasteStackCaptureEvent(item: sample.0, isEphemeral: sample.1, changeCount: cycle * 100 + idx + 1)
                )
                try await Task.sleep(for: .milliseconds(85))
            }
            try await Task.sleep(for: .milliseconds(260))

            // 3. Order reverse + Aa toggle
            queue.toggleOrder()
            try await Task.sleep(for: .milliseconds(240))
            queue.togglePlainText()
            try await Task.sleep(for: .milliseconds(160))
            queue.togglePlainText()
            try await Task.sleep(for: .milliseconds(160))
            queue.toggleOrder()
            try await Task.sleep(for: .milliseconds(240))

            // 4. Rapid-fire sequential paste shrink: 294 -> 272 -> ... -> 102 -> 40 Done -> Dismiss
            for _ in 0..<samples.count {
                _ = PasteQueueCheck.sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: false)
                try await Task.sleep(for: .milliseconds(105))
            }

            // 5. Wait for Done confirmation + dismissal animation to settle cleanly
            try await Task.sleep(for: .milliseconds(550))
        }

        let dts = telemetry.rawFrameDtMs.sorted()
        let works = telemetry.stepWorkMs.sorted()
        let commits = telemetry.frameCommitMs.sorted()
        let meanDt = dts.isEmpty ? 0 : dts.reduce(0, +) / Double(dts.count)
        let effFps = meanDt > 0 ? 1000.0 / meanDt : 0
        let over120 = dts.filter { $0 > 10.0 }.count
        let over60 = dts.filter { $0 > 18.0 }.count

        print(
            String(
                format: "HUD_MOTION frames=%d screenMaxFPS=%d effFPS=%.1f dt_p50=%.2fms dt_p95=%.2fms dt_p99=%.2fms dt_max=%.2fms miss120=%d miss60=%d step_p50=%.2fms step_p95=%.2fms step_max=%.2fms commit_p50=%.2fms commit_p95=%.2fms commit_p99=%.2fms commit_max=%.2fms setFrame=%d rootBody=%d rowBody=%d",
                dts.count,
                primaryScreen.maximumFramesPerSecond,
                effFps,
                percentile(dts, 0.50),
                percentile(dts, 0.95),
                percentile(dts, 0.99),
                dts.last ?? 0,
                over120,
                over60,
                percentile(works, 0.50),
                percentile(works, 0.95),
                works.last ?? 0,
                percentile(commits, 0.50),
                percentile(commits, 0.95),
                percentile(commits, 0.99),
                commits.last ?? 0,
                telemetry.setFrameCalls,
                telemetry.rootBodyEvals,
                telemetry.rowBodyEvals
            )
        )
        fflush(stdout)
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }
}
#endif
