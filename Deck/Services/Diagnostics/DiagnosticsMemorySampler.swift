// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Darwin.Mach

struct DiagnosticsMemorySample: Codable, Sendable {
    let ts: Int64
    let resident: UInt64
    let footprint: UInt64
    let virtualSize: UInt64
    let compressed: UInt64
}

nonisolated final class DiagnosticsMemorySampler: @unchecked Sendable {
    static let shared = DiagnosticsMemorySampler()

    private let queue = DispatchQueue(label: "com.deck.diagnostics.memory", qos: .utility)
    private let queueKey = DispatchSpecificKey<Void>()
    private var timer: DispatchSourceTimer?
    private var samples: [DiagnosticsMemorySample] = []
    /// Reduce disk IO: persist samples every N ticks instead of every minute.
    private let saveEveryNSamples = 5
    private var pendingSaveCount = 0
    private var hasLoaded = false

    private let maxSamples = 1440
    private let retentionSeconds: Int64 = 24 * 60 * 60

    private init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.loadSamplesIfNeeded()
            self.recordSampleIfNeeded(force: true)
            self.scheduleTimer()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            // Flush pending samples before stopping to avoid writing every minute.
            if self.pendingSaveCount > 0 {
                self.saveSamples()
                self.pendingSaveCount = 0
            }
            self.timer?.cancel()
            self.timer = nil
        }
    }

    func readSamples(from: Date, to: Date) -> [DiagnosticsMemorySample] {
        let rangeStart = Int64(from.timeIntervalSince1970)
        let rangeEnd = Int64(to.timeIntervalSince1970)
        let readBlock = {
            self.loadSamplesIfNeeded()
            self.pruneSamples(now: Date())
            return self.samples.filter { $0.ts >= rangeStart && $0.ts <= rangeEnd }
        }

        if isOnQueue {
            return readBlock()
        }

        return queue.sync {
            readBlock()
        }
    }

    private func scheduleTimer() {
        timer?.cancel()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        let now = Date()
        let next = nextMinuteBoundary(after: now)
        let delay = max(1, next.timeIntervalSince(now))

        timer.schedule(deadline: .now() + delay, repeating: .seconds(60), leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            self?.recordSampleIfNeeded(force: false)
        }
        timer.resume()
        self.timer = timer
    }

    private func nextMinuteBoundary(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.nextDate(
            after: date,
            matching: DateComponents(second: 0),
            matchingPolicy: .nextTime
        ) ?? date.addingTimeInterval(60)
    }

    // MARK: - Sampling

    private func recordSampleIfNeeded(force: Bool) {
        guard DeckUserDefaults.diagnosticsUploadEnabled else { return }
        loadSamplesIfNeeded()

        if !force, let last = samples.last {
            let nowTs = Int64(Date().timeIntervalSince1970)
            if nowTs - last.ts < 50 {
                return
            }
        }

        guard let sample = captureSample() else { return }
        samples.append(sample)
        pruneSamples(now: Date())

        pendingSaveCount += 1
        if pendingSaveCount >= saveEveryNSamples {
            saveSamples()
            pendingSaveCount = 0
        }
    }

    private func captureSample() -> DiagnosticsMemorySample? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.size)
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return nil }

        return DiagnosticsMemorySample(
            ts: Int64(Date().timeIntervalSince1970),
            resident: info.resident_size,
            footprint: info.phys_footprint,
            virtualSize: info.virtual_size,
            compressed: info.compressed
        )
    }

    private func pruneSamples(now: Date) {
        let cutoff = Int64(now.timeIntervalSince1970) - retentionSeconds
        samples = samples.filter { $0.ts >= cutoff }
        if samples.count > maxSamples {
            samples = Array(samples.suffix(maxSamples))
        }
    }

    // MARK: - Storage

    private func loadSamplesIfNeeded() {
        guard !hasLoaded else { return }
        defer { hasLoaded = true }

        guard let url = samplesFileURL(),
              FileManager.default.fileExists(atPath: url.path) else {
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            let loaded = try decoder.decode([DiagnosticsMemorySample].self, from: data)
            samples = loaded.sorted { $0.ts < $1.ts }
            pruneSamples(now: Date())
        } catch {
            samples = []
        }
    }

    private func saveSamples() {
        guard let url = samplesFileURL() else { return }
        do {
            let encoder = JSONEncoder()
            let data = try encoder.encode(samples)
            try data.write(to: url, options: .atomic)
        } catch {
            // Ignore persistence failures for diagnostics sampling.
        }
    }

    private func samplesFileURL() -> URL? {
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }

        let dir = appSupport.appendingPathComponent("Deck/Diagnostics", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return dir.appendingPathComponent("memory_samples.json")
    }

    private var isOnQueue: Bool {
        DispatchQueue.getSpecific(key: queueKey) != nil
    }
}
