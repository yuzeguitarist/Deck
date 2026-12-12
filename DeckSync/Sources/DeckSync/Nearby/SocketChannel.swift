// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

/// A connection over the local network, or over Wi-Fi between two devices without one.
struct SocketChannel: ByteChannel {
    let way = NearbyWay.network
    private let connection: NWConnection

    init(_ connection: NWConnection) {
        self.connection = connection
        // When the device leaves the network, the connection would only notice after half a minute.
        connection.viabilityUpdateHandler = { [weak connection] isViable in
            if !isViable { connection?.cancel() }
        }
        connection.start(queue: .global(qos: .userInitiated))
    }

    static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 8
        // A VPN can leave the interface viable while packets get no answer. Bound retries on
        // an established route too, so another connection can take over from the last place.
        tcp.connectionDropTime = 8
        tcp.persistTimeout = 12
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = true
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.serviceClass = .responsiveData
        return parameters
    }

    func read(_ count: Int) async throws -> Data {
        if count == 0 { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? ChannelError.closed)
                }
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func close() { connection.cancel() }
}
