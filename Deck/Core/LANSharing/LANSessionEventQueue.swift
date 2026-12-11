// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Completes each session event before the next event can observe session state.
@MainActor
final class LANSessionEventQueue {
    private var tail: Task<Void, Never>?

    @discardableResult
    func append(_ handle: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let next = Task {
            await previous?.value
            await handle()
        }
        tail = next
        return next
    }
}
