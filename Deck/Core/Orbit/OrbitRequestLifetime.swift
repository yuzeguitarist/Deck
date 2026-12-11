// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import os.lock

/// Limits when an Orbit request may begin a write after an asynchronous step.
nonisolated final class OrbitRequestLifetime: Sendable {
    private let deadline: ContinuousClock.Instant
    private let closed = OSAllocatedUnfairLock(initialState: false)

    init(acceptedAt: ContinuousClock.Instant) {
        // The installed Orbit client waits two seconds for a response. Leave time for delivery.
        deadline = acceptedAt.advanced(by: .milliseconds(1500))
    }

    func close() {
        closed.withLock { $0 = true }
    }

    func isOpen(at now: ContinuousClock.Instant = .now) -> Bool {
        now < deadline && closed.withLock { !$0 }
    }
}

/// Holds a successful fresh approval for one retry of the original action.
nonisolated struct OrbitMutationRetryGrant {
    enum Action: Equatable {
        case delete([String])
        case copy(String)
    }

    private let action: Action
    private let deadline: ContinuousClock.Instant
    private var consumed = false

    init?(
        for action: Action,
        expiredRequest: OrbitRequestLifetime,
        at now: ContinuousClock.Instant = .now
    ) {
        guard !expiredRequest.isOpen(at: now) else { return nil }
        self.action = action
        deadline = now.advanced(by: .seconds(10))
    }

    mutating func consume(
        for action: Action,
        request: OrbitRequestLifetime,
        at now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard !consumed, self.action == action, now < deadline, request.isOpen(at: now) else { return false }
        consumed = true
        return true
    }
}
