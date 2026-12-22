// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import DeckSync
import Foundation

/// The ways to the person's other devices beside the documents in iCloud: directly over the local
/// network and Bluetooth, and messages of the AI through a small zone in iCloud.
@MainActor
final class DeviceLinks {
    /// Nil when the person does not sync with nearby devices.
    let nearby: NearbyLink?
    /// The same link while running, or one without transports for managing saved pairings.
    let pairing: NearbyLink
    private let device: String
    private let paceChanged: () -> Void
    private var relay: (key: VaultKey.ID, link: CloudRelay)?
    private var peers: Set<String> = []
    private var pace = RelayPace.off
    private var isStarted = false

    /// - Parameters:
    ///   - event: Told about everything from nearby devices apart from messages of the AI.
    ///   - paceChanged: Called when this Mac begins or stops to answer questions.
    init(
        device: String, replica: Replica, isNearbyOn: Bool, event: @escaping @MainActor @Sendable (NearbyLink.Event) -> Void, paceChanged: @escaping () -> Void
    ) {
        self.device = device
        self.paceChanged = paceChanged
        guard isNearbyOn else {
            nearby = nil
            pairing = NearbyLink(replica: replica, device: device, model: .mac, ways: [], secrets: DeviceSecrets.store, receive: { _ in })
            return
        }
        let owner = Owner()
        pairing = Self.makeNearby(replica, device) { await owner.links?.take($0, event) }
        nearby = pairing
        owner.links = self
    }

    private static func makeNearby(_ replica: Replica, _ device: String, receive: @escaping @Sendable (NearbyLink.Event) async -> Void) -> NearbyLink {
        let original: @Sendable (String) async throws -> Original? = { try await HistoryBlobSource(store: .shared).blob(for: $0) }
        #if DEBUG
        // Isolated runs neither show up on the network nor ask for Bluetooth.
        if MemOptIsolation.isActive {
            return NearbyLink(
                replica: replica, device: device, model: .mac, network: debugNetwork, secrets: DeviceSecrets.store, original: original,
                partials: RemoteBlobSource.partials, receive: receive)
        }
        #endif
        return NearbyLink(
            replica: replica, device: device, model: .mac, ways: Set(NearbyWay.allCases), secrets: DeviceSecrets.store, original: original,
            partials: RemoteBlobSource.partials, receive: receive)
    }

    #if DEBUG
    static let debugNetwork = MemoryNetwork()
    #endif

    private final class Owner {
        weak var links: DeviceLinks?
    }

    private func take(_ received: NearbyLink.Event, _ event: @MainActor (NearbyLink.Event) -> Void) {
        if case .relay(let message) = received { return RemoteAIService.shared.receive(message) }
        if case .peers(let ways) = received {
            let isNew = !Set(ways.keys).isSubset(of: peers)
            peers = Set(ways.keys)
            if isNew { RemoteAIService.shared.deviceCameNear() }
        }
        event(received)
    }

    /// Does nothing when it has started already.
    func start() async throws {
        guard let nearby, !isStarted else { return }
        isStarted = true
        do {
            try await nearby.start()
            connect()
        } catch {
            isStarted = false
            throw error
        }
    }

    /// Messages go through iCloud as long as there is a key for them.
    func setRelay(_ sealer: Sealer?, database: @autoclosure () -> CKDatabase) async {
        guard relay?.key != sealer?.key.id else { return }
        let old = relay?.link
        relay = sealer.map { sealer in
            (sealer.key.id, CloudRelay(database: database(), sealer: sealer, device: device) { await RemoteAIService.shared.receive($0) })
        }
        pace = .off
        connect()
        await old?.setPace(.off)
    }

    private func connect() {
        guard nearby != nil || relay != nil else { return RemoteAIService.shared.disconnect() }
        RemoteAIService.shared.isHistoryOpen = { SecurityService.shared.isRecentlyAuthenticated }
        RemoteAIService.shared.connect(.init(
            device: device, nearby: nearby, cloud: relay?.link, isNearby: { [weak self] in self?.peers.contains($0) ?? false },
            setPace: { [weak self] in self?.setPace($0) }))
    }

    func stop() async {
        RemoteAIService.shared.disconnect()
        await nearby?.stop()
        await relay?.link.setPace(.off)
        relay = nil
        peers = []
    }

    private func setPace(_ pace: RelayPace) {
        guard pace != self.pace else { return }
        self.pace = pace
        if let relay = relay?.link { Task { await relay.setPace(self.pace) } }
        paceChanged()
    }

    /// A notification may be about a message.
    func poll() async {
        if pace != .off { await relay?.link.poll() }
    }

    func sweep() async { await relay?.link.sweep() }
}
