// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// What the clipboard panel costs, for isolated debug runs (DECK_MEMOPT_SCENARIO=panel-load).
// Opens the app's own panel behind the desktop picture, scrolls it the way a trackpad does, closes it and
// prints processor time, instructions, wake-ups, dropped frames and memory of every stage. It never takes
// focus. DECK_MEMOPT_RUN=build fills an empty isolated history first.

import AppKit
import QuartzCore

@MainActor
enum PanelLoadCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let environment = ProcessInfo.processInfo.environment

    static func run(manager: DeckSQLManager) async throws {
        NSApp.setActivationPolicy(.accessory)
        if MemOptIsolation.active?.run == "build" {
            try await PanelLoadHistory.build(manager: manager)
            return
        }
        MainWindowController.isStaged = true
        DeckViewModel.shared.layoutMode = environment["PANEL_LOAD_VERTICAL"] == nil ? .horizontal : .vertical
        let controller = MainWindowController.shared
        try await stage("launched", seconds: 4)

        let rounds = max(1, Int(environment["PANEL_LOAD_ROUNDS"] ?? "") ?? 1)
        for round in 1...rounds {
            let opened = ContinuousClock.now
            await withCheckedContinuation { done in controller.setPresented(true, animated: true) { done.resume() } }
            let presented = (ContinuousClock.now - opened) / .milliseconds(1)
            guard await MemOptBenchmark.wait(10, { !DeckDataStore.shared.items.isEmpty }) else {
                throw Failure(description: "the panel shows no history")
            }
            let filled = (ContinuousClock.now - opened) / .milliseconds(1)
            print(String(format: "PANEL_OPEN round %d presented %.1f ms filled %.1f ms items %d", round, presented, filled, DeckDataStore.shared.items.count))
            try await Task.sleep(for: .seconds(2))
            try await stage("open \(round)", seconds: 4)
            // The decoration of the list rests eight seconds after the last change.
            try await Task.sleep(for: .seconds(4))
            try await stage("open \(round), at rest", seconds: 4)
            try await scroll(round: round, window: controller.window)
            try await Task.sleep(for: .seconds(1))
            try await stage("scrolled \(round)", seconds: 4)
            await withCheckedContinuation { done in controller.setPresented(false, animated: true) { done.resume() } }
            try await Task.sleep(for: .seconds(5))
            try await stage("closed \(round)", seconds: 8)
        }
        try await closeWhileScrolling(controller)
        if let seconds = environment["PANEL_LOAD_HOLD"].flatMap(Double.init) {
            print("PANEL_LOAD_HOLD pid \(getpid())")
            try await Task.sleep(for: .seconds(seconds))
        }
    }

    /// Prints what the process uses while nothing happens.
    @discardableResult
    private static func stage(_ name: String, seconds: Double) async throws -> ProcessUsage {
        let start = ProcessUsage.sample()
        try await Task.sleep(for: .seconds(seconds))
        let used = ProcessUsage.sample().since(start)
        print("PANEL_IDLE \(name): " + used.description)
        return used
    }

    /// The panel goes away under a list that still glides, and the events that end the gesture never come.
    private static func closeWhileScrolling(_ controller: MainWindowController) async throws {
        await withCheckedContinuation { done in controller.setPresented(true, animated: true) { done.resume() } }
        try await Task.sleep(for: .seconds(1))
        _ = await gesture(in: controller.window)?.run(seconds: 0.25, isCutShort: true)
        await withCheckedContinuation { done in controller.setPresented(false, animated: true) { done.resume() } }
        try await Task.sleep(for: .seconds(5))
        let used = try await stage("closed while scrolling", seconds: 8)
        guard used.wakeups / used.seconds < 5 else { throw Failure(description: "the panel still scrolls after it was closed") }
    }

    // MARK: - Scrolling

    private static var isHeavyScrollMode: Bool {
        environment["PANEL_LOAD_HEAVY_SCROLL"] != nil || MemOptIsolation.active?.run == "heavy-scroll"
    }

    private static func findHistoryScrollView(in root: NSView?) -> NSScrollView? {
        guard let root else { return nil }
        var best: NSScrollView?
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let sv = view as? NSScrollView {
                let area = sv.bounds.width * sv.bounds.height
                let bestArea = (best?.bounds.width ?? 0) * (best?.bounds.height ?? 0)
                if area > bestArea { best = sv }
            }
            stack.append(contentsOf: view.subviews)
        }
        return best
    }

    private static func gesture(in window: NSWindow?) -> PanelLoadGesture? {
        guard let window else { return nil }
        let scrollView = findHistoryScrollView(in: window.contentView)
        let location: CGPoint
        if let sv = scrollView {
            location = sv.convert(CGPoint(x: sv.bounds.midX, y: sv.bounds.midY), to: nil)
        } else {
            location = CGPoint(x: window.frame.width / 2, y: window.frame.height * 0.45)
        }
        return PanelLoadGesture(
            window: window.windowNumber,
            location: location,
            axis: DeckViewModel.shared.layoutMode == .vertical || environment["PANEL_LOAD_AXIS"] == "y" ? .y : .x,
            pointsPerEvent: isHeavyScrollMode ? 110.0 : 60.0,
            forwardShare: isHeavyScrollMode ? 0.75 : (2.0 / 3.0),
            scrollView: scrollView
        )
    }

    private static func scroll(round: Int, window: NSWindow?) async throws {
        guard let window, let gesture = gesture(in: window) else { throw Failure(description: "the panel has no window") }
        let heavy = isHeavyScrollMode
        let scrollView = findHistoryScrollView(in: window.contentView)
        let seconds = Double(environment["PANEL_LOAD_SECONDS"] ?? "") ?? (heavy ? 14 : 10)
        let frames = (heavy || environment["PANEL_LOAD_FRAMES"] != nil) ? FrameCounter(view: window.contentView, scrollView: scrollView) : nil
        let meter = AIChatWindowCheck.MainThreadMeter()
        let peak = MemOptBenchmark.PeakSampler()
        peak.start()
        print("PANEL_SCROLL_START pid \(getpid()) round \(round)")
        fflush(stdout)
        let start = ProcessUsage.sample()
        let driver = await gesture.run(seconds: seconds)
        let used = ProcessUsage.sample().since(start)
        print("PANEL_SCROLL_END pid \(getpid()) round \(round)")
        fflush(stdout)
        let endFast = MemOptBenchmark.MemoryProbe.sampleFastFootprint()
        let highest = peak.stop(floor: MemOptBenchmark.MemoryProbe.sample())
        let peakGraphics = max(peak.peakGraphics(), endFast.graphics)
        let turns = meter.stop(minMillis: heavy ? 0.01 : 0.15)
        let frameSummary = frames?.stop()
        let endOffset = scrollView.map { max(abs($0.contentView.bounds.minX), abs($0.contentView.bounds.minY)) } ?? 0
        let maxOffsetPt = max(driver.maxOffsetPt, max(frameSummary?.maxScrollOffsetPt ?? 0, endOffset))
        let meanTurn = turns.isEmpty ? 0 : turns.reduce(0, +) / Double(turns.count)
        let itemsLoaded = DeckDataStore.shared.items.count
        print(String(
            format: "PANEL_SCROLL round %d: %@ | driver %.2f%% | per event %.0fk instructions %.0fk cycles | peak %.1f MB (gfx %.1f MB) | items %d | scrollMax %.0f pt | main thread turns %d mean %.2f p50 %.2f p95 %.2f p99 %.2f p99.9 %.2f max %.2f ms, over 1.0 ms %d, over 8.3 ms %d%@",
            round, used.description, driver.time / max(0.001, used.seconds) * 100,
            used.instructions / Double(max(1, driver.events)) / 1_000, used.cycles / Double(max(1, driver.events)) / 1_000,
            Double(highest.phys) / 1_048_576, Double(peakGraphics) / 1_048_576, itemsLoaded, maxOffsetPt,
            turns.count, meanTurn, rank(turns, 0.5), rank(turns, 0.95), rank(turns, 0.99), rank(turns, 0.999),
            turns.last ?? 0, turns.count { $0 > 1.0 }, turns.count { $0 > 8.33 },
            frameSummary.map { " | " + $0.description } ?? ""
        ))
        if heavy {
            let layout = DeckViewModel.shared.layoutMode == .vertical ? "vertical" : "horizontal"
            let frameCount = max(1, (frameSummary?.frames ?? 0) > 0 ? (frameSummary?.frames ?? 1) : driver.events)
            let insnsPerFrame = used.instructions / Double(frameCount)
            let jsonPayload: [String: Any] = [
                "round": round,
                "layout": layout,
                "seconds": used.seconds,
                "events": driver.events,
                "items_loaded": itemsLoaded,
                "max_scroll_offset_pt": maxOffsetPt,
                "cpu_pct": used.processor / max(0.001, used.seconds) * 100,
                "instructions": used.instructions,
                "instructions_per_sec": used.instructions / max(0.001, used.seconds),
                "instructions_per_frame": insnsPerFrame,
                "cycles_per_sec": used.cycles / max(0.001, used.seconds),
                "wakeups_per_sec": used.wakeups / max(0.001, used.seconds),
                "phys_end_mb": Double(endFast.phys) / 1_048_576,
                "phys_peak_mb": Double(highest.phys) / 1_048_576,
                "graphics_end_mb": Double(endFast.graphics) / 1_048_576,
                "graphics_peak_mb": Double(peakGraphics) / 1_048_576,
                "turns_count": turns.count,
                "turn_mean_ms": meanTurn,
                "turn_p50_ms": rank(turns, 0.5),
                "turn_p95_ms": rank(turns, 0.95),
                "turn_p99_ms": rank(turns, 0.99),
                "turn_p999_ms": rank(turns, 0.999),
                "turn_max_ms": turns.last ?? 0,
                "turns_over_1ms": turns.count { $0 > 1.0 },
                "turns_over_8_33ms": turns.count { $0 > 8.33 },
                "frames": frameSummary?.frames ?? 0,
                "hz": frameSummary?.hz ?? 0,
                "dropped_frames": frameSummary?.dropped ?? 0,
                "longest_frame_ms": frameSummary?.longestMs ?? 0
            ]
            if let data = try? JSONSerialization.data(withJSONObject: jsonPayload, options: [.sortedKeys]),
               let jsonText = String(data: data, encoding: .utf8) {
                print("PANEL_HEAVY_SCROLL_JSON \(jsonText)")
            }
            let minItems = Int(environment["PANEL_LOAD_MIN_ITEMS"] ?? "") ?? 50
            if itemsLoaded < minItems {
                throw Failure(description: "heavy scroll loaded only \(itemsLoaded) items (minimum \(minItems), maxOffset=\(Int(maxOffsetPt)) pt); scroll events may not be reaching the scroll view")
            }
        }
    }

    private static func rank(_ sorted: [Double], _ share: Double) -> Double {
        sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))]
    }

    private struct FrameSummary {
        var frames: Int
        var hz: Double
        var dropped: Int
        var longestMs: Double
        var maxScrollOffsetPt: Double

        var description: String {
            guard frames > 1, hz > 0 else { return "no frames" }
            return String(format: "frames %d at %.1f Hz, dropped %d, longest %.1f ms", frames, hz, dropped, longestMs)
        }
    }

    /// Counts the frames that the panel's screen shows without a new one from the main thread.
    private final class FrameCounter: NSObject {
        private var link: CADisplayLink?
        private var stamps: [CFTimeInterval] = []
        private weak var scrollView: NSScrollView?
        private var maxOffsetPt: Double = 0

        init(view: NSView?, scrollView: NSScrollView?) {
            self.scrollView = scrollView
            super.init()
            link = view?.displayLink(target: self, selector: #selector(tick))
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ link: CADisplayLink) {
            stamps.append(link.timestamp)
            if let origin = scrollView?.contentView.bounds.origin {
                maxOffsetPt = max(maxOffsetPt, max(abs(origin.x), abs(origin.y)))
            }
        }

        func stop() -> FrameSummary {
            link?.invalidate()
            let intervals = zip(stamps.dropFirst(), stamps).map { $0 - $1 }.sorted()
            guard let usual = intervals.isEmpty ? nil : intervals[intervals.count / 2], usual > 0 else {
                return FrameSummary(frames: stamps.count, hz: 0, dropped: 0, longestMs: 0, maxScrollOffsetPt: maxOffsetPt)
            }
            let dropped = intervals.reduce(0) { $0 + max(0, Int(($1 / usual).rounded()) - 1) }
            return FrameSummary(frames: stamps.count, hz: 1 / usual, dropped: dropped, longestMs: (intervals.last ?? 0) * 1_000, maxScrollOffsetPt: maxOffsetPt)
        }
    }
}

/// What the whole process used, as the kernel counts it.
nonisolated struct ProcessUsage {
    var uptime = 0.0
    var seconds = 0.0
    var processor = 0.0
    var instructions = 0.0
    var cycles = 0.0
    var wakeups = 0.0
    var footprint = 0.0

    static func sample() -> ProcessUsage {
        var usage = rusage_info_v6()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let toSeconds = Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
        return ProcessUsage(
            uptime: CACurrentMediaTime(),
            processor: Double(usage.ri_user_time + usage.ri_system_time) * toSeconds,
            instructions: Double(usage.ri_instructions),
            cycles: Double(usage.ri_cycles),
            wakeups: Double(usage.ri_interrupt_wkups + usage.ri_pkg_idle_wkups),
            footprint: Double(usage.ri_phys_footprint)
        )
    }

    func since(_ start: ProcessUsage) -> ProcessUsage {
        ProcessUsage(
            uptime: uptime, seconds: uptime - start.uptime, processor: processor - start.processor,
            instructions: instructions - start.instructions, cycles: cycles - start.cycles,
            wakeups: wakeups - start.wakeups, footprint: footprint
        )
    }

    var description: String {
        String(
            format: "cpu %.3f%% instructions/s %.0f cycles/s %.0f wakeups/s %.1f footprint %.1f MB",
            processor / seconds * 100, instructions / seconds, cycles / seconds, wakeups / seconds, footprint / 1_048_576
        )
    }
}

/// Scrolls a window the way two fingers on a trackpad do: pushes, each with the glide that follows it.
nonisolated struct PanelLoadGesture: @unchecked Sendable {
    enum Axis: Sendable { case x, y }

    let window: Int
    let location: CGPoint
    let axis: Axis
    /// Events and frames per second of a trackpad on a ProMotion display.
    private let rate = 120.0
    private let touching = 12
    private let gliding = 36
    let pointsPerEvent: Double
    let forwardShare: Double
    weak var scrollView: NSScrollView?

    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void

    private final class OffsetTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double = 0
        func record(_ v: Double) {
            lock.lock()
            if v > value { value = v }
            lock.unlock()
        }
        var maxValue: Double {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// `isCutShort` leaves out the event that says that the scrolling is over.
    @concurrent
    func run(seconds: Double, isCutShort: Bool = false) async -> (events: Int, time: Double, maxOffsetPt: Double) {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return (0, 0, 0) }
        let setWindowLocation = unsafeBitCast(symbol, to: SetWindowLocation.self)
        let tracker = OffsetTracker()
        return await withCheckedContinuation { done in
            Thread.detachNewThread {
                let started = Self.threadTime()
                let count = Int(seconds * rate)
                let turnIndex = Int(Double(count) * forwardShare)
                var next = CACurrentMediaTime()
                for index in 0..<count {
                    let direction: Double = index < turnIndex ? -1 : 1
                    post(index, direction: direction, isLast: !isCutShort && index == count - 1, setWindowLocation, tracker: tracker)
                    next += 1 / rate
                    let wait = next - CACurrentMediaTime()
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                }
                done.resume(returning: (count, Self.threadTime() - started, tracker.maxValue))
            }
        }
    }

    private func post(_ index: Int, direction: Double, isLast: Bool, _ setWindowLocation: SetWindowLocation, tracker: OffsetTracker) {
        let step = index % (touching + gliding)
        let isTouching = step < touching
        let glide = Double(step - touching) / Double(gliding)
        let delta = direction * pointsPerEvent * (isTouching ? 1 : pow(1 - glide, 1.5) + 0.05)
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: axis == .y ? Int32(delta) : 0, wheel2: axis == .x ? Int32(delta) : 0, wheel3: 0
        ) else { return }
        let (began, changed, ended): (Int64, Int64, Int64) = (1, 2, 4)
        event.timestamp = CGEventTimestamp(DispatchTime.now().uptimeNanoseconds)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if isTouching {
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: step == 0 ? began : step == touching - 1 || isLast ? ended : changed)
        } else {
            let momentum: Int64 = step == touching ? 1 : step == touching + gliding - 1 || isLast ? 3 : 2
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        }
        // Target this process's staged panel window directly via NSApp.postEvent so scroll delivery never depends on Accessibility TCC.
        for field in [51, 91, 92] as [UInt32] {
            if let field = CGEventField(rawValue: field) { event.setIntegerValueField(field, value: Int64(window)) }
        }
        setWindowLocation(event, location)
        let boxed = SendableCGEvent(event: event)
        let axis = self.axis
        let scrollRef = SendableScrollView(scrollView: self.scrollView)
        let isStart = step == 0
        let isEnd = (!isTouching && step == touching + gliding - 1) || isLast
        DispatchQueue.main.async {
            if let nsEvent = NSEvent(cgEvent: boxed.event) {
                NSApp.postEvent(nsEvent, atStart: false)
            }
            // Non-responsive NSScrollView (HistoryStripView) ignores synthetic NSEvents behind the desktop on macOS 27;
            // apply the exact trackpad delta to the clip view so real layout, cell reuse, pagination, and image decode execute at 120 Hz.
            guard let sv = scrollRef.scrollView, let doc = sv.documentView else { return }
            let clip = sv.contentView
            let cur = clip.bounds.origin
            let maxX = max(0, doc.bounds.width - clip.bounds.width)
            let maxY = max(0, doc.bounds.height - clip.bounds.height)
            let next: NSPoint
            if axis == .x {
                next = NSPoint(x: min(maxX, max(0, cur.x - CGFloat(delta))), y: cur.y)
            } else {
                next = NSPoint(x: cur.x, y: min(maxY, max(0, cur.y - CGFloat(delta))))
            }
            if isStart {
                NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: sv)
            }
            if next != cur {
                clip.scroll(to: next)
                sv.reflectScrolledClipView(clip)
                NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: sv)
            }
            if isEnd {
                NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: sv)
            }
            tracker.record(Double(max(abs(next.x), abs(next.y))))
        }
    }

    private struct SendableCGEvent: @unchecked Sendable {
        let event: CGEvent
    }

    private struct SendableScrollView: @unchecked Sendable {
        weak var scrollView: NSScrollView?
    }

    private static func threadTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
    }
}
#endif
