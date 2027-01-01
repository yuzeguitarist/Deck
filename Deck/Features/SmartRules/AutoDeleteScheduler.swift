// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock

actor AutoDeleteScheduler {
    typealias NowProvider = @Sendable () -> Date
    typealias SleepHandler = @Sendable (UInt64) async throws -> Void
    private var deadlines: [HistoryRowID: Date] = [:]
    private var activeDeletes = 0
    private var timerTask: Task<Void, Never>?
    // Protect against stale timer tasks that were cancelled cooperatively but still
    // reached the actor later.
    private var scheduleGeneration: UInt64 = 0
    private let nowProvider: NowProvider
    private let sleepHandler: SleepHandler
    private let pendingFlag = OSAllocatedUnfairLock(initialState: false)

    init(
        nowProvider: @escaping NowProvider = { Date() },
        sleepHandler: @escaping SleepHandler = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.nowProvider = nowProvider
        self.sleepHandler = sleepHandler
    }

    /// Deadlines live only in this process.
    var hasPending: Bool { !deadlines.isEmpty || activeDeletes > 0 }
    /// Non-blocking snapshot of `hasPending` for synchronous hand-over checks.
    nonisolated var hasPendingSync: Bool { pendingFlag.withLock { $0 } }

    private func publishPendingState() {
        let pending = hasPending
        pendingFlag.withLock { $0 = pending }
    }

    func schedule(itemId: Int64, minutes: Int, storageGeneration: UInt64 = DeckSQLManager.shared.currentStorageGeneration) {
        let row = HistoryRowID(id: itemId, storageGeneration: storageGeneration)
        deadlines[row] = nowProvider().addingTimeInterval(TimeInterval(max(minutes, 1)) * 60)
        rescheduleIfNeeded()
    }

    func cancel(_ row: HistoryRowID) -> Bool {
        guard deadlines.removeValue(forKey: row) != nil else { return false }
        rescheduleIfNeeded()
        return true
    }

    private func rescheduleIfNeeded() {
        timerTask?.cancel()
        timerTask = nil
        scheduleGeneration &+= 1
        let generation = scheduleGeneration
        publishPendingState()

        guard let next = deadlines.values.min() else { return }
        let delay = next.timeIntervalSince(nowProvider())
        if delay <= 0 {
            timerTask = Task(priority: .utility) { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.fire(scheduledGeneration: generation)
            }
            return
        }

        let maxSeconds = Double(UInt64.max).nextDown / 1_000_000_000.0
        let clampedSeconds = min(delay, maxSeconds)
        let sleepNanos = UInt64(clampedSeconds * 1_000_000_000)

        timerTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                try await self.sleepHandler(sleepNanos)
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                return
            }

            await self.fire(scheduledGeneration: generation)
        }
    }

    private func fire(scheduledGeneration: UInt64) async {
        guard scheduledGeneration == scheduleGeneration else { return }
        timerTask = nil

        let now = nowProvider()
        let due = deadlines.compactMap { row, deadline in deadline <= now ? row : nil }
        for row in due { deadlines[row] = nil }
        activeDeletes += due.count
        publishPendingState()

        for row in due {
            await DeckDataStore.shared.deleteForSmartRule(row)
            activeDeletes -= 1
        }

        rescheduleIfNeeded()
    }
}
