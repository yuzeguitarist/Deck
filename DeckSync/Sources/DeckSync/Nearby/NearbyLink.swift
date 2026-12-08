// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

/// Connects the devices of a person directly when they are on one network or close to each
/// other. What goes this way arrives in milliseconds and also without the internet. It is the
/// same that iCloud brings later.
public actor NearbyLink: RelayChannel {
    public static let serviceType = "_deck-sync._tcp"

    public enum Event: Sendable {
        case documents([(DocumentKey, Document)])
        case relay(RelayMessage)
        /// Ids of the devices that are connected now.
        case peers(Set<String>)
    }

    private struct Peer {
        let connection: NearbyConnection
        var device: String?
    }

    private let key: VaultKey
    private let device: String
    private let receive: @Sendable (Event) async -> Void
    private var name: NearbyName
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var peers: [String: Peer] = [:]
    private var found: [NWEndpoint] = []
    /// Calls in a row that nobody answered.
    private var failures: [String: Int] = [:]
    private var renewal: Task<Void, Never>?

    public init(key: VaultKey, device: String, receive: @escaping @Sendable (Event) async -> Void) {
        self.key = key
        self.device = device
        self.receive = receive
        name = NearbyName(key: key, day: NearbyName.day(Date()))
    }

    // MARK: Starting and stopping

    public func start() {
        guard listener == nil else { return }
        name = NearbyName(key: key, day: NearbyName.day(Date()))
        listen()
        browse()
        renewal = Task {
            try? await Task.sleep(for: .seconds(12 * 3600), tolerance: .seconds(3600))
            guard !Task.isCancelled else { return }
            stop()
            start()
        }
    }

    public func stop() {
        renewal?.cancel()
        renewal = nil
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        found = []
        failures = [:]
        let open = peers.values.map(\.connection)
        peers = [:]
        Task { for connection in open { await connection.cancel() } }
    }

    private func listen() {
        guard let listener = try? NWListener(using: NearbyConnection.parameters) else { return }
        listener.service = NWListener.Service(name: name.text, type: Self.serviceType)
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.take(connection, as: "in " + UUID().uuidString, isCaller: false) }
        }
        listener.start(queue: .global(qos: .utility))
        self.listener = listener
    }

    private func browse() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.map(\.endpoint)
            Task { await self?.see(found) }
        }
        browser.start(queue: .global(qos: .utility))
        self.browser = browser
    }

    /// Of two devices only the one with the smaller name calls, so there is one connection.
    ///
    /// - Parameter only: The device to call again, or nil for all.
    private func see(_ endpoints: [NWEndpoint], only: String? = nil) {
        guard browser != nil else { return }
        found = endpoints
        let groups = NearbyName.groups(of: key, around: Date())
        for endpoint in endpoints {
            guard case .service(let text, _, _, _) = endpoint, let other = NearbyName(text), groups.contains(other.group),
                name.device < other.device, peers[other.device] == nil, only == nil || only == other.device
            else { continue }
            take(NWConnection(to: endpoint, using: NearbyConnection.parameters), as: other.device, isCaller: true)
        }
    }

    /// How many connections may wait for their first frame. Nobody has so many devices.
    private static let strangerLimit = 8

    private func take(_ connection: NWConnection, as id: String, isCaller: Bool) {
        guard isCaller || peers.values.count(where: { $0.device == nil }) < Self.strangerLimit, listener != nil else { return connection.cancel() }
        let peer = NearbyConnection(connection, key: key, isCaller: isCaller)
        peers[id] = Peer(connection: peer)
        Task {
            await peer.run(as: device) { [weak self] in await self?.handle($0, from: id) }
            let hadMet = await close(id)
            guard isCaller, browser != nil else { return }
            // The other device may still be there, for example after one of them slept, or its name
            // is remembered although it left.
            let attempts = hadMet ? 0 : failures[id, default: 0] + 1
            failures[id] = attempts
            try? await Task.sleep(for: .seconds(min(3 << min(attempts, 6), 180)), tolerance: .seconds(1))
            see(found, only: id)
        }
    }

    /// Returns whether the other device had said who it is.
    private func close(_ id: String) async -> Bool {
        guard peers.removeValue(forKey: id)?.device != nil else { return false }
        await receive(.peers(connected))
        return true
    }

    // MARK: Messages

    private var connected: Set<String> { Set(peers.values.compactMap(\.device)) }

    private func handle(_ message: NearbyMessage, from id: String) async {
        switch message {
        case .hello(let other):
            peers[id]?.device = other
            await receive(.peers(connected))
        case .documents(let documents): await receive(.documents(documents))
        case .relay(let message): await receive(.relay(message.sent(at: Date())))
        }
    }

    public func hand(_ documents: [(DocumentKey, Document)]) async {
        guard !documents.isEmpty else { return }
        for peer in peers.values where peer.device != nil { await peer.connection.post(.documents(documents)) }
    }

    public func isConnected(to device: String) -> Bool { connected.contains(device) }

    /// Throws when the device is not connected, so that the caller can rely on iCloud alone.
    public func send(_ message: RelayMessage) async throws {
        let targets = peers.values.filter { $0.device != nil && (message.to.isEmpty || $0.device == message.to) }
        guard !targets.isEmpty else { throw NWError.posix(.ENOTCONN) }
        for peer in targets { await peer.connection.post(.relay(message)) }
    }
}
