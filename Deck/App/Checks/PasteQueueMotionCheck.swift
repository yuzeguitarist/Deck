// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

    /// The capsule takes clicks, and the room for its shadow leaves them to what is behind it.
    private static func clicks(_ capsule: NSWindow, at anchor: CGPoint) async throws {
        let queue = PasteQueueService.shared
        queue.startPasteStackFromMenuBar()
        try await Task.sleep(for: .milliseconds(450))
        defer { queue.closeQueue(style: .immediate) }
        let frame = PasteQueueHUDController.shared.capsuleFrame
        func isTaken(_ x: CGFloat, _ y: CGFloat) -> Bool {
            NSWindow.windowNumber(at: NSPoint(x: x, y: y), belowWindowWithWindowNumber: 0) == capsule.windowNumber
        }
        guard isTaken(frame.midX, frame.midY) else { throw Failure(description: "the capsule at \(frame) takes no clicks") }
        for distance in [3, 8, 20, 40] as [CGFloat] {
            for (x, y) in [(frame.midX, frame.maxY + distance), (frame.minX - distance, frame.midY), (frame.midX, frame.minY - distance)] where isTaken(x, y) {
                throw Failure(description: "the shadow takes a click \(distance) pt beside the capsule, at \(x), \(y) of \(frame)")
            }
        }
    }

    /// Every frame of opening, of three copies and of closing.
    private static func film(_ capsule: NSWindow, to folder: URL) async throws {
        let queue = PasteQueueService.shared
        PasteQueueCheck.hide(capsule)
        let place = DeckUserDefaults.pasteQueueHUDPosition ?? .zero
        let area = CGRect(origin: place, size: PasteQueueHUDMetrics.size(for: .items(count: 3))).insetBy(dx: -60, dy: -60)
        for (backdrop, name) in [(AIChatWindowCheck.Backdrop.light, "light"), (.dark, "dark")] {
            capsule.appearance = NSAppearance(named: backdrop.appearance)
            queue.startPasteStackFromMenuBar()
            try await Task.sleep(for: .milliseconds(400))
            for index in 1...3 {
                try await AIChatWindowCheck.film(of: capsule, in: area, over: backdrop, for: 0.7, to: folder.appendingPathComponent("\(name)-\(index)")) {
                    queue.handlePasteStackCapture(
                        PasteStackCaptureEvent(item: PasteQueueCheck.makeTextItem("Copy \(index) of the film"), isEphemeral: false, changeCount: index)
                    )
                }
            }
            // On a plain page nothing hides a line or a corner beside the capsule.
            try await AIChatWindowCheck.picture(
                of: capsule, in: area, over: plain(backdrop == .dark ? 0.1 : 1, size: area.size), to: folder.appendingPathComponent("\(name)-plain.png")
            )
            try await AIChatWindowCheck.film(of: capsule, in: area, over: backdrop, for: 0.4, to: folder.appendingPathComponent("\(name)-close")) {
                queue.closeQueue()
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    /// The room for the shadow of the capsule lies over the near part of the preview, which takes clicks and the wheel all the same.
    private static func reach(_ capsule: NSWindow) async throws {
        // Like `hide`, but `ignoresMouseEvents` would change what is measured here.
        capsule.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        try await PasteQueueCheck.stack([(PasteQueueCheck.makeTextItem(PasteQueueCheck.longText(lines: 80)), false)], at: try PasteQueueCheck.middle())
        let pointer = PasteQueueCheck.Pointer(over: capsule)
        try await pointer.rest(on: PasteQueueCheck.row(0)) { PasteQueueCheck.beside(capsule) != nil }
        try await PasteQueueCheck.settle()
        guard let preview = PasteQueueCheck.beside(capsule), let frame = PasteQueueCheck.previewFrame(capsule) else { throw Failure(description: "no preview") }
        // Everything of other apps is in front of the two, so the search begins below that.
        let order = (CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { $0[kCGWindowNumber as String] as? Int }
        guard let place = order.firstIndex(of: capsule.windowNumber) else { throw Failure(description: "the stack is not on the screen") }
        let front = place > 0 ? order[place - 1] : 0, isRight = frame.midX > PasteQueueHUDController.shared.capsuleFrame.midX
        for distance in [1, 4, 10, 20, 30, 36, 40, 100] as [CGFloat] {
            for height in [0.2, 0.5, 0.8] as [CGFloat] {
                let point = NSPoint(x: isRight ? frame.minX + distance : frame.maxX - distance, y: frame.minY + frame.height * height)
                guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: front) == preview.windowNumber else {
                    throw Failure(description: "the preview takes no clicks \(distance) pt from its edge beside the stack")
                }
            }
        }
        PasteQueueService.shared.closeQueue(style: .immediate)
    }

    /// The stack grows while the pointer goes from row to row and each shows something large. The capsule stays behind the desktop.
    private static func previews(_ capsule: NSWindow) async throws {
        try await reach(capsule)
        PasteQueueCheck.hide(capsule)
        let telemetry = PasteQueueHUDMotionTelemetry.shared
        let main = PasteQueueCheck.Busy()
        for showsPreviews in [false, true] {
            let items = (0..<4).flatMap { round in
                [PasteQueueCheck.makeTextItem("\(round) " + PasteQueueCheck.longText(lines: 1_600)), PasteQueueCheck.makeCodeItem("// \(round)\n" + PasteQueueCheck.longCode(lines: 900))]
            }
            try await PasteQueueCheck.stack(items.prefix(3).map { ($0, false) }, at: try PasteQueueCheck.middle())
            let pointer = PasteQueueCheck.Pointer(over: capsule), preview = PasteQueueHUDController.shared.preview
            if showsPreviews { try await pointer.rest(on: PasteQueueCheck.row(0)) { preview.item != nil } }
            telemetry.reset()
            _ = main.answer()
            var shown = Set<String>(), step = 0
            for (index, item) in items.dropFirst(3).enumerated() {
                PasteQueueService.shared.handlePasteStackCapture(PasteStackCaptureEvent(item: item, isEphemeral: false, changeCount: 3_000 + index))
                for _ in 0..<2 where showsPreviews {
                    try await Task.sleep(for: .milliseconds(60))
                    step += 1
                    pointer.move(to: PasteQueueCheck.row(step % 5))
                    try await Task.sleep(for: .milliseconds(60))
                    (preview.item?.uniqueId).map { _ = shown.insert($0) }
                }
                if !showsPreviews { try await Task.sleep(for: .milliseconds(240)) }
            }
            try await Task.sleep(for: .milliseconds(300))
            let times = telemetry.rawFrameDtMs.sorted(), longest = main.answer()
            print(String(format: "HUD_MOTION_PREVIEW shown=%d frames=%d dt_p50=%.2fms dt_p95=%.2fms dt_max=%.2fms main_busy_max=%.1fms",
                         shown.count, times.count, percentile(times, 0.5), percentile(times, 0.95), times.last ?? 0, longest))
            guard !times.isEmpty else { throw Failure(description: "the capsule did not move") }
            guard !showsPreviews || shown.count >= 3 else { throw Failure(description: "only \(shown.count) previews showed while the stack grew") }
            // Two frames of an ordinary display, and as much again for a build that is not optimized.
            guard longest < 1_000 / 60 * 4 else { throw Failure(description: "the main thread worked for \(longest) ms at a time while the stack moved") }
            PasteQueueService.shared.closeQueue(style: .immediate)
        }
    }

    private static func plain(_ white: CGFloat, size: CGSize) -> CGImage? {
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.setFillColor(gray: white, alpha: 1)
        context?.fill(CGRect(origin: .zero, size: size))
        return context?.makeImage()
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
        if environment["DECK_MEMOPT_RUN"] == "preview" { return try await previews(capsule) }
        try await clicks(capsule, at: anchor)
        capsule.ignoresMouseEvents = true

        if environment["DECK_MEMOPT_RUN"] == "film", let output = environment["DECK_MEMOPT_OUTPUT"] {
            try await film(capsule, to: URL(fileURLWithPath: output))
            return
        }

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
