// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// One turn of a session at a time.

import Foundation

/// Lets one turn of a session run at a time: a turn sent while the one before it is still being
/// stopped waits for it to end.
actor AgentTurnQueue {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ turn: @Sendable () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer { leave() }
        try Task.checkCancellation()
        return try await turn()
    }

    private func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
