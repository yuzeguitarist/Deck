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

    private static func gesture(in window: NSWindow?) -> PanelLoadGesture? {
        guard let window else { return nil }
        return PanelLoadGesture(
            window: window.windowNumber,
            location: CGPoint(x: window.frame.width / 2, y: window.frame.height / 2),
            axis: DeckViewModel.shared.layoutMode == .vertical || environment["PANEL_LOAD_AXIS"] == "y" ? .y : .x
        )
    }

    private static func scroll(round: Int, window: NSWindow?) async throws {
        guard let window, let gesture = gesture(in: window) else { throw Failure(description: "the panel has no window") }
        let seconds = Double(environment["PANEL_LOAD_SECONDS"] ?? "") ?? 10
        let frames = environment["PANEL_LOAD_FRAMES"] == nil ? nil : FrameCounter(view: window.contentView)
        let meter = AIChatWindowCheck.MainThreadMeter()
        let peak = MemOptBenchmark.PeakSampler()
        peak.start()
        let start = ProcessUsage.sample()
        let driver = await gesture.run(seconds: seconds)
        let used = ProcessUsage.sample().since(start)
        let highest = peak.stop(floor: MemOptBenchmark.MemoryProbe.sample())
        let turns = meter.stop()
        print(String(
            format: "PANEL_SCROLL round %d: %@ | driver %.2f%% | per event %.0fk instructions %.0fk cycles | peak %.1f MB | items %d | main thread turns %d p50 %.2f p95 %.2f max %.2f ms, over 8.3 ms %d%@",
            round, used.description, driver.time / used.seconds * 100,
            used.instructions / Double(max(1, driver.events)) / 1_000, used.cycles / Double(max(1, driver.events)) / 1_000,
            Double(highest.phys) / 1_048_576, DeckDataStore.shared.items.count,
            turns.count, rank(turns, 0.5), rank(turns, 0.95), turns.last ?? 0, turns.count { $0 > 8.33 },
            frames.map { " | " + $0.stop() } ?? ""
        ))
    }

    private static func rank(_ sorted: [Double], _ share: Double) -> Double {
        sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))]
    }

    /// Counts the frames that the panel's screen shows without a new one from the main thread.
    private final class FrameCounter: NSObject {
        private var link: CADisplayLink?
        private var stamps: [CFTimeInterval] = []

        init(view: NSView?) {
            super.init()
            link = view?.displayLink(target: self, selector: #selector(tick))
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick(_ link: CADisplayLink) {
            stamps.append(link.timestamp)
        }

        func stop() -> String {
            link?.invalidate()
            let intervals = zip(stamps.dropFirst(), stamps).map { $0 - $1 }.sorted()
            guard let usual = intervals.isEmpty ? nil : intervals[intervals.count / 2] else { return "no frames" }
            let dropped = intervals.reduce(0) { $0 + max(0, Int(($1 / usual).rounded()) - 1) }
            return String(format: "frames %d at %.1f Hz, dropped %d, longest %.1f ms", stamps.count, 1 / usual, dropped, (intervals.last ?? 0) * 1_000)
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
nonisolated struct PanelLoadGesture: Sendable {
    enum Axis { case x, y }

    let window: Int
    let location: CGPoint
    let axis: Axis
    /// Events and frames per second of a trackpad on a ProMotion display.
    private let rate = 120.0
    private let touching = 12
    private let gliding = 36
    private let pointsPerEvent = 60.0

    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void

    /// `isCutShort` leaves out the event that says that the scrolling is over.
    @concurrent
    func run(seconds: Double, isCutShort: Bool = false) async -> (events: Int, time: Double) {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return (0, 0) }
        let setWindowLocation = unsafeBitCast(symbol, to: SetWindowLocation.self)
        return await withCheckedContinuation { done in
            Thread.detachNewThread {
                let started = Self.threadTime()
                let count = Int(seconds * rate)
                var next = CACurrentMediaTime()
                for index in 0..<count {
                    // The first two thirds go on into the history, the rest comes back.
                    let direction: Double = index < count * 2 / 3 ? -1 : 1
                    post(index, direction: direction, isLast: !isCutShort && index == count - 1, setWindowLocation)
                    next += 1 / rate
                    let wait = next - CACurrentMediaTime()
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                }
                done.resume(returning: (count, Self.threadTime() - started))
            }
        }
    }

    private func post(_ index: Int, direction: Double, isLast: Bool, _ setWindowLocation: SetWindowLocation) {
        let step = index % (touching + gliding)
        let isTouching = step < touching
        let glide = Double(step - touching) / Double(gliding)
        let delta = direction * pointsPerEvent * (isTouching ? 1 : pow(1 - glide, 1.5) + 0.05)
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: axis == .y ? Int32(delta) : 0, wheel2: axis == .x ? Int32(delta) : 0, wheel3: 0
        ) else { return }
        let (began, changed, ended): (Int64, Int64, Int64) = (1, 2, 4)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if isTouching {
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: step == 0 ? began : step == touching - 1 || isLast ? ended : changed)
        } else {
            let momentum: Int64 = step == touching ? 1 : step == touching + gliding - 1 || isLast ? 3 : 2
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        }
        // The window that the event is for: the pointer is somewhere else.
        for field in [51, 91, 92] as [UInt32] {
            if let field = CGEventField(rawValue: field) { event.setIntegerValueField(field, value: Int64(window)) }
        }
        setWindowLocation(event, location)
        event.postToPid(getpid())
    }

    private static func threadTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
    }
}
#endif
