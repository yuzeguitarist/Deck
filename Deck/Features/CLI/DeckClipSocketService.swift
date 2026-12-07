// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Unix Domain Socket listener for the DeckClip CLI protocol.
// Replaces TCP/HTTP CLI Bridge with a more secure UDS-based approach.
//
// Protocol framing:
//   [0xDE 0xCC] [4-byte big-endian length] [JSON payload]
//
// Auth flow:
//   1. CLI connects → server validates PID binary hash
//   2. CLI sends auth frame with token → server returns session_token
//   3. All subsequent requests signed with HMAC-SHA256

import Foundation

@Observable
final class DeckClipSocketService {
    static let shared = DeckClipSocketService()

    private(set) var isListening = false
    private(set) var lastError: String?

    @ObservationIgnored
    private nonisolated(unsafe) var serverFD: Int32 = -1
    @ObservationIgnored
    private nonisolated let ioQueue = DispatchQueue(label: "deck.deckclip.socket", qos: .utility)
    @ObservationIgnored
    private nonisolated(unsafe) var acceptSource: DispatchSourceRead?
    @ObservationIgnored
    private nonisolated(unsafe) var connections: [Int32: DeckClipConnection] = [:]
    @ObservationIgnored
    private nonisolated let connectionsLock = NSLock()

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
        guard serverFD == -1 else { return }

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

        // Restrict socket file to owner only (rwx------)
        Darwin.chmod(path, 0o700)

        guard Darwin.listen(fd, 5) == 0 else {
            Darwin.close(fd)
            unlink(path)
            updateState(false, error: "listen() failed: \(errnoString())")
            return
        }

        serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler(handler: Self.makeAcceptEventHandler(for: self))
        source.setCancelHandler(handler: Self.makeAcceptCancelHandler(for: self, socketPath: path))
        source.resume()
        acceptSource = source

        updateState(true, error: nil)
        log.info("DeckClip socket listening at \(path)")
    }

    private nonisolated static func makeAcceptEventHandler(
        for service: DeckClipSocketService
    ) -> () -> Void {
        { [weak service] in
            service?.acceptConnection()
        }
    }

    private nonisolated static func makeAcceptCancelHandler(
        for service: DeckClipSocketService,
        socketPath path: String
    ) -> () -> Void {
        { [weak service] in
            guard let service else {
                unlink(path)
                return
            }
            if service.serverFD >= 0 {
                Darwin.close(service.serverFD)
                service.serverFD = -1
            }
            unlink(path)
        }
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil

        connectionsLock.lock()
        let conns = Array(connections.values)
        connections.removeAll()
        connectionsLock.unlock()

        for conn in conns { conn.close() }

        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
        unlink(Self.socketPath)

        updateState(false, error: nil)
    }

    // MARK: - Accept

    private nonisolated func acceptConnection() {
        var addr = sockaddr_un()
        var len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let clientFD = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.accept(serverFD, sockPtr, &len)
            }
        }
        guard clientFD >= 0 else { return }

        var pid: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(clientFD, 0 /* SOL_LOCAL */, 0x002 /* LOCAL_PEERPID */, &pid, &pidLen)

        if !DeckClipPeerValidator.shared.validate(pid: pid) {
            Darwin.close(clientFD)
            log.error("DeckClip: rejected PID \(pid) — binary hash mismatch")
            return
        }

        let conn = DeckClipConnection(fd: clientFD, pid: pid, queue: ioQueue) { [weak self] fd in
            self?.removeConnection(fd: fd)
        }

        connectionsLock.lock()
        connections[clientFD] = conn
        connectionsLock.unlock()

        conn.start()
    }

    private nonisolated func removeConnection(fd: Int32) {
        connectionsLock.lock()
        connections.removeValue(forKey: fd)
        connectionsLock.unlock()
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
