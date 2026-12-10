// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The socket deckclip connects to. Only the deckclip inside this app, run by the same person, gets a
// connection; each then proves that it knows Deck's token (DeckClipHandshake).

import Foundation

@Observable
final class DeckClipSocketService {
    static let shared = DeckClipSocketService()

    private(set) var isListening = false
    private(set) var lastError: String?

    @ObservationIgnored
    private nonisolated let ioQueue = DispatchQueue(label: "deck.deckclip.socket", qos: .utility)
    @ObservationIgnored
    private var acceptSource: DispatchSourceRead?
    @ObservationIgnored
    private nonisolated(unsafe) var connections: [ObjectIdentifier: DeckClipConnection] = [:]
    @ObservationIgnored
    private nonisolated let connectionsLock = NSLock()

    /// A client is connected, for example `deckclip watch`.
    nonisolated var hasConnections: Bool {
        connectionsLock.lock()
        defer { connectionsLock.unlock() }
        return !connections.isEmpty
    }

    nonisolated static var socketPath: String {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("deckclip.sock")
            .path
    }

    private init() {}

    // MARK: - Lifecycle

    /// Whether an AI chat's agent is reaching Deck's tools through the socket.
    @ObservationIgnored
    private var neededByAgents = false

    func setNeededByAgents(_ needed: Bool) {
        neededByAgents = needed
        updateRunning()
    }

    /// Runs the socket while the Deck CLI is on or an AI chat's agent needs it.
    func updateRunning() {
        if DeckUserDefaults.cliBridgeEnabled || neededByAgents {
            start()
        } else {
            stop()
        }
    }

    func start() {
        guard acceptSource == nil else { return }
        // deckclip needs the token before it can say anything.
        _ = DeckClipAuth.token

        let path = Self.socketPath

        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(
            atPath: dir,
            withIntermediateDirectories: true
        )

        unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            updateState(false, error: "socket() failed: \(errnoString())")
            return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathCString = path.utf8CString
        guard pathCString.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            updateState(false, error: "Socket path too long")
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, byte) in pathCString.enumerated() {
                buf[i] = UInt8(bitPattern: byte)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            updateState(false, error: "bind() failed: \(errnoString())")
            return
        }

        Darwin.chmod(path, 0o600)

        guard Darwin.listen(fd, 64) == 0 else {
            Darwin.close(fd)
            unlink(path)
            updateState(false, error: "listen() failed: \(errnoString())")
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler(handler: Self.makeAcceptEventHandler(for: self, socket: fd))
        source.setCancelHandler(handler: Self.makeAcceptCancelHandler(socket: fd))
        source.resume()
        acceptSource = source

        updateState(true, error: nil)
        log.info("DeckClip socket listening at \(path)")
    }

    private nonisolated static func makeAcceptEventHandler(for service: DeckClipSocketService, socket: Int32) -> () -> Void {
        { [weak service] in service?.acceptConnection(from: socket) }
    }

    /// Closes the source's own socket only: by now the service may listen at another one.
    private nonisolated static func makeAcceptCancelHandler(socket: Int32) -> () -> Void {
        { Darwin.close(socket) }
    }

    func stop() {
        guard let acceptSource else { return }
        acceptSource.cancel()
        self.acceptSource = nil
        unlink(Self.socketPath)

        connectionsLock.lock()
        let conns = Array(connections.values)
        connections.removeAll()
        connectionsLock.unlock()

        for conn in conns { conn.close() }

        updateState(false, error: nil)
    }

    // MARK: - Accept

    private nonisolated static let maxConnections = 64

    private nonisolated func acceptConnection(from server: Int32) {
        let client = Darwin.accept(server, nil, nil)
        guard client >= 0 else { return }
        // Checking a signature takes a moment; the next deckclip does not wait for it.
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard let peer = DeckClipPeer(socket: client), peer.isDeckclip else {
                log.error("DeckClip: refused a connection that is not from this app's deckclip")
                Darwin.close(client)
                return
            }
            let connection = DeckClipConnection(socket: client, peer: peer) { [weak self] connection in
                guard let self else { return }
                connectionsLock.withLock { self.connections[ObjectIdentifier(connection)] = nil }
            }
            let isRoom = connectionsLock.withLock {
                guard connections.count < Self.maxConnections else { return false }
                connections[ObjectIdentifier(connection)] = connection
                return true
            }
            guard isRoom else {
                Darwin.close(client)
                return
            }
            connection.start()
        }
    }

    private func updateState(_ listening: Bool, error: String?) {
        Task { @MainActor [weak self] in
            self?.isListening = listening
            if let error { self?.lastError = error }
            else if listening { self?.lastError = nil }
        }
    }

    private func errnoString() -> String {
        String(cString: strerror(errno))
    }
}
