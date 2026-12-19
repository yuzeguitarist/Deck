// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os

/// Observations live as long as the authenticated connection. An unsuccessful source
/// moves behind the other candidates, but can still be the last one that works.
struct SourceQuality {
    private var secondsPerMiB: Double?
    private var failed: ContinuousClock.Instant?

    mutating func record(bytes: Int, elapsed: Duration, complete: Bool, now: ContinuousClock.Instant = .now) {
        guard complete else { failed = now; return }
        failed = nil
        guard bytes >= 256 * 1024, elapsed > .zero else { return }
        let rate = elapsed / .seconds(1) * Double(1024 * 1024) / Double(bytes)
        secondsPerMiB = secondsPerMiB.map { ($0 * 3 + rate) / 4 } ?? rate
    }

    func cost(bytes: Int, now: ContinuousClock.Instant = .now) -> Double {
        if let failed, now < failed + .seconds(30) { return .infinity }
        return (secondsPerMiB ?? 0.1) * Double(bytes) / Double(1024 * 1024)
    }
}

/// Two disjoint ranges written directly to disk. A stopped writer hands off just its
/// unfilled suffix. Only the contiguous prefix is resumable (Ranges.tla).
struct OriginalTransfer: Sendable {
    static let minimum = 8 * 1024 * 1024
    let blob: Replica.Blob
    let size: Int
    let digest: Data
    let file: URL
    let progress: @Sendable (Double) -> Void

    func receive(from first: Exchange, and second: Exchange, firstShare: Double) async throws -> Bool {
        let files = FileManager.default
        if !files.fileExists(atPath: file.path) { files.createFile(atPath: file.path, contents: nil) }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let start = Int(try handle.seekToEnd())
        guard size - start >= Self.minimum else { return false }
        let middle = start + Int(Double(size - start) * firstShare)
        let ranges = [start..<middle, middle..<size]
        let sources = [first, second]
        let offsets = OSAllocatedUnfairLock(initialState: [start, middle])
        @Sendable func take(_ index: Int, from source: Exchange) async -> Bool {
            let lower = offsets.withLock { $0[index] }
            let end = ranges[index].upperBound
            guard lower < end else { return true }
            return await source.ask(for: blob, range: lower..<end, into: file, patience: .seconds(2)) { offset in
                offsets.withLock { positions in
                    positions[index] = offset
                    progress(Double(positions[0] + positions[1] - middle) / Double(size))
                }
            }
        }
        let finished = await withTaskGroup(of: (Int, Bool).self, returning: [Bool].self) { group in
            var finished = [false, false]
            for i in 0..<2 { group.addTask { (i, await take(i, from: sources[i])) } }
            for await (i, ok) in group {
                finished[i] = ok
                let other = 1 - i
                // A much slower path should not determine the tail of the transfer.
                if ok, offsets.withLock({ $0[other] - ranges[other].lowerBound }) < ranges[other].count / 2 {
                    group.cancelAll()
                }
            }
            return finished
        }
        if !Task.isCancelled, let gap = finished.firstIndex(of: false), finished[1 - gap] {
            _ = await take(gap, from: sources[1 - gap])
        }
        let prefix = offsets.withLock { $0[0] == middle ? $0[1] : $0[0] }
        guard prefix == size else {
            do { try handle.truncate(atOffset: UInt64(prefix)) } catch {
                try? files.removeItem(at: file)
                throw error
            }
            return false
        }
        try handle.synchronize()
        let verified = await Original.verifyDigest(ofFile: file, size: size, expected: digest)
        if verified == false { try? files.removeItem(at: file) }
        return verified == true
    }
}
