// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

/// Announces this device on the local network and calls the others that it finds there. Two devices
/// without a common network find each other over Wi-Fi.
actor NetworkFinder: NearbyFinder {
    private static let renewalInterval = Duration.seconds(12 * 3600)

    private let serve: ServeChannel
    private var plan = FinderPlan()
    private var names = NearbyNames(Date())
    private var listeners: [VaultKey.ID: NWListener] = [:]
    private var browser: NWBrowser?
    private var found: [NWEndpoint] = []
    /// Calls that go on.
    private var calls: Set<String> = []
    /// Calls in a row that nobody answered.
    private var failures: [String: Int] = [:]
    private var renewal: Task<Void, Never>?

    init(serve: @escaping ServeChannel) {
        self.serve = serve
    }

    /// An app in the background has no network connections.
    func follow(_ plan: FinderPlan) {
        self.plan = plan.isResting ? FinderPlan() : plan
        listen()
        browse()
        see(found)
        if self.plan.isEmpty {
            renewal?.cancel()
            renewal = nil
        } else if renewal == nil {
            renewal = Task {
                while true {
                    try? await Task.sleep(for: Self.renewalInterval, tolerance: .seconds(3600))
                    guard !Task.isCancelled else { return }
                    renew()
                }
            }
        }
    }

    /// The names of yesterday are not used any more. Connections stay.
    private func renew() {
        names = NearbyNames(Date())
        listeners.values.forEach { $0.cancel() }
        listeners = [:]
        listen()
    }

    private func listen() {
        let announced = plan.announced
        for (id, listener) in listeners where !announced.contains(where: { $0.id == id }) {
            listener.cancel()
            listeners[id] = nil
        }
        for key in announced where listeners[key.id] == nil {
            guard let listener = try? NWListener(using: SocketChannel.parameters) else { continue }
            listener.service = NWListener.Service(name: names.name(for: key).text, type: NearbyLink.serviceType)
            listener.newConnectionHandler = { [serve] connection in
                Task { _ = await serve(SocketChannel(connection), nil) { _ in } }
            }
            listener.start(queue: .global(qos: .utility))
            listeners[key.id] = listener
        }
    }

    private func browse() {
        guard !plan.wanted.isEmpty else {
            browser?.cancel()
            (browser, found, failures) = (nil, [], [:])
            return
        }
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: NearbyLink.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.map(\.endpoint)
            Task { await self?.see(found) }
        }
        browser.start(queue: .global(qos: .utility))
        self.browser = browser
    }

    /// - Parameter only: The call to make again, or nil for all.
    private func see(_ endpoints: [NWEndpoint], only: String? = nil) {
        guard browser != nil else { return }
        found = endpoints
        var places: [String: NWEndpoint] = [:]
        for endpoint in endpoints { if case .service(let text, _, _, _) = endpoint { places[text] = endpoint } }
        for next in names.calls(places.keys.compactMap(NearbyName.init), plan) where !calls.contains(next.id) && (only == nil || only == next.id) {
            guard let endpoint = places[next.other.text] else { continue }
            calls.insert(next.id)
            Task { await call(endpoint, next.id, with: next.key) }
        }
    }

    private func call(_ endpoint: NWEndpoint, _ name: String, with key: VaultKey) async {
        let device = await serve(SocketChannel(NWConnection(to: endpoint, using: SocketChannel.parameters)), .caller(key)) { _ in }
        calls.remove(name)
        guard browser != nil else { return }
        // The other device may still be there, for example after one of them slept, or its name is
        // remembered although it left.
        let attempts = device == nil ? failures[name, default: 0] + 1 : 0
        failures[name] = attempts
        try? await Task.sleep(for: .seconds(min(3 << min(attempts, 6), 180)), tolerance: .seconds(1))
        see(found, only: name)
    }
}
