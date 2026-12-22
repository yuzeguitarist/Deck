// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

@testable import DeckSync

/// Devices that can find each other, in memory. Who is in reach of whom over which way can change at
/// any moment.
actor Room {
    private struct Pair: Hashable {
        let a: String, b: String
        let way: NearbyWay
        let isForCode: Bool
        init(_ a: String, _ b: String, _ way: NearbyWay, isForCode: Bool = false) { (self.a, self.b, self.way, self.isForCode) = (min(a, b), max(a, b), way, isForCode) }
    }

    struct Finder: NearbyFinder {
        let room: Room
        let device: String
        let way: NearbyWay
        let names = NearbyNames(Date())
        let serve: ServeChannel
        func follow(_ plan: FinderPlan) async { await room.follow(plan, self) }
    }

    private var finders: [String: (finder: Finder, plan: FinderPlan)] = [:]
    private var unreachable: Set<Pair> = []
    private var lines: [Pair: (Pipe, Pipe)] = [:]
    private(set) var calls: [String] = []
    private(set) var pipes: [Pipe] = []
    private let speed: Double?
    private let networkSpeed: Double?

    /// - Parameter speed: Of Bluetooth, in bytes a second.
    init(speed: Double? = nil, networkSpeed: Double? = nil) {
        self.speed = speed
        self.networkSpeed = networkSpeed
    }

    nonisolated func finder(_ device: String, _ way: NearbyWay, _ link: NearbyLink) -> any NearbyFinder {
        Finder(room: self, device: device, way: way) { [weak link] in await link?.serve($0, as: $1, met: $2) }
    }

    func setReach(_ a: String, _ b: String, _ way: NearbyWay, _ isInReach: Bool) {
        let pair = Pair(a, b, way)
        if isInReach {
            unreachable.remove(pair)
            look()
        } else {
            unreachable.insert(pair)
            lines[pair]?.0.close()
        }
    }

    /// Ends all connections. They begin again a moment later.
    func cut(_ way: NearbyWay) { for (pair, line) in lines where pair.way == way { line.0.close() } }

    /// Leave the connection open, but do not finish any writes until it recovers.
    func pause(_ way: NearbyWay, _ paused: Bool) {
        for pipe in pipes where pipe.way == way { pipe.pause(paused) }
    }

    func written(_ way: NearbyWay) -> Int { pipes.filter { $0.way == way }.reduce(0) { $0 + $1.written } }

    func written(_ a: String, _ b: String) -> Int {
        guard let (left, right) = lines[Pair(a, b, .network)] else { return 0 }
        return left.written + right.written
    }

    fileprivate func follow(_ plan: FinderPlan, _ finder: Finder) {
        // By its random name: a device that was stopped may come after the next one with the same id.
        finders["\(finder.names.device) \(finder.way)"] = (finder, plan.isResting && finder.way == .network ? FinderPlan() : plan)
        look()
    }

    private func look() {
        let all = Array(finders.values)
        // An app in the background opens nothing by itself.
        for (me, plan) in all where !plan.isResting {
            for (other, theirs) in all where other.way == me.way && other.device != me.device {
                guard !unreachable.contains(Pair(me.device, other.device, me.way)) else { continue }
                for next in me.names.calls(theirs.announced.map(other.names.name), plan) {
                    let key = next.key
                    let pair = Pair(me.device, other.device, me.way, isForCode: key == plan.scanned)
                    guard lines[pair] == nil else { continue }
                    let ends = Pipe.pair(me.way, speed: me.way == .bluetooth ? speed : networkSpeed, room: me.way == .bluetooth ? 4096 : 64 * 1024)
                    lines[pair] = ends
                    pipes += [ends.0, ends.1]
                    calls.append("\(me.device) calls \(other.device) over \(me.way)")
                    Task {
                        async let call = me.serve(ends.0, .caller(key)) { _ in }
                        async let answer = other.serve(ends.1, nil) { _ in }
                        _ = await (call, answer)
                        try? await Task.sleep(for: .milliseconds(30))
                        ended(pair)
                    }
                }
            }
        }
    }

    private func ended(_ pair: Pair) {
        lines[pair] = nil
        look()
    }
}

/// A device with a replica and a link, and what the link told its app.
final class Device: Sendable {
    actor Log {
        private(set) var relays: [RelayMessage] = []
        private(set) var keyboards: [(from: String, payload: Data)] = []
        private(set) var peers: [String: NearbyWay] = [:]
        private(set) var joined: [String] = []
        private(set) var bluetooth: [BluetoothState] = []
        private(set) var changed: [String] = []
        private var originals: [String: Original] = [:]

        func take(_ event: NearbyLink.Event) {
            switch event {
            case .relay(let message): relays.append(message)
            case .keyboard(from: let device, let payload): keyboards.append((device, payload))
            case .peers(let peers): self.peers = peers
            case .joined(let device): joined.append(device)
            case .bluetooth(let state): bluetooth.append(state)
            case .identityChanged(let device): changed.append(device)
            }
        }

        func put(_ data: Data, for id: String) { originals[id] = .data(data) }
        func put(_ original: Original, for id: String) { originals[id] = original }
        func original(_ id: String) -> Original? { originals[id] }
    }

    let name: String
    let replica: Replica
    let link: NearbyLink
    let log: Log
    let secrets: SecretBox
    let model: DeviceProfile.Model
    /// Where its downloads grow.
    let partials: URL

    init(
        _ name: String, _ number: UInt64, model: DeviceProfile.Model = .mac, ways: Set<NearbyWay> = [.network, .bluetooth], paired: VaultKey? = nil,
        profile: CryptoProfile = .quick, secrets: SecretBox = SecretBox(), lowPower: Bool = false,
        receiveKeyboard: (@Sendable (String, Data) async -> Bool)? = nil,
        makeFinder: @escaping @Sendable (String, NearbyWay, NearbyLink) -> any NearbyFinder
    ) throws {
        let log = Log()
        let replica = try Replica(path: ":memory:", device: number)
        let partials = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)", directoryHint: .isDirectory)
        self.partials = partials
        self.name = name
        self.model = model
        self.replica = replica
        self.log = log
        if let paired { secrets.all["paired-key"] = paired.bytes }
        self.secrets = secrets
        link = NearbyLink(
            replica: replica, device: name, model: model, ways: ways, secrets: secrets, original: { await log.original($0) }, partials: partials,
            profile: profile, isLowPower: { lowPower },
            makeFinder: { makeFinder(name, $0, $1) }, receive: { event in
                if case .keyboard(let from, let payload) = event, let receiveKeyboard {
                    _ = await receiveKeyboard(from, payload)
                } else {
                    await log.take(event)
                }
            })
    }

    convenience init(
        _ name: String, _ number: UInt64, in room: Room, model: DeviceProfile.Model = .mac, ways: Set<NearbyWay> = [.network, .bluetooth],
        paired: VaultKey? = nil, profile: CryptoProfile = .quick, secrets: SecretBox = SecretBox(), lowPower: Bool = false
    ) throws {
        try self.init(name, number, model: model, ways: ways, paired: paired, profile: profile, secrets: secrets, lowPower: lowPower) { room.finder($0, $1, $2) }
    }

    func copy(_ texts: [String], at date: Date = Date()) async throws {
        let changes = try await replica.edit(at: date) { editor in
            for text in texts {
                try editor.write(Clip(id: text, content: .init(kind: .text, type: "public.utf8-plain-text", text: text, device: "x"), used: date), copied: true)
            }
        }
        await link.push(changes)
    }

    func delete(_ text: String) async throws {
        try await replica.edit { try $0.delete(DocumentKey(.clip, text)) }
        await link.push()
    }

    var texts: Set<String> {
        get async throws { Set(try await replica.documents(.clip).compactMap { Clip(id: $0.0.id, $0.1)?.content.text }) }
    }

    /// Everything that is known, also about what was deleted.
    var everything: [DocumentKey: Document] {
        get async throws {
            Dictionary(uniqueKeysWithValues: try await replica.news(after: 0, limit: .max, size: .max).entries.map { ($0.key, $0.document) })
        }
    }
}
