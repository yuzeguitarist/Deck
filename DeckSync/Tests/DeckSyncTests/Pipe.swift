// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing
import os

@testable import DeckSync

/// A connection in memory. It has room for some bytes, can be slow, and can end in the middle.
final class Pipe: ByteChannel, @unchecked Sendable {
    /// One direction.
    private final class Side: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        private var isClosed = false
        private var isPaused = false
        private var reader: (count: Int?, continuation: CheckedContinuation<Data, any Error>)?
        private var writer: (data: Data, continuation: CheckedContinuation<Void, any Error>)?
        private let room: Int
        private(set) var total = 0

        init(room: Int) { self.room = room }

        func read(_ count: Int?) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if isClosed { return continuation.resume(throwing: ChannelError.closed) }
                    reader = (count, continuation)
                    move()
                }
            }
        }

        func write(_ data: Data) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                lock.withLock {
                    if isClosed { return continuation.resume(throwing: ChannelError.closed) }
                    writer = (data, continuation)
                    total += data.count
                    move()
                }
            }
        }

        var isOver: Bool { lock.withLock { isClosed } }

        func pause(_ paused: Bool) {
            lock.withLock {
                isPaused = paused
                move()
            }
        }

        private func move() {
            guard !isPaused else { return }
            var isMoving = true
            while isMoving {
                isMoving = false
                if let (data, continuation) = writer, bytes.count < max(room, reader?.count ?? 0) {
                    bytes.append(data)
                    writer = nil
                    continuation.resume()
                    isMoving = true
                }
                if let (requested, continuation) = reader, bytes.count >= (requested ?? 1) {
                    let count = requested ?? bytes.count
                    reader = nil
                    continuation.resume(returning: Data(bytes.prefix(count)))
                    bytes = Data(bytes.dropFirst(count))
                    isMoving = true
                }
            }
        }

        func close() {
            lock.withLock {
                isClosed = true
                reader?.continuation.resume(throwing: ChannelError.closed)
                writer?.continuation.resume(throwing: ChannelError.closed)
                (reader, writer) = (nil, nil)
            }
        }
    }

    let way: NearbyWay
    private let incoming: Side
    private let outgoing: Side
    /// Bytes in a second.
    private let speed: Double?

    private init(_ incoming: Side, _ outgoing: Side, way: NearbyWay, speed: Double?) {
        self.incoming = incoming
        self.outgoing = outgoing
        self.way = way
        self.speed = speed
    }

    /// - Parameter speed: Bytes in a second in each direction, or nil for as fast as it goes.
    static func pair(_ way: NearbyWay = .network, speed: Double? = nil, room: Int = 32 * 1024) -> (Pipe, Pipe) {
        let (a, b) = (Side(room: room), Side(room: room))
        return (Pipe(a, b, way: way, speed: speed), Pipe(b, a, way: way, speed: speed))
    }

    /// What this end has written.
    var written: Int { outgoing.total }

    func pause(_ paused: Bool) { outgoing.pause(paused) }

    func read(_ count: Int) async throws -> Data { try await incoming.read(count) }

    func readAvailable() async throws -> Data { try await incoming.read(nil) }

    func write(_ data: Data) async throws {
        if let speed { try await Task.sleep(for: .seconds(Double(data.count) / speed), tolerance: .zero) }
        try await outgoing.write(data)
    }

    private let holding = OSAllocatedUnfairLock(initialState: (isHeld: false, wantsToClose: false))

    /// The app at this end is stopped: it reads and writes nothing, and closes nothing before it goes on.
    func hold(_ isHeld: Bool) {
        let isOver = holding.withLock { state in
            state.isHeld = isHeld
            return !isHeld && state.wantsToClose
        }
        if isOver { return close() }
        incoming.pause(isHeld)
        outgoing.pause(isHeld)
    }

    var isClosed: Bool { incoming.isOver }

    var wantsToClose: Bool { holding.withLock { $0.wantsToClose } }

    /// Ends both directions for both ends, like a device that goes out of reach.
    func close() {
        let waits = holding.withLock { state in
            if state.isHeld { state.wantsToClose = true }
            return state.isHeld
        }
        guard !waits else { return }
        incoming.close()
        outgoing.close()
    }
}

/// Where a device keeps its secrets, in memory.
final class SecretBox: SecretStore, @unchecked Sendable {
    struct Failure: Error {}

    private let lock = NSLock()
    private var items: [String: Data]
    /// Fails as the Keychain does before the first unlock.
    var isLocked = false
    private(set) var writes = 0

    init(_ items: [String: Data] = [:]) { self.items = items }

    func read(_ name: String) throws -> Data? {
        try lock.withLock {
            if isLocked { throw Failure() }
            return items[name]
        }
    }

    func write(_ name: String, _ data: Data?) throws {
        try lock.withLock {
            if isLocked { throw Failure() }
            items[name] = data
            writes += 1
        }
    }

    /// For backups.
    var all: [String: Data] {
        get { lock.withLock { items } }
        set { lock.withLock { items = newValue } }
    }

    var pairedKey: VaultKey? { all["paired-key"].flatMap(VaultKey.init) }
}

extension Trait where Self == ConditionTrait {
    /// A test that measures and prints how long something takes. DECK_BENCHMARKS=1 runs it.
    static var measurement: Self {
        .enabled(if: ProcessInfo.processInfo.environment["DECK_BENCHMARKS"] != nil, "a measurement")
    }
}

/// Waits until something is true.
func eventually(_ limit: Duration = .seconds(10), _ condition: () async throws -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if try await condition() { return true }
        try await Task.sleep(for: .milliseconds(5))
    }
    return try await condition()
}
