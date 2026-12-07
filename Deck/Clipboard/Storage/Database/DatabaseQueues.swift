// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

nonisolated struct DatabaseQueues: @unchecked Sendable {
    let serial: DispatchQueue
    let interactive: DispatchQueue
    let background: DispatchQueue
    let reader: DispatchQueue
    let vectorReader: DispatchQueue

    init() {
        let serial = DispatchQueue(label: "com.deck.sqlite.queue.serial", qos: .userInitiated)
        self.serial = serial
        self.interactive = DispatchQueue(label: "com.deck.sqlite.queue.interactive", qos: .userInitiated, target: serial)
        self.background = DispatchQueue(label: "com.deck.sqlite.queue.background", qos: .utility, target: serial)
        self.reader = DispatchQueue(label: "com.deck.sqlite.queue.reader", qos: .userInitiated)
        self.vectorReader = DispatchQueue(label: "com.deck.sqlite.queue.vector-reader", qos: .userInitiated)
    }
}

nonisolated final class SQLWorkBox<T>: @unchecked Sendable {
    let work: () throws -> T

    init(_ work: @escaping () throws -> T) {
        self.work = work
    }
}

nonisolated final class WeakWriterConnection: @unchecked Sendable {
    // After initialization, only the writer queue reads this weak reference.
    private(set) weak var value: Connection?

    init(_ value: Connection) {
        self.value = value
    }
}
