// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

nonisolated struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
