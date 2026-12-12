// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import CryptoKit
import Foundation
import SQLite3

extension MemOptBenchmark {
    nonisolated struct MemorySample: Sendable {
        var phys: UInt64
        var rss: UInt64
        var mallocInUse: UInt64
        var sqliteMem: Int64
        var sqliteHighwater: Int64
    }

    nonisolated final class PanelMemoryHold: @unchecked Sendable {
        static let shared = PanelMemoryHold()
        var sample: MemorySample?
        var peakPhys: UInt64 = 0
        var peakRSS: UInt64 = 0
        weak var sampler: PeakSampler?

        func clear() {
            sample = nil
            peakPhys = 0
            peakRSS = 0
        }
    }

    nonisolated final class PeakSampler: @unchecked Sendable {
        private let lock = NSLock()
        private var running = true
        private var phys: UInt64 = 0
        private var rss: UInt64 = 0
        private var graphics: UInt64 = 0

        func start() {
            let seed = MemoryProbe.sampleFastFootprint()
            note(seed)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                while let self, self.isRunning {
                    self.note(MemoryProbe.sampleFastFootprint())
                    Thread.sleep(forTimeInterval: 0.020)
                }
            }
        }

        func checkpoint() -> (phys: UInt64, rss: UInt64) {
            lock.lock()
            let phys = self.phys
            let rss = self.rss
            lock.unlock()
            return (phys, rss)
        }

        func peakGraphics() -> UInt64 {
            lock.lock()
            let graphics = self.graphics
            lock.unlock()
            return graphics
        }

        func stop(floor: MemorySample) -> (phys: UInt64, rss: UInt64) {
            lock.lock()
            running = false
            let phys = max(self.phys, floor.phys)
            let rss = max(self.rss, floor.rss)
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.025)
            let tail = MemoryProbe.sampleFastFootprint()
            note(tail)
            return (max(phys, tail.phys), max(rss, tail.rss))
        }

        private var isRunning: Bool {
            lock.lock()
            defer { lock.unlock() }
            return running
        }

        private func note(_ sample: (phys: UInt64, rss: UInt64, graphics: UInt64)) {
            lock.lock()
            phys = max(phys, sample.phys)
            rss = max(rss, sample.rss)
            graphics = max(graphics, sample.graphics)
            lock.unlock()
        }
    }

    nonisolated enum MemoryProbe {
        /// Lightweight lock-free Mach VM snapshot (no malloc_zone_statistics segment walk).
        static func sampleFastFootprint() -> (phys: UInt64, rss: UInt64, graphics: UInt64) {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
            let vmResult = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard vmResult == KERN_SUCCESS else { return (0, 0, 0) }
            let gfx = info.ledger_tag_graphics_footprint > 0 ? UInt64(info.ledger_tag_graphics_footprint) : 0
            return (UInt64(info.phys_footprint), UInt64(info.resident_size), gfx)
        }

        static func sample() -> MemorySample {
            let fast = sampleFastFootprint()
            var stats = malloc_statistics_t()
            malloc_zone_statistics(nil, &stats)

            var sqliteCurrent: Int64 = 0
            var sqliteHigh: Int64 = 0
            sqlite3_status64(SQLITE_STATUS_MEMORY_USED, &sqliteCurrent, &sqliteHigh, 0)

            return MemorySample(
                phys: fast.phys,
                rss: fast.rss,
                mallocInUse: UInt64(stats.size_in_use),
                sqliteMem: sqliteCurrent,
                sqliteHighwater: sqliteHigh
            )
        }
    }

    @MainActor
    static func measure(
        name: String,
        _ body: () async throws -> ([Double], String, Int)
    ) async throws -> ScenarioReport {
        await cleanupTransientCaches()
        let before = MemoryProbe.sample()
        let sampler = PeakSampler()
        PanelMemoryHold.shared.clear()
        PanelMemoryHold.shared.sampler = sampler
        sampler.start()
        let (latency, canonical, count) = try await body()
        let peak = sampler.stop(floor: before)
        if PanelMemoryHold.shared.sample == nil {
            malloc_zone_pressure_relief(malloc_default_zone(), 0)
        }
        let after = MemoryProbe.sample()
        let held = PanelMemoryHold.shared.sample
        let heldPeakPhys = PanelMemoryHold.shared.peakPhys
        let heldPeakRSS = PanelMemoryHold.shared.peakRSS
        PanelMemoryHold.shared.sampler = nil
        PanelMemoryHold.shared.clear()
        await cleanupTransientCaches()
        let physAfter = held?.phys ?? after.phys
        let rssAfter = held?.rss ?? after.rss
        let mallocAfter = held?.mallocInUse ?? after.mallocInUse
        let physPeak = held == nil ? max(peak.phys, after.phys) : max(heldPeakPhys, physAfter)
        let rssPeak = held == nil ? max(peak.rss, after.rss) : max(heldPeakRSS, rssAfter)
        return ScenarioReport(
            name: name,
            phys_before: before.phys,
            phys_peak: physPeak,
            phys_after: physAfter,
            rss_before: before.rss,
            rss_peak: rssPeak,
            rss_after: rssAfter,
            malloc_in_use: mallocAfter,
            sqlite_mem: after.sqliteMem,
            sqlite_highwater: after.sqliteHighwater,
            latency_ms: latency,
            canonical_sha256: SHA256Hex(canonical),
            result_count: count
        )
    }

    @MainActor
    static func cleanupTransientCaches() async {
        let store = DeckDataStore.shared
        if store.isPanelActive {
            store.setPanelActive(false)
        }
        SearchService.shared.clearPreparedTextCache()
        SemanticSearchService.shared.clearCache()
        DeckSQLManager.shared.clearSearchCache()
        await SmartContentCache.shared.clearAll()
        await DeckSQLManager.shared.shrinkMemory()
    }

    static func canonicalText(_ items: [ClipboardItem]) -> String {
        items.map { item in
            [
                String(item.id ?? -1),
                item.uniqueId,
                String(item.timestamp),
                item.itemType.rawValue,
                item.appName,
                item.customTitle ?? "",
                String(item.contentLength),
                SHA256Hex(item.searchText)
            ].joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func SHA256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func elapsedMillis(since start: UInt64) -> Double {
        millis(from: start, to: DispatchTime.now().uptimeNanoseconds)
    }

    static func millis(from start: UInt64, to finish: UInt64) -> Double {
        Double(finish - start) / 1_000_000
    }

    @MainActor
    static func wait(_ timeout: TimeInterval, _ predicate: @MainActor () -> Bool) async -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }

    struct BenchError: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }
}

extension JSONEncoder {
    static let pretty: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
}
#endif
