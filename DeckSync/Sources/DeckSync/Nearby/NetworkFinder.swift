// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

/// Announces this device on the local network and calls the others that it finds there. Two devices
/// without a common network find each other over Wi-Fi.
actor NetworkFinder: NearbyFinder {
    private static let renewalInterval = Duration.seconds(6 * 3600)

    private let serve: ServeChannel
    private let startBrowser: @Sendable (NWBrowser) -> Void
    private let startListener: @Sendable (NWListener) -> Void
    private var plan = FinderPlan()
    private let now: @Sendable () -> Date
    private var names: NearbyNames
    private var listeners: [VaultKey.ID: NWListener] = [:]
    private var browser: NWBrowser?
    private var found: [NWEndpoint] = []
    /// Calls that go on.
    private var calls: Set<String> = []
    /// Calls in a row that nobody answered.
    private var failures: [String: Int] = [:]
    private var renewal: Task<Void, Never>?
    private var recovery: Task<Void, Never>?
    private var delay = 1

    init(
        startBrowser: @escaping @Sendable (NWBrowser) -> Void = { $0.start(queue: .global(qos: .utility)) },
        startListener: @escaping @Sendable (NWListener) -> Void = { $0.start(queue: .global(qos: .utility)) },
        now: @escaping @Sendable () -> Date = { Date() },
        serve: @escaping ServeChannel
    ) {
        self.now = now
        names = NearbyNames(now())
        self.serve = serve
        self.startBrowser = startBrowser
        self.startListener = startListener
    }

    /// A resting app resumes discovery only while it has time to exchange changes.
    func follow(_ plan: FinderPlan) {
        self.plan = plan.isResting ? FinderPlan() : plan
        // The app may have rested or slept for days, and the timer below does not run then.
        if !self.plan.isEmpty { renew() }
        listen()
        browse()
        see(found)
        if self.plan.isEmpty {
            renewal?.cancel()
            renewal = nil
            recovery?.cancel()
            recovery = nil
            delay = 1
        } else if renewal == nil {
            renewal = Task {
                while true {
                    try? await Task.sleep(for: Self.renewalInterval, tolerance: .seconds(600))
                    guard !Task.isCancelled else { return }
                    guard renew() else { continue }
                    listen()
                    see(found)
                }
            }
        }
    }

    /// The names of yesterday are not used any more. Connections stay.
    ///
    /// - Returns: Whether the day has changed. Then `listen` announces the new names.
    @discardableResult private func renew() -> Bool {
        guard names.day != NearbyName.day(now()) else { return false }
        names = NearbyNames(now())
        listeners.values.forEach { $0.cancel() }
        listeners = [:]
        return true
    }

    private func listen() {
        let announced = plan.announced
        for (id, listener) in listeners where !announced.contains(where: { $0.id == id }) {
            listener.cancel()
            listeners[id] = nil
        }
        for key in announced where listeners[key.id] == nil {
            guard let listener = try? NWListener(using: SocketChannel.parameters) else {
                recover()
                continue
            }
            listener.service = NWListener.Service(name: names.name(for: key).text, type: NearbyLink.serviceType)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard case .failed = state, let listener else { return }
                Task { await self?.lost(listener, for: key.id) }
            }
            listener.newConnectionHandler = { [serve] connection in
                Task { _ = await serve(SocketChannel(connection), nil) { _ in } }
            }
            startListener(listener)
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
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard case .failed = state, let browser else { return }
            Task { await self?.lost(browser) }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let browser else { return }
            let found = results.map(\.endpoint)
            Task { await self?.see(found, from: browser) }
        }
        startBrowser(browser)
        self.browser = browser
    }

    private func lost(_ listener: NWListener, for key: VaultKey.ID) {
        guard listeners[key] === listener else { return }
        listeners[key] = nil
        recover()
    }

    private func lost(_ browser: NWBrowser) {
        guard self.browser === browser else { return }
        self.browser = nil
        found = []
        recover()
    }

    /// A failed browser or listener is terminal. A waiting one recovers on its own.
    private func recover() {
        guard !plan.isEmpty, recovery == nil else { return }
        let seconds = delay
        delay = min(60, delay * 2)
        recovery = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            recovery = nil
            listen()
            browse()
        }
    }

    /// - Parameter only: The call to make again, or nil for all.
    private func see(_ endpoints: [NWEndpoint], from source: NWBrowser? = nil, only: String? = nil) {
        guard let browser, source == nil || source === browser else { return }
        if !endpoints.isEmpty, listeners.count == plan.announced.count, listeners.values.allSatisfy({ $0.state == .ready }) {
            delay = 1
        }
        found = endpoints
        var places: [String: NWEndpoint] = [:]
        for endpoint in endpoints { if case .service(let text, _, _, _) = endpoint { places[text] = endpoint } }
        for next in names.calls(places.keys.compactMap(NearbyName.init), plan, now: now()) where !calls.contains(next.id) && (only == nil || only == next.id) {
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
