// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Direct IP connection service using Network.framework
// Prefers LAN-direct routing and only constrains sockets to matching LAN interfaces
// Security mode: PSK authentication + AES-GCM encryption
// Normal mode: Direct connection with receive confirmation

import Foundation
import Network

@Observable
@MainActor
final class DirectConnectService {
    static let shared = DirectConnectService()
    /// Existing instance once created; checking does not instantiate Network.framework state.
    private(set) static weak var existing: DirectConnectService?

    private let candidatePorts: [NWEndpoint.Port] = [
        NWEndpoint.Port(rawValue: 51234)!,
        NWEndpoint.Port(rawValue: 51235)!,
        NWEndpoint.Port(rawValue: 51236)!,
        NWEndpoint.Port(rawValue: 51237)!
    ]
    private var listeningPort: NWEndpoint.Port?

    /// Remember last successful port per peer IP (useful when 51234 is occupied on one side).
    var lastKnownGoodPortByIP: [String: NWEndpoint.Port] = [:]
    private var listener: NWListener?
    var connections: [String: NWConnection] = [:]  // IP -> Connection
    var connectionIdentifiers: [String: ObjectIdentifier] = [:]
    /// When an outbound connection attempt to this IP started (for setup/waiting timeout).
    var connectionOutboundStartedAt: [String: Date] = [:]
    private let outboundConnectingTimeoutSeconds: TimeInterval = 10
    /// Bumps on each outbound `connectToPeer` scheduling so stale `Task`s that finish `await getPhysicalInterfaceAsync()` do not call `attemptConnection` (avoids orphaned `NWConnection`).
    var outboundConnectEpoch: [String: Int] = [:]
    nonisolated let ioQueue = DispatchQueue(label: "deck.directconnect.io", qos: .utility)

    private(set) var isListening = false
    /// Prevents overlapping async `performStartListening` when `start()` is invoked repeatedly.
    private var isStartingListener = false
    var manualPeers: [ManualPeer] = []
    @ObservationIgnored let menuSnapshotLock = NSLock()
    @ObservationIgnored var connectedManualPeersMenuCache: [ManualPeer] = []

    private let maxMessageSize = 4 * 1024 * 1024   // Max single message 4 MB (larger payloads use streaming)
    private let maxBufferSize = 64 * 1024 * 1024   // Per-connection buffer cap 64 MB
    let inlinePayloadThresholdBytes = 512 * 1024  // Switch to streaming above 512 KB
    let streamChunkSizeBytes = 256 * 1024         // chunk 256KB to reduce per-chunk callback overhead during large transfers
    let directProtocolVersion = LANProtocolV3.directConnectProtocolVersion
    let minimumSupportedDirectProtocolVersion = LANProtocolV3.directConnectMinimumSupportedVersion

    let bufferStore: ReceiveBufferStore
    nonisolated let streamStore: StreamStore
    nonisolated let activeConnectionRegistry: ActiveConnectionRegistry
    @ObservationIgnored private var idleStreamSweepTimer: DispatchSourceTimer?

    struct PendingServerHandshake {
        let sessionId: Data
        let serverNonce: Data
    }

    struct PendingClientHandshake {
        let sessionId: Data
        let serverNonce: Data
        let clientNonce: Data
    }

    // Strict per-connection role and v3 mutual PSK authentication state (N04).
    var connectionRoles: [String: LANProtocolV3.DirectConnectRole] = [:]
    var authenticatedConnections: Set<String> = []
    var sessionKeysByIP: [String: LANProtocolV3.DirectSessionKeys] = [:]
    var pendingServerHandshakes: [String: PendingServerHandshake] = [:]
    var pendingClientHandshakes: [String: PendingClientHandshake] = [:]
    @ObservationIgnored private var securityModeObserver: NSObjectProtocol?

    var onDataReceived: ((ClipboardItem, ManualPeer) -> Void)?
    var onConnectionStateChanged: ((ManualPeer, Bool) -> Void)?
    /// In non-secure mode, data was received and needs user confirmation (like AirDrop).
    var onReceiveConfirmationNeeded: ((PendingReceive, @escaping (Bool) -> Void) -> Void)?
    var onReceiveConfirmationCanceled: (() -> Void)?

    // Cached physical interface (avoids blocking the main thread)
    var cachedPhysicalInterface: NWInterface?
    var interfaceCacheTime: Date?
    var interfaceRefreshTask: Task<Void, Never>?
    let interfaceCacheTimeout: TimeInterval = 30
    /// One-shot probe of the physical interface (`@Observable` is incompatible with `lazy var`, so a single Task is created on first `await`).
    var interfaceWarmupTask: Task<NWInterface?, Never>?

    /// Whether secure mode (PSK authentication) is enabled.
    var isSecurityModeEnabled: Bool {
        DeckUserDefaults.securityModeEnabled
    }

    private init() {
        bufferStore = ReceiveBufferStore(maxMessageSize: maxMessageSize, maxBufferSize: maxBufferSize)
        streamStore = StreamStore()
        activeConnectionRegistry = ActiveConnectionRegistry()
        lastKnownGoodPortByIP = Self.loadPersistedPortHints()
        Self.existing = self
        securityModeObserver = NotificationCenter.default.addObserver(
            forName: .deckSecurityModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.disconnectAllForSecurityModeChange()
            }
        }
    }

    /// Drops every active TCP connection immediately when Security Mode toggles so no pre-existing
    /// plaintext session can survive after Security Mode is enabled (N05).
    private func disconnectAllForSecurityModeChange() {
        onReceiveConfirmationCanceled?()
        guard !connections.isEmpty || !authenticatedConnections.isEmpty else { return }
        log.info("DirectConnect: Security Mode changed; disconnecting active connections to renegotiate")
        for (_, connection) in connections {
            connection.cancel()
        }
        connections.removeAll()
        bufferStore.clearAll()
        streamStore.clearAll()
        activeConnectionRegistry.clearAll()
        connectionIdentifiers.removeAll()
        connectionOutboundStartedAt.removeAll()
        outboundConnectEpoch = outboundConnectEpoch.mapValues { $0 &+ 1 }
        connectionRoles.removeAll()
        authenticatedConnections.removeAll()
        sessionKeysByIP.removeAll()
        pendingServerHandshakes.removeAll()
        pendingClientHandshakes.removeAll()

        for i in manualPeers.indices {
            if manualPeers[i].isConnected {
                manualPeers[i].isConnected = false
                onConnectionStateChanged?(manualPeers[i], false)
            }
        }
        saveManualPeers()

        if isListening {
            for peer in manualPeers {
                connectToPeer(peer)
            }
        }
    }

    func currentAppVersionString() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    // MARK: - Lifecycle

    func start() {
        guard !isListening, !isStartingListener else { return }

        isStartingListener = true
        loadManualPeers()

        Task { @MainActor [weak self] in
            defer { self?.isStartingListener = false }
            await self?.performStartListening()
        }
    }

    /// Warm up the preferred LAN interface before opening the listener (D1).
    private func performStartListening() async {
        guard !isListening else { return }

        _ = await getPhysicalInterfaceAsync()

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true

            if let physicalInterface = getPhysicalInterface() {
                await log.info("DirectConnect: Preferred LAN interface \(physicalInterface.name); listener accepts all LAN interfaces")
            }

            let lanCandidates = LANNetwork.privateIPv4Candidates()
                .map { "\($0.interfaceName)=\($0.address)" }
                .joined(separator: ", ")
            if !lanCandidates.isEmpty {
                await log.debug("DirectConnect: LAN candidates: \(lanCandidates)")
            }

            var createdListener: NWListener?
            var boundPort: NWEndpoint.Port?
            var lastError: Error?

            for port in candidatePorts {
                do {
                    createdListener = try NWListener(using: params, on: port)
                    boundPort = port
                    break
                } catch {
                    lastError = error
                    await log.warn("DirectConnect: Port \(port) unavailable: \(error)")
                }
            }

            guard let listener = createdListener, let boundPort = boundPort else {
                throw lastError ?? NSError(domain: "DirectConnect", code: -1, userInfo: [NSLocalizedDescriptionKey: "No available port"])
            }

            self.listener = listener
            self.listeningPort = boundPort

            listener.stateUpdateHandler = Self.makeListenerStateUpdateHandler(for: self)
            listener.newConnectionHandler = Self.makeNewConnectionHandler(for: self)

            listener.start(queue: ioQueue)
            isListening = true
            await log.info("DirectConnect: Started listening on port \(boundPort)")

            for peer in manualPeers {
                connectToPeer(peer)
            }
        } catch {
            await log.error("DirectConnect: Failed to start listener: \(error)")
        }
    }

    private nonisolated static func makeListenerStateUpdateHandler(
        for service: DirectConnectService
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                service?.handleListenerState(state)
            }
        }
    }

    private nonisolated static func makeNewConnectionHandler(
        for service: DirectConnectService
    ) -> @Sendable (NWConnection) -> Void {
        { [weak service] connection in
            Task { @MainActor [weak service] in
                service?.handleNewConnection(connection)
            }
        }
    }

    private nonisolated static func makeOutboundConnectionStateHandler(
        for service: DirectConnectService,
        peer: ManualPeer,
        ports: [NWEndpoint.Port],
        index: Int,
        port: NWEndpoint.Port,
        connectionId: ObjectIdentifier
    ) -> @Sendable (NWConnection.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                let ipAddress = peer.ipAddress
                guard let service, service.connectionIdentifiers[ipAddress] == connectionId else { return }

                switch state {
                case .ready:
                    service.updateLastKnownPort(for: ipAddress, port: port)
                case .failed(let error):
                    log.warn("DirectConnect: Connection to \(ipAddress) failed on port \(port): \(error)")
                    service.handleConnectionState(state, for: ipAddress, connectionId: connectionId)

                    // Try next port if available.
                    if index + 1 < ports.count {
                        service.attemptConnection(to: peer, ports: ports, index: index + 1)
                    }
                    return
                case .waiting(.posix(.ETIMEDOUT)), .waiting(.posix(.ECONNREFUSED)):
                    // Network.framework can leave a failed TCP handshake waiting for a path change.
                    guard index + 1 < ports.count,
                          service.connectionOutboundStartedAt[ipAddress] != nil,
                          service.connections[ipAddress]?.state == state else { return }
                    log.warn("DirectConnect: Connection to \(ipAddress) waiting on port \(port): \(state); trying next port")
                    service.cancelAndClearOutboundConnection(ipAddress: ipAddress)
                    service.attemptConnection(to: peer, ports: ports, index: index + 1)
                    return
                default:
                    break
                }

                service.handleConnectionState(state, for: ipAddress, connectionId: connectionId)
            }
        }
    }

    private nonisolated static func makeInboundConnectionStateHandler(
        for service: DirectConnectService,
        ipAddress: String,
        connectionId: ObjectIdentifier
    ) -> @Sendable (NWConnection.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                service?.handleConnectionState(state, for: ipAddress, connectionId: connectionId)
            }
        }
    }


    func stop() {
        onReceiveConfirmationCanceled?()
        stopIdleStreamSweepTimer()
        listener?.cancel()
        listener = nil
        listeningPort = nil

        for (_, connection) in connections {
            connection.cancel()
        }
        connections.removeAll()
        bufferStore.clearAll()
        streamStore.clearAll()
        activeConnectionRegistry.clearAll()
        connectionIdentifiers.removeAll()
        connectionOutboundStartedAt.removeAll()
        outboundConnectEpoch = outboundConnectEpoch.mapValues { $0 &+ 1 }
        connectionRoles.removeAll()
        authenticatedConnections.removeAll()
        sessionKeysByIP.removeAll()
        pendingServerHandshakes.removeAll()
        pendingClientHandshakes.removeAll()

        for i in manualPeers.indices {
            manualPeers[i].isConnected = false
        }
        saveManualPeers()

        isListening = false
        isStartingListener = false
        log.info("DirectConnect: Stopped")
    }

    // MARK: - Connection Management

    private func orderedPorts(for ipAddress: String) -> [NWEndpoint.Port] {
        if let preferred = lastKnownGoodPortByIP[ipAddress] {
            var ports = candidatePorts.filter { $0 != preferred }
            ports.insert(preferred, at: 0)
            return ports
        }
        return candidatePorts
    }

    func connectToPeer(_ peer: ManualPeer) {
        let ip = peer.ipAddress
        if let existing = connections[ip] {
            if existing.state == .ready {
                return
            }
            if isOutboundConnectingState(existing.state) {
                if let started = connectionOutboundStartedAt[ip],
                   Date().timeIntervalSince(started) < outboundConnectingTimeoutSeconds {
                    log.debug("DirectConnect: Outbound connection in progress to \(ip), skip duplicate")
                    return
                }
                log.warn("DirectConnect: Replacing stalled outbound connection to \(ip) (state=\(existing.state))")
            }
            cancelAndClearOutboundConnection(ipAddress: ip)
        }

        let epoch = (outboundConnectEpoch[ip] ?? 0) + 1
        outboundConnectEpoch[ip] = epoch
        let ports = orderedPorts(for: ip)
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.getPhysicalInterfaceAsync()
            guard self.outboundConnectEpoch[ip] == epoch else {
                await log.debug("DirectConnect: Skipping stale outbound connect after interface warmup for \(ip) (epoch mismatch)")
                return
            }
            self.attemptConnection(to: peer, ports: ports, index: 0)
        }
    }

    private func isOutboundConnectingState(_ state: NWConnection.State) -> Bool {
        switch state {
        case .setup, .preparing, .waiting:
            return true
        default:
            return false
        }
    }

    /// Cancel outbound connection and clear related state before starting a new attempt (aligns with inbound replacing old connection).
    private func cancelAndClearOutboundConnection(ipAddress: String) {
        connections[ipAddress]?.cancel()
        connections.removeValue(forKey: ipAddress)
        bufferStore.clear(for: ipAddress)
        streamStore.clear(ipAddress: ipAddress)
        activeConnectionRegistry.remove(for: ipAddress)
        connectionIdentifiers.removeValue(forKey: ipAddress)
        connectionOutboundStartedAt.removeValue(forKey: ipAddress)
        connectionRoles.removeValue(forKey: ipAddress)
        authenticatedConnections.remove(ipAddress)
        sessionKeysByIP.removeValue(forKey: ipAddress)
        pendingServerHandshakes.removeValue(forKey: ipAddress)
        pendingClientHandshakes.removeValue(forKey: ipAddress)
    }

    private func attemptConnection(to peer: ManualPeer, ports: [NWEndpoint.Port], index: Int) {
        guard index < ports.count else {
            log.error("DirectConnect: Failed to connect to \(peer.ipAddress) on all candidate ports")
            return
        }

        let host = NWEndpoint.Host(peer.ipAddress)
        let port = ports[index]

        // Prefer direct LAN routing. Only constrain to a physical interface when the target
        // is known to be on that interface's subnet; binding every outbound socket to one
        // cached interface breaks VPN / Surge enhanced mode / multi-LAN transitions.
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if let physicalInterface = getPhysicalInterface() {
            if LANNetwork.shouldConstrainDirectConnection(to: peer.ipAddress, on: physicalInterface.name) {
                parameters.requiredInterface = physicalInterface
                log.debug("DirectConnect: Constraining \(peer.ipAddress):\(port) to interface \(physicalInterface.name)")
            } else {
                log.debug("DirectConnect: Using OS route for \(peer.ipAddress):\(port); cached interface \(physicalInterface.name) is not subnet-matched")
            }
        }

        let connection = NWConnection(host: host, port: port, using: parameters)

        let connectionId = ObjectIdentifier(connection)
        connectionIdentifiers[peer.ipAddress] = connectionId
        connectionRoles[peer.ipAddress] = .client
        connections[peer.ipAddress] = connection
        connectionOutboundStartedAt[peer.ipAddress] = Date()

        activeConnectionRegistry.set(
            ActiveConnectionContext(
                connectionId: connectionId,
                role: .client,
                isSecurityModeEnabled: isSecurityModeEnabled,
                isAuthenticated: false,
                sessionKeys: nil,
                peerDisplayName: peer.displayName
            ),
            for: peer.ipAddress
        )

        connection.stateUpdateHandler = Self.makeOutboundConnectionStateHandler(
            for: self,
            peer: peer,
            ports: ports,
            index: index,
            port: port,
            connectionId: connectionId
        )

        connection.start(queue: ioQueue)
        log.info("DirectConnect: Connecting to \(peer.ipAddress) on port \(port)")
    }


    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            log.info("DirectConnect: Listener ready on port \(listeningPort?.rawValue ?? 0)")
        case .failed(let error):
            log.error("DirectConnect: Listener failed: \(error)")
            isListening = false
        case .cancelled:
            isListening = false
        default:
            break
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let endpoint = connection.currentPath?.remoteEndpoint ?? connection.endpoint
        guard case .hostPort(let host, _) = endpoint else {
            connection.cancel()
            return
        }

        let ipAddress = "\(host)"
        log.info("DirectConnect: Incoming connection from \(ipAddress)")

        guard let matchedPeer = manualPeers.first(where: { $0.ipAddress == ipAddress }) else {
            log.warn("DirectConnect: Rejected unknown connection from \(ipAddress)")
            connection.cancel()
            return
        }

        if let existing = connections[ipAddress] {
            existing.cancel()
            connections.removeValue(forKey: ipAddress)
            connectionRoles.removeValue(forKey: ipAddress)
            authenticatedConnections.remove(ipAddress)
            sessionKeysByIP.removeValue(forKey: ipAddress)
            pendingServerHandshakes.removeValue(forKey: ipAddress)
            pendingClientHandshakes.removeValue(forKey: ipAddress)
        }
        bufferStore.clear(for: ipAddress)
        streamStore.clear(ipAddress: ipAddress)
        activeConnectionRegistry.remove(for: ipAddress)
        connectionIdentifiers.removeValue(forKey: ipAddress)

        let connectionId = ObjectIdentifier(connection)

        let capturedIP = ipAddress
        connection.stateUpdateHandler = Self.makeInboundConnectionStateHandler(
            for: self,
            ipAddress: capturedIP,
            connectionId: connectionId
        )

        connections[ipAddress] = connection
        connectionIdentifiers[ipAddress] = connectionId
        connectionRoles[ipAddress] = .server
        activeConnectionRegistry.set(
            ActiveConnectionContext(
                connectionId: connectionId,
                role: .server,
                isSecurityModeEnabled: isSecurityModeEnabled,
                isAuthenticated: false,
                sessionKeys: nil,
                peerDisplayName: matchedPeer.displayName
            ),
            for: ipAddress
        )
        connection.start(queue: ioQueue)

        // Secure mode: server initiates v3 mutual PSK handshake.
        // Non-secure mode: mark as connected directly (confirmation still required on every receive).
        if isSecurityModeEnabled {
            sendChallenge(to: connection, ipAddress: ipAddress)
        } else {
            markAsConnected(ipAddress, sessionKeys: nil)
        }
    }

    /// Marks the connection as established (called in non-secure mode or after successful v3 mutual authentication).
    func markAsConnected(_ ipAddress: String, sessionKeys: LANProtocolV3.DirectSessionKeys?) {
        authenticatedConnections.insert(ipAddress)
        if let sessionKeys {
            sessionKeysByIP[ipAddress] = sessionKeys
        } else {
            sessionKeysByIP.removeValue(forKey: ipAddress)
        }
        if let connectionId = connectionIdentifiers[ipAddress],
           let role = connectionRoles[ipAddress] {
            let peerName = manualPeers.first(where: { $0.ipAddress == ipAddress })?.displayName ?? ipAddress
            let needsDrain = activeConnectionRegistry.promoteToAuthenticated(
                ActiveConnectionContext(
                    connectionId: connectionId,
                    role: role,
                    isSecurityModeEnabled: isSecurityModeEnabled,
                    isAuthenticated: true,
                    sessionKeys: sessionKeys,
                    peerDisplayName: peerName
                ),
                for: ipAddress
            )
            if needsDrain {
                Self.schedulePreAuthDrain(service: self, ipAddress: ipAddress, connectionId: connectionId)
            }
        }
        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            manualPeers[index].isConnected = true
            manualPeers[index].lastSeen = Date()
            onConnectionStateChanged?(manualPeers[index], true)
            saveManualPeers()
        }
        log.info("DirectConnect: Connected to \(ipAddress)")
    }

    func markAsDisconnected(_ ipAddress: String) {
        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            let wasConnected = manualPeers[index].isConnected
            manualPeers[index].isConnected = false
            if wasConnected {
                onConnectionStateChanged?(manualPeers[index], false)
                saveManualPeers()
            }
        }
    }

    private func handleConnectionState(_ state: NWConnection.State, for ipAddress: String, connectionId: ObjectIdentifier) {
        guard connectionIdentifiers[ipAddress] == connectionId else {
            return
        }
        guard manualPeers.contains(where: { $0.ipAddress == ipAddress }) else {
            return
        }

        switch state {
        case .ready:
            connectionOutboundStartedAt.removeValue(forKey: ipAddress)
            if let connection = connections[ipAddress] {
                setupReceive(on: connection, from: ipAddress, connectionId: connectionId)
            }

            // Secure mode: wait for the server's v3 challenge (client) or response (server).
            // Non-secure mode: mark as connected directly.
            if isSecurityModeEnabled {
                log.info("DirectConnect: TCP ready to \(ipAddress), awaiting v3 mutual authentication")
            } else {
                markAsConnected(ipAddress, sessionKeys: nil)
            }

        case .failed(let error):
            markAsDisconnected(ipAddress)
            connections.removeValue(forKey: ipAddress)
            bufferStore.clear(for: ipAddress)
            streamStore.clear(ipAddress: ipAddress)
            activeConnectionRegistry.remove(for: ipAddress)
            connectionIdentifiers.removeValue(forKey: ipAddress)
            connectionOutboundStartedAt.removeValue(forKey: ipAddress)
            connectionRoles.removeValue(forKey: ipAddress)
            authenticatedConnections.remove(ipAddress)
            sessionKeysByIP.removeValue(forKey: ipAddress)
            pendingServerHandshakes.removeValue(forKey: ipAddress)
            pendingClientHandshakes.removeValue(forKey: ipAddress)
            log.warn("DirectConnect: Connection failed to \(ipAddress): \(error)")

        case .cancelled:
            markAsDisconnected(ipAddress)
            connections.removeValue(forKey: ipAddress)
            bufferStore.clear(for: ipAddress)
            streamStore.clear(ipAddress: ipAddress)
            activeConnectionRegistry.remove(for: ipAddress)
            connectionIdentifiers.removeValue(forKey: ipAddress)
            connectionOutboundStartedAt.removeValue(forKey: ipAddress)
            connectionRoles.removeValue(forKey: ipAddress)
            authenticatedConnections.remove(ipAddress)
            sessionKeysByIP.removeValue(forKey: ipAddress)
            pendingServerHandshakes.removeValue(forKey: ipAddress)
            pendingClientHandshakes.removeValue(forKey: ipAddress)

        default:
            break
        }
    }

    nonisolated private func setupReceive(on connection: NWConnection, from ipAddress: String, connectionId: ObjectIdentifier) {
        let capturedIP = ipAddress
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            guard self.activeConnectionRegistry.isActive(id: connectionId, for: capturedIP) else {
                connection.cancel()
                return
            }

            if let data = data, !data.isEmpty {
                let result = self.bufferStore.append(data, from: capturedIP)
                if result.overflowed {
                    Task { @MainActor in
                        log.warn("DirectConnect: Buffer overflow from \(capturedIP), closing connection")
                    }
                    Task { @MainActor [weak self] in
                        self?.rejectConnection(capturedIP)
                    }
                    return
                } else if result.invalidLength {
                    Task { @MainActor in
                        log.warn("DirectConnect: Invalid payload length from \(capturedIP), closing connection")
                    }
                    Task { @MainActor [weak self] in
                        self?.rejectConnection(capturedIP)
                    }
                    return
                }

                for messageData in result.messages {
                    self.handleMessageData(messageData, from: capturedIP, connectionId: connectionId)
                }
                if self.streamStore.hasActiveStreams {
                    Task { @MainActor [weak self] in
                        self?.startIdleStreamSweepTimerIfNeeded()
                    }
                }
            }

            if let error = error {
                Task { @MainActor in
                    log.error("DirectConnect: Receive error from \(capturedIP): \(error)")
                }
                connection.cancel()
                return
            }

            if isComplete {
                Task { @MainActor in
                    log.info("DirectConnect: Peer closed connection \(capturedIP)")
                }
                connection.cancel()
                return
            }

            if !isComplete {
                self.setupReceive(on: connection, from: capturedIP, connectionId: connectionId)
            }
        }
    }

    private func startIdleStreamSweepTimerIfNeeded() {
        guard idleStreamSweepTimer == nil, streamStore.hasActiveStreams else { return }
        idleStreamSweepTimer = Self.makeIdleStreamSweepTimer(service: self, streamStore: streamStore, queue: ioQueue)
    }

    private func stopIdleStreamSweepTimer() {
        idleStreamSweepTimer?.cancel()
        idleStreamSweepTimer = nil
    }

    private nonisolated static func makeIdleStreamSweepTimer(
        service: DirectConnectService,
        streamStore: StreamStore,
        queue: DispatchQueue
    ) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30), leeway: .seconds(5))
        timer.setEventHandler { [weak service] in
            streamStore.sweepIdleStreams()
            if !streamStore.hasActiveStreams {
                Task { @MainActor [weak service] in
                    guard let service, !service.streamStore.hasActiveStreams else { return }
                    service.stopIdleStreamSweepTimer()
                }
            }
        }
        timer.resume()
        return timer
    }

    private nonisolated static func schedulePreAuthDrain(
        service: DirectConnectService,
        ipAddress: String,
        connectionId: ObjectIdentifier
    ) {
        service.ioQueue.async { [weak service] in
            guard let service else { return }
            while let frame = service.activeConnectionRegistry.popNextDrainedPreAuthFrame(id: connectionId, for: ipAddress) {
                service.handleMessageData(frame, from: ipAddress, connectionId: connectionId, fromPreAuthDrain: true)
            }
        }
    }
}
