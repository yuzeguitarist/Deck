// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import DeckSync
import Foundation

/// The ways to the person's other devices beside the documents in iCloud: directly over the local
/// network, and messages of the AI through a small zone of their own.
@MainActor
final class DeviceLinks {
    /// The key that the links were made with. With another key they have to be made anew.
    let key: VaultKey.ID
    private let device: String
    private let nearby: NearbyLink
    private let relay: CloudRelay
    private let peersChanged: (Set<String>) -> Void
    private let paceChanged: () -> Void
    private var peers: Set<String> = []
    private var pace = RelayPace.off

    /// - Parameter paceChanged: Called when this Mac begins or stops to answer questions.
    init(
        sealer: Sealer, database: CKDatabase, device: String, replica: Replica, peersChanged: @escaping (Set<String>) -> Void,
        paceChanged: @escaping () -> Void
    ) {
        key = sealer.key.id
        self.device = device
        self.peersChanged = peersChanged
        self.paceChanged = paceChanged
        let owner = Owner()
        nearby = NearbyLink(key: sealer.key, device: device) { event in
            switch event {
            case .documents(let documents):
                do {
                    try await replica.receive(documents)
                } catch {
                    await log.warn("Documents from a device nearby were not stored: \(error)")
                }
            case .peers(let ids): await owner.links?.see(ids)
            case .relay(let message): await RemoteAIService.shared.receive(message)
            }
        }
        relay = CloudRelay(database: database, sealer: sealer, device: device) { await RemoteAIService.shared.receive($0) }
        owner.links = self
    }

    private final class Owner {
        weak var links: DeviceLinks?
    }

    private func see(_ ids: Set<String>) {
        peers = ids
        peersChanged(ids)
    }

    func start() async {
        await nearby.start()
        RemoteAIService.shared.isHistoryOpen = { SecurityService.shared.isRecentlyAuthenticated }
        RemoteAIService.shared.connect(.init(
            device: device, nearby: nearby, cloud: relay, isNearby: { [weak self] in self?.peers.contains($0) ?? false },
            setPace: { [weak self] in self?.setPace($0) }))
    }

    func stop() async {
        RemoteAIService.shared.disconnect()
        await nearby.stop()
        await relay.setPace(.off)
        see([])
    }

    /// Connections do not survive sleep.
    func restart() async {
        await nearby.stop()
        see([])
        await nearby.start()
    }

    func hand(_ changes: [Replica.Change]) async {
        await nearby.hand(changes.map { ($0.key, $0.after) })
    }

    private func setPace(_ pace: RelayPace) {
        guard pace != self.pace else { return }
        self.pace = pace
        Task { await relay.setPace(self.pace) }
        paceChanged()
    }

    /// A notification may be about a message.
    func poll() async {
        if pace != .off { await relay.poll() }
    }

    func sweep() async { await relay.sweep() }
}
