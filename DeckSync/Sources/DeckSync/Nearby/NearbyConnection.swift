// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

/// One connection: greets, then sends and receives sealed frames until it ends.
actor NearbyConnection {
    private let connection: NWConnection
    private let key: VaultKey
    private let isCaller: Bool
    /// Whether the other side has shown that it has the key.
    private var isTrusted = false
    private var session: NearbySession?
    private var queue: [Data] = []
    private var isSending = false

    init(_ connection: NWConnection, key: VaultKey, isCaller: Bool) {
        self.connection = connection
        self.key = key
        self.isCaller = isCaller
    }

    static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 8
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = true
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.serviceClass = .responsiveData
        return parameters
    }

    /// Anybody on the network can connect. Until the first frame opens they get little time and
    /// little memory.
    private static let patience = Duration.seconds(5)
    private static let firstFrameLimit = 1024

    /// Returns when the connection is over.
    func run(as device: String, receive: @Sendable (NearbyMessage) async -> Void) async {
        connection.start(queue: .global(qos: .userInitiated))
        defer { connection.cancel() }
        let deadline = Task {
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled, !isTrusted { connection.cancel() }
        }
        defer { deadline.cancel() }
        do {
            let mine = NearbySession.greeting()
            try await send(raw: mine)
            let theirs = try await read(NearbySession.greetingLength)
            session = NearbySession(key: key, mine: mine, theirs: theirs, isCaller: isCaller)
            post(.hello(device: device))
            while !Task.isCancelled {
                let length = try await read(4).reduce(0) { $0 << 8 | Int($1) }
                guard length <= (isTrusted ? NearbySession.frameLimit : Self.firstFrameLimit) else { throw SealError.malformed }
                let frame = try await read(length)
                guard let plain = try session?.open(frame) else { return }
                isTrusted = true
                if let message = try NearbyMessage(decoding: plain) { await receive(message) }
            }
        } catch {
            return
        }
    }

    func cancel() {
        connection.cancel()
    }

    func post(_ message: NearbyMessage) {
        guard session != nil, let plain = try? message.encoded(), plain.count < NearbySession.frameLimit else { return }
        queue.append(plain)
        guard !isSending else { return }
        isSending = true
        Task { await drain() }
    }

    private func drain() async {
        defer { isSending = false }
        while !queue.isEmpty {
            let plain = queue.removeFirst()
            guard let frame = try? session?.seal(plain) else { return }
            var data = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) }
            data.append(frame)
            do { try await send(raw: data) } catch { return connection.cancel() }
        }
    }

    private func send(raw data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private func read(_ count: Int) async throws -> Data {
        if count == 0 { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? NWError.posix(.ECONNRESET))
                }
            }
        }
    }
}
