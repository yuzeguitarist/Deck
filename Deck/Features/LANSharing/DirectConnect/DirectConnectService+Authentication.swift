// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Network

extension DirectConnectService {
    /// Server -> Client: initiate v3 mutual PSK handshake with random 16-byte sessionId + 32-byte serverNonce (N04).
    func sendChallenge(to connection: NWConnection, ipAddress: String) {
        guard connectionRoles[ipAddress] == .server else {
            log.warn("DirectConnect v3: refusing to send challenge on non-server connection \(ipAddress)")
            return
        }
        guard let sessionId = try? LANProtocolV3.randomBytes(16),
              let serverNonce = try? LANProtocolV3.randomBytes(32) else {
            log.error("DirectConnect v3: failed to generate random challenge")
            connection.cancel()
            return
        }

        pendingServerHandshakes[ipAddress] = PendingServerHandshake(
            sessionId: sessionId,
            serverNonce: serverNonce
        )
        pendingClientHandshakes.removeValue(forKey: ipAddress)

        let payload = DirectHandshakeChallenge(
            protocolVersion: directProtocolVersion,
            minimumSupportedProtocolVersion: minimumSupportedDirectProtocolVersion,
            appVersion: currentAppVersionString(),
            sessionId: sessionId,
            serverNonce: serverNonce
        )
        guard let payloadData = try? JSONEncoder().encode(payload) else {
            connection.cancel()
            return
        }

        let message = DirectMessage(type: .challenge, payload: payloadData)
        sendMessage(message, to: connection)
        log.debug("DirectConnect v3: sent mutual challenge to \(ipAddress)")
    }

    /// Client receives server challenge -> responds with clientNonce + HMAC proof (N04).
    func handleChallenge(_ payloadData: Data, from ipAddress: String) {
        // Strict role separation: inbound server connections NEVER accept a peer's challenge (N04).
        guard connectionRoles[ipAddress] == .client else {
            log.warn("DirectConnect v3: rejected role-reversal challenge on server connection \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }),
              let connection = connections[ipAddress] else { return }

        guard let challenge = try? JSONDecoder().decode(DirectHandshakeChallenge.self, from: payloadData),
              LANProtocolV3.isProtocolCompatible(
                remoteVersion: challenge.protocolVersion,
                remoteMinimum: challenge.minimumSupportedProtocolVersion,
                localVersion: directProtocolVersion,
                localMinimum: minimumSupportedDirectProtocolVersion
              ),
              challenge.sessionId.count == 16,
              challenge.serverNonce.count == 32 else {
            log.warn("DirectConnect v3: rejected incompatible or malformed challenge from \(ipAddress) (requires Deck 1.4.8+)")
            rejectConnection(ipAddress)
            return
        }

        updatePeerProtocolMetadata(
            for: ipAddress,
            protocolVersion: challenge.protocolVersion,
            minimumSupportedProtocolVersion: challenge.minimumSupportedProtocolVersion,
            appVersion: challenge.appVersion
        )

        guard let pskData = Data(base64Encoded: peer.psk),
              [16, 24, 32].contains(pskData.count),
              let clientNonce = try? LANProtocolV3.randomBytes(32) else {
            log.error("DirectConnect v3: invalid PSK or RNG failure for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        let clientProof = LANProtocolV3.directClientProof(
            psk: pskData,
            sessionId: challenge.sessionId,
            serverNonce: challenge.serverNonce,
            clientNonce: clientNonce
        )
        let responsePayload = DirectHandshakeResponse(
            protocolVersion: directProtocolVersion,
            minimumSupportedProtocolVersion: minimumSupportedDirectProtocolVersion,
            appVersion: currentAppVersionString(),
            clientNonce: clientNonce,
            clientProof: clientProof
        )
        guard let responseData = try? JSONEncoder().encode(responsePayload) else {
            rejectConnection(ipAddress)
            return
        }

        pendingClientHandshakes[ipAddress] = PendingClientHandshake(
            sessionId: challenge.sessionId,
            serverNonce: challenge.serverNonce,
            clientNonce: clientNonce
        )

        let message = DirectMessage(type: .challengeResponse, payload: responseData)
        sendMessage(message, to: connection)
        log.debug("DirectConnect v3: sent mutual challenge response to \(ipAddress)")
    }

    /// Server verifies clientProof, derives directional session keys, and replies with serverProof (N04).
    func handleChallengeResponse(_ payloadData: Data, from ipAddress: String) {
        guard connectionRoles[ipAddress] == .server,
              let handshake = pendingServerHandshakes[ipAddress],
              let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }),
              let connection = connections[ipAddress] else {
            rejectConnection(ipAddress)
            return
        }

        guard let response = try? JSONDecoder().decode(DirectHandshakeResponse.self, from: payloadData),
              LANProtocolV3.isProtocolCompatible(
                remoteVersion: response.protocolVersion,
                remoteMinimum: response.minimumSupportedProtocolVersion,
                localVersion: directProtocolVersion,
                localMinimum: minimumSupportedDirectProtocolVersion
              ),
              response.clientNonce.count == 32,
              let pskData = Data(base64Encoded: peer.psk),
              [16, 24, 32].contains(pskData.count) else {
            log.warn("DirectConnect v3: rejected incompatible or malformed challengeResponse from \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        let expectedClientProof = LANProtocolV3.directClientProof(
            psk: pskData,
            sessionId: handshake.sessionId,
            serverNonce: handshake.serverNonce,
            clientNonce: response.clientNonce
        )
        guard LANProtocolV3.constantTimeEquals(response.clientProof, expectedClientProof),
              let sessionKeys = try? LANProtocolV3.deriveDirectSessionKeys(
                psk: pskData,
                sessionId: handshake.sessionId,
                serverNonce: handshake.serverNonce,
                clientNonce: response.clientNonce,
                role: .server
              ) else {
            log.warn("DirectConnect v3: client PSK proof verification failed for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        updatePeerProtocolMetadata(
            for: ipAddress,
            protocolVersion: response.protocolVersion,
            minimumSupportedProtocolVersion: response.minimumSupportedProtocolVersion,
            appVersion: response.appVersion
        )

        let serverProof = LANProtocolV3.directServerProof(
            psk: pskData,
            sessionId: handshake.sessionId,
            serverNonce: handshake.serverNonce,
            clientNonce: response.clientNonce
        )
        guard let acceptData = try? JSONEncoder().encode(DirectHandshakeAccept(serverProof: serverProof)) else {
            rejectConnection(ipAddress)
            return
        }

        pendingServerHandshakes.removeValue(forKey: ipAddress)
        markAsConnected(ipAddress, sessionKeys: sessionKeys)

        let successMessage = DirectMessage(type: .authSuccess, payload: acceptData)
        sendMessage(successMessage, to: connection)
        log.info("DirectConnect v3: mutually authenticated \(ipAddress) (server)")
    }

    /// Client verifies serverProof before marking authenticated or deriving session keys (N04).
    func handleAuthSuccess(_ payloadData: Data, from ipAddress: String) {
        guard connectionRoles[ipAddress] == .client,
              let handshake = pendingClientHandshakes.removeValue(forKey: ipAddress),
              let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }),
              let pskData = Data(base64Encoded: peer.psk),
              [16, 24, 32].contains(pskData.count),
              let accept = try? JSONDecoder().decode(DirectHandshakeAccept.self, from: payloadData) else {
            log.warn("DirectConnect v3: rejected unexpected or malformed authSuccess from \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        let expectedServerProof = LANProtocolV3.directServerProof(
            psk: pskData,
            sessionId: handshake.sessionId,
            serverNonce: handshake.serverNonce,
            clientNonce: handshake.clientNonce
        )
        guard LANProtocolV3.constantTimeEquals(accept.serverProof, expectedServerProof),
              let sessionKeys = try? LANProtocolV3.deriveDirectSessionKeys(
                psk: pskData,
                sessionId: handshake.sessionId,
                serverNonce: handshake.serverNonce,
                clientNonce: handshake.clientNonce,
                role: .client
              ) else {
            log.warn("DirectConnect v3: server PSK proof verification failed for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        markAsConnected(ipAddress, sessionKeys: sessionKeys)
        log.info("DirectConnect v3: mutually authenticated \(ipAddress) (client)")
    }

    func rejectConnection(_ ipAddress: String) {
        markAsDisconnected(ipAddress)

        if let connection = connections[ipAddress] {
            let rejectMessage = DirectMessage(type: .authFailed, payload: Data())
            sendMessage(rejectMessage, to: connection)

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                connection.cancel()
            }
        }
        connections.removeValue(forKey: ipAddress)
        bufferStore.clear(for: ipAddress)
        streamStore.clear(ipAddress: ipAddress)
        activeConnectionRegistry.remove(for: ipAddress)
        connectionIdentifiers.removeValue(forKey: ipAddress)
        connectionRoles.removeValue(forKey: ipAddress)
        authenticatedConnections.remove(ipAddress)
        sessionKeysByIP.removeValue(forKey: ipAddress)
        pendingServerHandshakes.removeValue(forKey: ipAddress)
        pendingClientHandshakes.removeValue(forKey: ipAddress)
    }
}
