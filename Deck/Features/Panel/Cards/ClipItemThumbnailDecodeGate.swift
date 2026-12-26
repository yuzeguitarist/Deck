// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os

/// Bounded concurrent decode permit gate with scroll-velocity dwell gating and
/// deterministic synchronous cancellation (verified against `ImagePipelineLifecycle.tla`).
///
/// Key invariants:
/// - `DecodeLimit = 2` keeps the peak of simultaneous 4K/5K PNG decodes low and still fills a screen of
///   cards while the panel slides in (`ImagePipelineLifecycle-limit2-safe.cfg`).
/// - `beginFastScroll()` synchronously cancels non-bypass waiters, while `bypassFastScroll`
///   waiters (such as explicit preview opens) remain eligible for immediate wakeup in `release()`.
/// - `endFastScroll()` defensively wakes up to `available` queued waiters if the panel is open.
/// - `WaiterToken` eliminates the Swift concurrency cancel-before-enqueue race with zero Task allocations.
nonisolated final class ClipItemThumbnailDecodeGate: @unchecked Sendable {
    static let shared = ClipItemThumbnailDecodeGate()

    private final class WaiterToken: @unchecked Sendable {
        enum State {
            case initial
            case waiting(CheckedContinuation<Bool, Never>)
            case resolved
        }

        let priority: TaskPriority
        let bypassFastScroll: Bool
        var state: State = .initial

        init(priority: TaskPriority, bypassFastScroll: Bool) {
            self.priority = priority
            self.bypassFastScroll = bypassFastScroll
        }
    }

    private struct GateState {
        let limit: Int
        var available: Int
        var isScrollingFast = false
        var isPanelClosing = false
        var waiters: [WaiterToken] = []
    }

    private let lock = OSAllocatedUnfairLock(
        initialState: GateState(limit: 2, available: 2)
    )

    private init() {}

    var isScrollingFast: Bool {
        lock.withLock { $0.isScrollingFast }
    }

    var isPanelClosing: Bool {
        lock.withLock { $0.isPanelClosing }
    }

    /// Marks the start of high-velocity scrolling and synchronously cancels non-bypass queued waiters.
    func beginFastScroll() {
        let toCancel: [CheckedContinuation<Bool, Never>] = lock.withLock { state in
            guard !state.isScrollingFast else { return [] }
            state.isScrollingFast = true
            return Self.drainWaiters(&state, includeBypass: false)
        }
        for continuation in toCancel {
            continuation.resume(returning: false)
        }
    }

    /// Marks scroll dwell settled and defensively wakes any queued waiters up to `available`.
    func endFastScroll() {
        let toWake: [CheckedContinuation<Bool, Never>] = lock.withLock { state in
            state.isScrollingFast = false
            guard !state.isPanelClosing else { return [] }
            var resumed: [CheckedContinuation<Bool, Never>] = []
            while state.available > 0, !state.waiters.isEmpty {
                let waiter = state.waiters.removeFirst()
                if case .waiting(let continuation) = waiter.state {
                    waiter.state = .resolved
                    state.available -= 1
                    resumed.append(continuation)
                }
            }
            return resumed
        }
        for continuation in toWake {
            continuation.resume(returning: true)
        }
    }

    /// Marks panel teardown and synchronously cancels every queued decode waiter.
    func beginPanelClose() {
        let toCancel: [CheckedContinuation<Bool, Never>] = lock.withLock { state in
            state.isPanelClosing = true
            state.isScrollingFast = false
            return Self.drainWaiters(&state, includeBypass: true)
        }
        for continuation in toCancel {
            continuation.resume(returning: false)
        }
    }

    /// Re-enables decode permits when the panel opens.
    func reopenPanel() {
        lock.withLock { state in
            state.isPanelClosing = false
            state.isScrollingFast = false
        }
    }

    func acquire(priority: TaskPriority = .utility, bypassFastScroll: Bool = false) async -> Bool {
        if Task.isCancelled { return false }

        let fastResult: Bool? = lock.withLock { state in
            if state.isPanelClosing || (!bypassFastScroll && state.isScrollingFast) {
                return false
            }
            if state.available > 0 {
                state.available -= 1
                return true
            }
            return nil
        }
        if let fastResult { return fastResult }

        let token = WaiterToken(priority: priority, bypassFastScroll: bypassFastScroll)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let immediateResult: Bool? = lock.withLock { state in
                    if case .resolved = token.state {
                        return false
                    }
                    if Task.isCancelled || state.isPanelClosing || (!bypassFastScroll && state.isScrollingFast) {
                        token.state = .resolved
                        return false
                    }
                    if state.available > 0 {
                        state.available -= 1
                        token.state = .resolved
                        return true
                    }
                    token.state = .waiting(continuation)
                    let insertIndex = state.waiters.firstIndex { $0.priority < priority } ?? state.waiters.endIndex
                    state.waiters.insert(token, at: insertIndex)
                    return nil
                }
                if let immediateResult {
                    continuation.resume(returning: immediateResult)
                }
            }
        } onCancel: {
            let continuationToCancel: CheckedContinuation<Bool, Never>? = self.lock.withLock { state in
                switch token.state {
                case .initial:
                    token.state = .resolved
                    return nil
                case .waiting(let continuation):
                    token.state = .resolved
                    if let idx = state.waiters.firstIndex(where: { $0 === token }) {
                        state.waiters.remove(at: idx)
                    }
                    return continuation
                case .resolved:
                    return nil
                }
            }
            continuationToCancel?.resume(returning: false)
        }
    }

    func release() {
        let nextContinuation: CheckedContinuation<Bool, Never>? = lock.withLock { state in
            if !state.isPanelClosing {
                while let idx = state.waiters.firstIndex(where: { !state.isScrollingFast || $0.bypassFastScroll }) {
                    let waiter = state.waiters.remove(at: idx)
                    if case .waiting(let continuation) = waiter.state {
                        waiter.state = .resolved
                        return continuation
                    }
                }
            }
            state.available = min(state.available + 1, state.limit)
            return nil
        }
        nextContinuation?.resume(returning: true)
    }

    private static func drainWaiters(_ state: inout GateState, includeBypass: Bool) -> [CheckedContinuation<Bool, Never>] {
        guard !state.waiters.isEmpty else { return [] }
        var continuations: [CheckedContinuation<Bool, Never>] = []
        var kept: [WaiterToken] = []
        continuations.reserveCapacity(state.waiters.count)
        for waiter in state.waiters {
            if includeBypass || !waiter.bypassFastScroll {
                if case .waiting(let continuation) = waiter.state {
                    waiter.state = .resolved
                    continuations.append(continuation)
                }
            } else {
                kept.append(waiter)
            }
        }
        state.waiters = kept
        return continuations
    }
}
