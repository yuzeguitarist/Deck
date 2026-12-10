// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock

actor AutoDeleteScheduler {
    struct Entry {
        let deadline: Date
        let itemId: Int64
        let token: UUID
    }

    typealias NowProvider = @Sendable () -> Date
    typealias SleepHandler = @Sendable (UInt64) async throws -> Void
    typealias DeleteHandler = @Sendable (Int64) async -> Void

    private var entries: [Entry] = []
    private var activeTokenByItem: [Int64: UUID] = [:]
    private var activeDeletes = 0
    private var timerTask: Task<Void, Never>?
    // Protect against stale timer tasks that were cancelled cooperatively but still
    // reached the actor later.
    private var scheduleGeneration: UInt64 = 0
    private let nowProvider: NowProvider
    private let sleepHandler: SleepHandler
    private let deleteHandler: DeleteHandler
    private let pendingFlag = OSAllocatedUnfairLock(initialState: false)

    init(
        nowProvider: @escaping NowProvider = { Date() },
        sleepHandler: @escaping SleepHandler = { try await Task.sleep(nanoseconds: $0) },
        deleteHandler: @escaping DeleteHandler = { id in
            await DeckDataStore.shared.deleteItemById(id: id, isUpkeep: true)
        }
    ) {
        self.nowProvider = nowProvider
        self.sleepHandler = sleepHandler
        self.deleteHandler = deleteHandler
    }

    /// Deadlines live only in this process.
    var hasPending: Bool { !entries.isEmpty || activeDeletes > 0 }
    /// Non-blocking snapshot of `hasPending` for synchronous hand-over checks.
    nonisolated var hasPendingSync: Bool { pendingFlag.withLock { $0 } }

    private func publishPendingState() {
        let pending = !entries.isEmpty || activeDeletes > 0
        pendingFlag.withLock { $0 = pending }
    }

    func schedule(itemId: Int64, minutes: Int) {
        let clampedMinutes = max(minutes, 1)
        let token = UUID()
        activeTokenByItem[itemId] = token
        let deadline = nowProvider().addingTimeInterval(TimeInterval(clampedMinutes * 60))
        entries.append(Entry(deadline: deadline, itemId: itemId, token: token))
        publishPendingState()
        rescheduleIfNeeded()
    }

    func cancel(itemId: Int64) -> Bool {
        let existed = activeTokenByItem.removeValue(forKey: itemId) != nil
        if existed {
            entries.removeAll { $0.itemId == itemId }
            publishPendingState()
            rescheduleIfNeeded()
        }
        return existed
    }

    private func rescheduleIfNeeded() {
        timerTask?.cancel()
        timerTask = nil
        scheduleGeneration &+= 1
        let generation = scheduleGeneration
        entries.removeAll { activeTokenByItem[$0.itemId] != $0.token }
        publishPendingState()

        guard !entries.isEmpty else { return }

        let now = nowProvider()
        if entries.contains(where: { $0.deadline <= now }) {
            timerTask = Task(priority: .utility) { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.fire(scheduledGeneration: generation)
            }
            return
        }

        guard let next = entries.min(by: { $0.deadline < $1.deadline }) else { return }
        let delay = max(0, next.deadline.timeIntervalSinceNow)
        let maxSeconds = Double(UInt64.max) / 1_000_000_000.0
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
        var dueIds: [Int64] = []

        for entry in entries where entry.deadline <= now {
            if activeTokenByItem[entry.itemId] == entry.token {
                dueIds.append(entry.itemId)
                activeTokenByItem.removeValue(forKey: entry.itemId)
            }
        }

        entries.removeAll { $0.deadline <= now || activeTokenByItem[$0.itemId] != $0.token }
        if !dueIds.isEmpty {
            activeDeletes += 1
        }
        publishPendingState()

        if !dueIds.isEmpty {
            defer {
                activeDeletes = max(0, activeDeletes - 1)
                publishPendingState()
            }
            for id in dueIds {
                await deleteHandler(id)
                await MainActor.run {
                    log.info("Auto-deleted item \(id)")
                }
            }
        }

        rescheduleIfNeeded()
    }
}
