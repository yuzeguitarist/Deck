// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock

/// One recorder per opt-in. Nothing from a finished recorder can enter the next one.
nonisolated final class Diagnostics: @unchecked Sendable {
    private static let active = OSAllocatedUnfairLock<Diagnostics?>(initialState: nil)

    static var current: Diagnostics? {
        get { active.withLock { $0 } }
        set { active.withLock { $0 = newValue } }
    }

    final class Measurement: Sendable {
        private let recorder: Diagnostics
        private let operation: DiagnosticsReport.Operation
        private let start = SuspendingClock.now

        private let finished = OSAllocatedUnfairLock(initialState: false)

        fileprivate init(recorder: Diagnostics, operation: DiagnosticsReport.Operation) {
            self.recorder = recorder
            self.operation = operation
        }

        func finish(_ outcome: DiagnosticsReport.Outcome = .success) {
            let wasFinished = finished.withLock { done in
                defer { done = true }
                return done
            }
            guard !wasFinished else { return }
            let duration = start.duration(to: .now)
            recorder.update { [operation] in $0.record(operation, outcome, elapsed: duration) }
        }

        // Cancellation can release the last callback without ever invoking it.
        deinit { finish(.cancelled) }
    }

    static func begin(_ operation: DiagnosticsReport.Operation) -> Measurement? {
        current.map { Measurement(recorder: $0, operation: operation) }
    }

    func issue(level: DiagnosticsReport.Issue.Level, file: StaticString, line: UInt, code: Int?) {
        let source = String(describing: file).split(separator: "/").last.map(String.init) ?? ""
        let issue = DiagnosticsReport.Issue(level: level, source: source, line: line, code: code)
        update { $0.record(issue) }
    }

    // Only this serial queue accesses the archive, process counters and disk. Disabled calls take just the lock.
    private let queue = DispatchQueue(label: "com.deck.diagnostics", qos: .utility)
    private let file: URL
    private var archive: DiagnosticsArchive?
    private var previous: ProcessSample?
    private var saveScheduled = false

    init(file: URL, clientId: UUID, environment: DiagnosticsReport.Environment) {
        self.file = file
        queue.async {
            if let data = try? Data(contentsOf: file),
               var saved = try? JSONDecoder().decode(DiagnosticsArchive.self, from: data) {
                saved.start(clientId: clientId, environment: environment, at: Date())
                self.archive = saved
            } else {
                self.archive = DiagnosticsArchive(clientId: clientId, environment: environment, at: Date())
            }
            self.sample()
            self.save()
        }
    }

    private func update(_ body: @escaping @Sendable (inout DiagnosticsReport) -> Void) {
        queue.async {
            guard self.archive != nil else { return }
            self.advance()
            body(&self.archive!.current.report)
            self.scheduleSave()
        }
    }

    func observe(pressure: DispatchSource.MemoryPressureEvent = [], environment: DiagnosticsReport.Environment? = nil) {
        let warning = pressure.contains(.warning)
        let critical = pressure.contains(.critical)
        queue.async {
            guard self.archive != nil else { return }
            self.sample()
            self.archive?.advance(at: Date(), environment: environment)
            if warning { self.archive?.current.report.resources.pressureWarnings += 1 }
            if critical { self.archive?.current.report.resources.pressureCritical += 1 }
            self.scheduleSave()
        }
    }

    private func advance() {
        let now = Date()
        guard let end = archive?.current.end, end <= now else { return }
        sample()
        archive?.advance(at: now)
    }

    /// A snapshot of exactly the report fields, without sealing a period or contacting the service.
    func preview() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                guard let reports = self.archive?.reports, let data = try? encoder.encode(reports) else {
                    return continuation.resume(returning: nil)
                }
                continuation.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }

    /// Persist the immutable ids before the first network attempt, including after waking or relaunching.
    func ready() async -> [DiagnosticsReport] {
        await withCheckedContinuation { continuation in
            queue.async {
                self.sample()
                let reports = self.archive?.due(at: Date()) ?? []
                continuation.resume(returning: self.save() ? reports : [])
            }
        }
    }

    func acknowledge(_ id: UUID) {
        queue.async {
            self.archive?.acknowledge(id)
            self.save()
        }
    }

    func close(discard: Bool) {
        queue.sync {
            if discard {
                try? FileManager.default.removeItem(at: file)
            } else {
                sample()
                archive?.finish()
                save()
            }
            archive = nil
        }
    }

    // Coalesce writes during activity. No periodic wakeups while idle. Quit and handover flush synchronously.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        queue.asyncAfter(deadline: .now() + .seconds(60)) { [weak self] in
            self?.saveScheduled = false
            self?.sample()
            self?.save()
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard let archive else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(archive).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private struct ProcessSample {
        let awake = DispatchTime.now().uptimeNanoseconds / 1_000_000
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) / 1_000_000
        var usage = rusage_info_v2()

        init?() {
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
                }
            }
            guard status == 0 else { return nil }
        }
    }

    private func sample() {
        guard archive != nil, let sample = ProcessSample() else { return }
        var resources = archive!.current.report.resources
        resources.samples += 1
        resources.peakFootprintMiB = max(resources.peakFootprintMiB, sample.usage.ri_phys_footprint >> 20)
        if let previous {
            // Treat a reset in a kernel counter as a new baseline.
            func delta(_ current: UInt64, _ last: UInt64) -> UInt64 { current >= last ? current - last : 0 }
            resources.awakeMilliseconds += sample.awake - previous.awake
            resources.cpuMilliseconds += sample.cpu - previous.cpu
            resources.wakeups += delta(sample.usage.ri_interrupt_wkups, previous.usage.ri_interrupt_wkups)
            resources.diskReadKiB += delta(sample.usage.ri_diskio_bytesread >> 10, previous.usage.ri_diskio_bytesread >> 10)
            resources.diskWriteKiB += delta(sample.usage.ri_diskio_byteswritten >> 10, previous.usage.ri_diskio_byteswritten >> 10)
        }
        archive?.current.report.resources = resources
        previous = sample
    }
}
