// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Local CLI bridge for piping data into Deck

import Foundation
import Network

@Observable
final class CLIBridgeService {
    static let shared = CLIBridgeService()

    private static let maxHeaderBytes = 32 * 1024
    private static let maxBodyBytes = 10 * 1024 * 1024
    static let maxResponseBytes = 20 * 1024 * 1024

    @ObservationIgnored
    private nonisolated let ioQueue = DispatchQueue(label: "deck.cli.bridge", qos: .utility)

    @ObservationIgnored
    private var listener: NWListener?
    @ObservationIgnored
    private nonisolated(unsafe) var activeConnections: [ObjectIdentifier: CLIBridgeConnection] = [:]
    @ObservationIgnored
    private nonisolated let connectionsLock = NSLock()

    private(set) var isListening = false
    private(set) var activePort: Int?
    private(set) var lastError: String?

    private init() {}

    func start() {
        guard listener == nil else { return }
        guard DeckUserDefaults.cliBridgeEnabled else { return }
        guard let port = Self.resolvePort(DeckUserDefaults.cliBridgePort) else {
            updateListeningState(isListening: false, port: nil, error: "Invalid port")
            return
        }

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredInterfaceType = .loopback

            let listener = try NWListener(using: parameters, on: port)
            listener.newConnectionHandler = Self.makeNewConnectionHandler(for: self)
            listener.stateUpdateHandler = Self.makeStateUpdateHandler(for: self, port: Int(port.rawValue))
            listener.start(queue: ioQueue)
            self.listener = listener
        } catch {
            log.error("CLI Bridge failed to start: \(error)")
            updateListeningState(isListening: false, port: nil, error: error.localizedDescription)
        }
    }

    private nonisolated static func makeNewConnectionHandler(
        for service: CLIBridgeService
    ) -> @Sendable (NWConnection) -> Void {
        { [weak service] connection in
            Task { @MainActor [weak service] in
                service?.handleConnection(connection)
            }
        }
    }

    private nonisolated static func makeStateUpdateHandler(
        for service: CLIBridgeService,
        port: Int
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                service?.handleListenerState(state, port: port)
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let connections: [CLIBridgeConnection]
        connectionsLock.lock()
        connections = Array(activeConnections.values)
        activeConnections.removeAll()
        connectionsLock.unlock()
        for handler in connections {
            handler.cancel()
        }
        updateListeningState(isListening: false, port: nil, error: nil)
    }

    func restartIfNeeded(for port: Int) {
        let normalized = Self.normalizedPort(port)
        if DeckUserDefaults.cliBridgePort != normalized {
            DeckUserDefaults.cliBridgePort = normalized
        }

        guard DeckUserDefaults.cliBridgeEnabled else {
            stop()
            return
        }

        if isListening {
            guard activePort != normalized else { return }
            stop()
            start()
        } else {
            start()
        }
    }

    private func handleListenerState(_ state: NWListener.State, port: Int) {
        switch state {
        case .ready:
            log.info("CLI Bridge listening on 127.0.0.1:\(port)")
            updateListeningState(isListening: true, port: port, error: nil)
        case .failed(let error):
            log.error("CLI Bridge listener failed: \(error)")
            listener?.cancel()
            listener = nil
            updateListeningState(isListening: false, port: nil, error: error.localizedDescription)
        case .cancelled:
            updateListeningState(isListening: false, port: nil, error: nil)
        default:
            break
        }
    }

    private nonisolated func updateListeningState(isListening: Bool, port: Int?, error: String?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isListening = isListening
            self.activePort = isListening ? port : nil
            if let error {
                self.lastError = error
            } else if isListening {
                self.lastError = nil
            }
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        guard DeckUserDefaults.cliBridgeEnabled else {
            connection.cancel()
            return
        }

        if case let .hostPort(host, _) = connection.endpoint,
           !Self.isLoopbackHost(host) {
            connection.cancel()
            return
        }

        let connectionId = ObjectIdentifier(connection)
        let handler = CLIBridgeConnection(
            connection: connection,
            queue: ioQueue,
            maxHeaderBytes: Self.maxHeaderBytes,
            maxBodyBytes: Self.maxBodyBytes,
            requestHandler: { request, respond in
                Task { @MainActor in
                    Self.handleRequest(request, respond: respond)
                }
            },
            onFinish: { [weak self] in
                self?.removeConnection(id: connectionId)
            }
        )
        connectionsLock.lock()
        activeConnections[connectionId] = handler
        connectionsLock.unlock()
        handler.start()
    }

    private static func isLoopbackHost(_ host: NWEndpoint.Host) -> Bool {
        let value = host.debugDescription.lowercased()
        return value == "127.0.0.1" || value == "::1" || value == "localhost"
    }

    private static func normalizedPort(_ port: Int) -> Int {
        min(max(port, 1), 65535)
    }

    private static func resolvePort(_ port: Int) -> NWEndpoint.Port? {
        let normalized = normalizedPort(port)
        if DeckUserDefaults.cliBridgePort != normalized {
            DeckUserDefaults.cliBridgePort = normalized
        }
        return NWEndpoint.Port(rawValue: UInt16(normalized))
    }

    private nonisolated func removeConnection(id: ObjectIdentifier) {
        connectionsLock.lock()
        activeConnections.removeValue(forKey: id)
        connectionsLock.unlock()
    }
}
