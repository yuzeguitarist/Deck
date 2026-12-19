// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
public import Foundation
import os

/// A network for links of one process, so that an app can be checked without a radio and without a
/// question of the system. Everything above the bytes is as between two devices.
public actor MemoryNetwork {
    private struct Finder: NearbyFinder {
        let network: MemoryNetwork
        let names = NearbyNames(Date())
        let serve: ServeChannel

        func follow(_ plan: FinderPlan) async { await network.follow(plan, self) }
    }

    private var finders: [String: (finder: Finder, plan: FinderPlan)] = [:]
    private var calls: Set<[String]> = []

    public init() {}

    nonisolated func finder(_ link: NearbyLink) -> any NearbyFinder {
        Finder(network: self) { [weak link] in await link?.serve($0, as: $1, met: $2) }
    }

    private func follow(_ plan: FinderPlan, _ finder: Finder) {
        finders[finder.names.device] = plan.isEmpty || plan.isResting ? nil : (finder, plan)
        connect()
    }

    private func connect() {
        for (me, plan) in finders.values {
            for (other, theirs) in finders.values where other.names.device != me.names.device {
                for call in me.names.calls(theirs.announced.map(other.names.name), plan) {
                    let line = [me.names.device, call.id]
                    guard calls.insert(line).inserted else { continue }
                    let (near, far) = MemoryChannel.pair()
                    Task {
                        async let caller = me.serve(near, .caller(call.key)) { _ in }
                        async let host = other.serve(far, nil) { _ in }
                        _ = await (caller, host)
                        try? await Task.sleep(for: .milliseconds(100))
                        calls.remove(line)
                        connect()
                    }
                }
            }
        }
    }
}

extension NearbyLink {
    public init(
        replica: Replica, device: String, model: DeviceProfile.Model, network: MemoryNetwork, secrets: any SecretStore,
        original: @escaping @Sendable (String) async throws -> Original? = { _ in nil }, partials: URL? = nil,
        receive: @escaping @Sendable (Event) async -> Void
    ) {
        self.init(
            replica: replica, device: device, model: model, ways: [.network], secrets: secrets, original: original, partials: partials, profile: .standard,
            makeFinder: { _, link in network.finder(link) }, receive: receive)
    }
}

private struct MemoryChannel: ByteChannel {
    private final class Side: Sendable {
        private struct State {
            var bytes = Data()
            var isClosed = false
            var reader: (count: Int, continuation: CheckedContinuation<Data, any Error>)?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func read(_ count: Int) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { state in
                    state.reader = (count, continuation)
                    Self.move(&state)
                }
            }
        }

        func write(_ data: Data) throws {
            try state.withLock { state in
                guard !state.isClosed else { throw ChannelError.closed }
                state.bytes.append(data)
                Self.move(&state)
            }
        }

        func close() {
            state.withLock { state in
                state.isClosed = true
                Self.move(&state)
            }
        }

        private static func move(_ state: inout State) {
            guard let (count, continuation) = state.reader else { return }
            if state.bytes.count >= count {
                continuation.resume(returning: Data(state.bytes.prefix(count)))
                state.bytes = Data(state.bytes.dropFirst(count))
            } else if state.isClosed {
                continuation.resume(throwing: ChannelError.closed)
            } else {
                return
            }
            state.reader = nil
        }
    }

    let way = NearbyWay.network
    private let incoming: Side
    private let outgoing: Side

    static func pair() -> (MemoryChannel, MemoryChannel) {
        let (a, b) = (Side(), Side())
        return (MemoryChannel(incoming: a, outgoing: b), MemoryChannel(incoming: b, outgoing: a))
    }

    func read(_ count: Int) async throws -> Data { try await incoming.read(count) }
    func write(_ data: Data) async throws { try outgoing.write(data) }

    func close() {
        incoming.close()
        outgoing.close()
    }
}
#endif
