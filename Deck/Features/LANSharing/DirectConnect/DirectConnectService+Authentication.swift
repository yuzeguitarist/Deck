// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network
import CryptoKit

extension DirectConnectService {
    func sendChallenge(to connection: NWConnection, ipAddress: String) {
        // Generate a 32-byte random challenge
        var challenge = Data(count: 32)
        let status: OSStatus = challenge.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
        }
        guard status == errSecSuccess else {
            log.error("DirectConnect: Failed to generate random challenge (\(status))")
            connection.cancel()
            return
        }

        pendingChallenges[ipAddress] = challenge
        pendingAuthSuccess.remove(ipAddress)

        let message = DirectMessage(type: .challenge, payload: challenge)
        sendMessage(message, to: connection)
        log.debug("DirectConnect: Sent challenge to \(ipAddress)")
    }

    func handleChallenge(_ challenge: Data, from ipAddress: String) {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }),
              let connection = connections[ipAddress] else { return }

        guard let pskData = Data(base64Encoded: peer.psk) else {
            log.error("DirectConnect: Invalid PSK for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        let key = SymmetricKey(data: pskData)
        let signature = HMAC<SHA256>.authenticationCode(for: challenge, using: key)
        let signatureData = Data(signature)

        let response = DirectMessage(type: .challengeResponse, payload: signatureData)
        sendMessage(response, to: connection)
        pendingAuthSuccess.insert(ipAddress)
        log.debug("DirectConnect: Sent challenge response to \(ipAddress)")
    }

    func handleChallengeResponse(_ response: Data, from ipAddress: String) {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }),
              let challenge = pendingChallenges[ipAddress],
              let connection = connections[ipAddress] else { return }

        guard let pskData = Data(base64Encoded: peer.psk) else {
            log.error("DirectConnect: Invalid PSK for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        let key = SymmetricKey(data: pskData)
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: challenge, using: key)

        guard timingSafeCompare(response, Data(expectedSignature)) else {
            log.warn("DirectConnect: Authentication failed for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        pendingChallenges.removeValue(forKey: ipAddress)
        pendingAuthSuccess.remove(ipAddress)
        authenticatedConnections.insert(ipAddress)

        let successMessage = DirectMessage(type: .authSuccess, payload: Data())
        sendMessage(successMessage, to: connection)

        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            manualPeers[index].isConnected = true
            manualPeers[index].lastSeen = Date()
            onConnectionStateChanged?(manualPeers[index], true)
            saveManualPeers()
        }

        log.info("DirectConnect: Authenticated \(ipAddress)")
    }

    func handleAuthSuccess(from ipAddress: String) {
        guard pendingAuthSuccess.remove(ipAddress) != nil else {
            log.warn("DirectConnect: Ignored unexpected authSuccess from \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }
        authenticatedConnections.insert(ipAddress)

        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            manualPeers[index].isConnected = true
            manualPeers[index].lastSeen = Date()
            onConnectionStateChanged?(manualPeers[index], true)
            saveManualPeers()
        }

        log.info("DirectConnect: Authentication confirmed with \(ipAddress)")
    }

    func rejectConnection(_ ipAddress: String) {
        markAsDisconnected(ipAddress)

        if let connection = connections[ipAddress] {
            let rejectMessage = DirectMessage(type: .authFailed, payload: Data())
            sendMessage(rejectMessage, to: connection)

            // Delay closing so the peer receives the rejection message
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                connection.cancel()
            }
        }
        connections.removeValue(forKey: ipAddress)
        bufferStore.clear(for: ipAddress)
        streamStore.clear(ipAddress: ipAddress)
        activeConnectionRegistry.remove(for: ipAddress)
        connectionIdentifiers.removeValue(forKey: ipAddress)
        authenticatedConnections.remove(ipAddress)
        pendingChallenges.removeValue(forKey: ipAddress)
        pendingAuthSuccess.remove(ipAddress)
    }

    private func timingSafeCompare(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        lhs.withUnsafeBytes { leftBytes in
            rhs.withUnsafeBytes { rightBytes in
                let left = leftBytes.bindMemory(to: UInt8.self)
                let right = rightBytes.bindMemory(to: UInt8.self)
                for i in 0..<lhs.count {
                    diff |= left[i] ^ right[i]
                }
            }
        }
        return diff == 0
    }
}
