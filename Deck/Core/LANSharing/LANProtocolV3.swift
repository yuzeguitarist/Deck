// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Deck 1.4.8+ LAN Sharing Protocol v3 cryptography and state invariants.
// Intentionally breaks compatibility with 1.4.7 (v1/v2); all participating devices must run 1.4.8+.

import CryptoKit
import Foundation
import Security

nonisolated enum LANProtocolV3 {
    static let multipeerProtocolVersion = 3
    static let multipeerMinimumSupportedVersion = 3
    static let directConnectProtocolVersion = 3
    static let directConnectMinimumSupportedVersion = 3

    static let inviteTimestampWindowSeconds: TimeInterval = 60

    enum CryptoError: Error, Equatable {
        case randomGenerationFailed(OSStatus)
        case invalidKeyMaterial
        case invalidSignature
        case encryptionFailed
        case decryptionFailed
    }

    // MARK: - Protocol Compatibility & Primitives

    static func isProtocolCompatible(
        remoteVersion: Int?,
        remoteMinimum: Int?,
        localVersion: Int,
        localMinimum: Int
    ) -> Bool {
        guard let remoteVersion, remoteVersion >= localMinimum else { return false }
        let effectiveRemoteMin = remoteMinimum ?? remoteVersion
        guard effectiveRemoteMin > 0, effectiveRemoteMin <= remoteVersion else { return false }
        return effectiveRemoteMin <= localVersion
    }

    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        let maxLen = max(lhs.count, rhs.count)
        var diff: UInt8 = lhs.count == rhs.count ? 0 : 1
        lhs.withUnsafeBytes { leftRaw in
            rhs.withUnsafeBytes { rightRaw in
                let left = leftRaw.bindMemory(to: UInt8.self)
                let right = rightRaw.bindMemory(to: UInt8.self)
                for index in 0..<maxLen {
                    let a: UInt8 = index < left.count ? left[index] : 0
                    let b: UInt8 = index < right.count ? right[index] : 0
                    diff |= a ^ b
                }
            }
        }
        return diff == 0
    }

    static func randomBytes(_ count: Int) throws -> Data {
        precondition(count > 0)
        var data = Data(count: count)
        let status: OSStatus = data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else {
            throw CryptoError.randomGenerationFailed(status)
        }
        return data
    }

    /// Generates an unbiased 6-digit one-time pairing code using CSPRNG rejection sampling.
    static func randomSixDigitCode() throws -> String {
        let upperBound: UInt32 = 1_000_000
        let limit = UInt32.max - (UInt32.max % upperBound)
        while true {
            let bytes = try randomBytes(4)
            let value = bytes.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            if value < limit {
                return String(format: "%06u", value % upperBound)
            }
        }
    }

    // MARK: - Multipeer v3 Ed25519 Identity Proofs (N03 / D05)

    static func inviteTranscript(
        senderDeviceId: String,
        targetDeviceId: String,
        timestamp: Int64,
        inviteNonce: Data
    ) -> Data {
        var data = Data("deck-mp-v3-invite|".utf8)
        appendLengthPrefixed(Data(senderDeviceId.utf8), to: &data)
        appendLengthPrefixed(Data(targetDeviceId.utf8), to: &data)
        var ts = timestamp.bigEndian
        withUnsafeBytes(of: &ts) { data.append(contentsOf: $0) }
        appendLengthPrefixed(inviteNonce, to: &data)
        return data
    }

    static func signInvite(
        privateKey: Curve25519.Signing.PrivateKey,
        senderDeviceId: String,
        targetDeviceId: String,
        timestamp: Int64,
        inviteNonce: Data
    ) throws -> Data {
        let message = inviteTranscript(
            senderDeviceId: senderDeviceId,
            targetDeviceId: targetDeviceId,
            timestamp: timestamp,
            inviteNonce: inviteNonce
        )
        return try privateKey.signature(for: message)
    }

    static func verifyInvite(
        signature: Data,
        publicKeyRaw: Data,
        senderDeviceId: String,
        targetDeviceId: String,
        timestamp: Int64,
        inviteNonce: Data,
        now: Date = Date()
    ) -> Bool {
        guard inviteNonce.count >= 16,
              abs(now.timeIntervalSince1970 - TimeInterval(timestamp)) <= inviteTimestampWindowSeconds,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyRaw) else {
            return false
        }
        let message = inviteTranscript(
            senderDeviceId: senderDeviceId,
            targetDeviceId: targetDeviceId,
            timestamp: timestamp,
            inviteNonce: inviteNonce
        )
        return publicKey.isValidSignature(signature, for: message)
    }

    static func identityChallengeTranscript(
        challengerDeviceId: String,
        responderDeviceId: String,
        challengeNonce: Data
    ) -> Data {
        var data = Data("deck-mp-v3-id-auth|".utf8)
        appendLengthPrefixed(Data(challengerDeviceId.utf8), to: &data)
        appendLengthPrefixed(Data(responderDeviceId.utf8), to: &data)
        appendLengthPrefixed(challengeNonce, to: &data)
        return data
    }

    static func signIdentityChallenge(
        privateKey: Curve25519.Signing.PrivateKey,
        challengerDeviceId: String,
        responderDeviceId: String,
        challengeNonce: Data
    ) throws -> Data {
        let message = identityChallengeTranscript(
            challengerDeviceId: challengerDeviceId,
            responderDeviceId: responderDeviceId,
            challengeNonce: challengeNonce
        )
        return try privateKey.signature(for: message)
    }

    static func verifyIdentityChallenge(
        signature: Data,
        publicKeyRaw: Data,
        challengerDeviceId: String,
        responderDeviceId: String,
        challengeNonce: Data
    ) -> Bool {
        guard challengeNonce.count >= 16,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyRaw) else {
            return false
        }
        let message = identityChallengeTranscript(
            challengerDeviceId: challengerDeviceId,
            responderDeviceId: responderDeviceId,
            challengeNonce: challengeNonce
        )
        return publicKey.isValidSignature(signature, for: message)
    }

    // MARK: - Multipeer v3 Commit-then-Reveal X25519 SAS & Directional Keys (N02 / D06)

    enum MultipeerRole: String, Sendable, Equatable {
        case initiator
        case responder

        var sendDirection: String {
            self == .initiator ? "s2r" : "r2s"
        }

        var receiveDirection: String {
            self == .initiator ? "r2s" : "s2r"
        }
    }

    struct MultipeerSessionKeys: Sendable {
        let sessionId: Data
        let sendKey: SymmetricKey
        let receiveKey: SymmetricKey
        let sendDirection: String
        let receiveDirection: String
    }

    struct MultipeerPairingKeys: Sendable {
        let transcriptHash: Data
        let sasCode: String
        let senderConfirmTag: Data
        let receiverConfirmTag: Data
        let sessionKeys: MultipeerSessionKeys
    }

    /// Sender commits to `(senderEphemeralPublicKey, senderNonce, senderIdentityPublicKey)` before seeing
    /// the receiver's ephemeral key, preventing an active MITM from grinding keys to match the 6-digit SAS.
    static func multipeerPairCommitment(
        senderEphemeralPublicKeyRaw: Data,
        senderNonce: Data,
        senderIdentityPublicKeyRaw: Data
    ) -> Data {
        var data = Data("deck-mp-v3-commit|".utf8)
        appendLengthPrefixed(senderEphemeralPublicKeyRaw, to: &data)
        appendLengthPrefixed(senderNonce, to: &data)
        appendLengthPrefixed(senderIdentityPublicKeyRaw, to: &data)
        return Data(SHA256.hash(data: data))
    }

    static func deriveMultipeerSASKeys(
        localEphemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        remoteEphemeralPublicKeyRaw: Data,
        senderCommit: Data,
        senderEphemeralPublicKeyRaw: Data,
        receiverEphemeralPublicKeyRaw: Data,
        senderNonce: Data,
        receiverNonce: Data,
        senderIdentityPublicKeyRaw: Data,
        receiverIdentityPublicKeyRaw: Data,
        role: MultipeerRole
    ) throws -> MultipeerPairingKeys {
        guard senderCommit.count == 32,
              senderEphemeralPublicKeyRaw.count == 32,
              receiverEphemeralPublicKeyRaw.count == 32,
              senderNonce.count == 32,
              receiverNonce.count == 32,
              senderIdentityPublicKeyRaw.count == 32,
              receiverIdentityPublicKeyRaw.count == 32 else {
            throw CryptoError.invalidKeyMaterial
        }

        let expectedCommit = multipeerPairCommitment(
            senderEphemeralPublicKeyRaw: senderEphemeralPublicKeyRaw,
            senderNonce: senderNonce,
            senderIdentityPublicKeyRaw: senderIdentityPublicKeyRaw
        )
        guard constantTimeEquals(senderCommit, expectedCommit) else {
            throw CryptoError.invalidSignature
        }

        let remotePublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remoteEphemeralPublicKeyRaw)
        let sharedSecret = try localEphemeralPrivateKey.sharedSecretFromKeyAgreement(with: remotePublicKey)

        var transcript = Data("deck-mp-v3-sas-pair|".utf8)
        appendLengthPrefixed(senderCommit, to: &transcript)
        appendLengthPrefixed(senderEphemeralPublicKeyRaw, to: &transcript)
        appendLengthPrefixed(receiverEphemeralPublicKeyRaw, to: &transcript)
        appendLengthPrefixed(senderNonce, to: &transcript)
        appendLengthPrefixed(receiverNonce, to: &transcript)
        appendLengthPrefixed(senderIdentityPublicKeyRaw, to: &transcript)
        appendLengthPrefixed(receiverIdentityPublicKeyRaw, to: &transcript)
        let transcriptHash = Data(SHA256.hash(data: transcript))

        // Derive 6-digit Short Authentication String directly from the committed DH transcript.
        // Because the SAS is verified locally by the human before any confirmation MAC is sent,
        // an active MITM has zero offline brute-force oracle and only a 1-in-1,000,000 online guess chance.
        let sasKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: transcriptHash,
            sharedInfo: Data("deck-mp-v3-sas-code".utf8),
            outputByteCount: 8
        )
        let sasNumber: UInt64 = sasKey.withUnsafeBytes { raw in
            raw.load(as: UInt64.self).bigEndian % 1_000_000
        }
        let sasCode = String(format: "%06llu", sasNumber)

        let senderConfirmKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: transcriptHash,
            sharedInfo: Data("deck-mp-v3-confirm-s".utf8),
            outputByteCount: 32
        )
        let receiverConfirmKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: transcriptHash,
            sharedInfo: Data("deck-mp-v3-confirm-r".utf8),
            outputByteCount: 32
        )
        let s2rKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: transcriptHash,
            sharedInfo: Data("deck-mp-v3-session-s2r".utf8),
            outputByteCount: 32
        )
        let r2sKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: transcriptHash,
            sharedInfo: Data("deck-mp-v3-session-r2s".utf8),
            outputByteCount: 32
        )

        let senderTag = Data(HMAC<SHA256>.authenticationCode(for: transcriptHash, using: senderConfirmKey))
        let receiverTag = Data(HMAC<SHA256>.authenticationCode(for: transcriptHash, using: receiverConfirmKey))
        let sessionId = Data(transcriptHash.prefix(16))
        let sessionKeys = MultipeerSessionKeys(
            sessionId: sessionId,
            sendKey: role == .initiator ? s2rKey : r2sKey,
            receiveKey: role == .initiator ? r2sKey : s2rKey,
            sendDirection: role.sendDirection,
            receiveDirection: role.receiveDirection
        )

        return MultipeerPairingKeys(
            transcriptHash: transcriptHash,
            sasCode: sasCode,
            senderConfirmTag: senderTag,
            receiverConfirmTag: receiverTag,
            sessionKeys: sessionKeys
        )
    }

    // MARK: - Multipeer v3 Directional Layer-2 AEAD Envelopes (N23)

    static func multipeerAAD(
        sessionId: Data,
        direction: String,
        kind: String,
        transferId: String,
        sequence: UInt32
    ) -> Data {
        var aad = Data("deck-mp-v3-aead|".utf8)
        appendLengthPrefixed(sessionId, to: &aad)
        appendLengthPrefixed(Data(direction.utf8), to: &aad)
        appendLengthPrefixed(Data(kind.utf8), to: &aad)
        appendLengthPrefixed(Data(transferId.utf8), to: &aad)
        var seq = sequence.bigEndian
        withUnsafeBytes(of: &seq) { aad.append(contentsOf: $0) }
        return aad
    }

    static func sealMultipeerEnvelope(
        plaintext: Data,
        key: SymmetricKey,
        sessionId: Data,
        direction: String,
        kind: String,
        transferId: String,
        sequence: UInt32
    ) throws -> Data {
        let aad = multipeerAAD(
            sessionId: sessionId,
            direction: direction,
            kind: kind,
            transferId: transferId,
            sequence: sequence
        )
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = box.combined else {
            throw CryptoError.encryptionFailed
        }
        return combined
    }

    static func openMultipeerEnvelope(
        ciphertext: Data,
        key: SymmetricKey,
        sessionId: Data,
        direction: String,
        kind: String,
        transferId: String,
        sequence: UInt32
    ) throws -> Data {
        let aad = multipeerAAD(
            sessionId: sessionId,
            direction: direction,
            kind: kind,
            transferId: transferId,
            sequence: sequence
        )
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }

    // MARK: - DirectConnect v3 Mutual PSK Handshake & Directional Session Keys (N04 / N06 / D08)

    enum DirectConnectRole: String, Sendable, Equatable {
        case server
        case client

        var sendDirection: String {
            self == .client ? "c2s" : "s2c"
        }

        var receiveDirection: String {
            self == .client ? "s2c" : "c2s"
        }
    }

    enum DirectEnvelopeKind: String, Sendable {
        case inlineData = "inline"
        case streamStart = "stream_start"
        case streamChunk = "stream_chunk"
        case streamEnd = "stream_end"
    }

    struct DirectSessionKeys: Sendable {
        let sessionId: Data
        let sendKey: SymmetricKey
        let receiveKey: SymmetricKey
        let sendDirection: String
        let receiveDirection: String
    }

    static func directClientProof(
        psk: Data,
        sessionId: Data,
        serverNonce: Data,
        clientNonce: Data
    ) -> Data {
        var message = Data("deck-dc-v3|client-auth|".utf8)
        appendLengthPrefixed(sessionId, to: &message)
        appendLengthPrefixed(serverNonce, to: &message)
        appendLengthPrefixed(clientNonce, to: &message)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: psk)))
    }

    static func directServerProof(
        psk: Data,
        sessionId: Data,
        serverNonce: Data,
        clientNonce: Data
    ) -> Data {
        var message = Data("deck-dc-v3|server-auth|".utf8)
        appendLengthPrefixed(sessionId, to: &message)
        appendLengthPrefixed(serverNonce, to: &message)
        appendLengthPrefixed(clientNonce, to: &message)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: psk)))
    }

    static func deriveDirectSessionKeys(
        psk: Data,
        sessionId: Data,
        serverNonce: Data,
        clientNonce: Data,
        role: DirectConnectRole
    ) throws -> DirectSessionKeys {
        guard [16, 24, 32].contains(psk.count),
              sessionId.count == 16,
              serverNonce.count == 32,
              clientNonce.count == 32 else {
            throw CryptoError.invalidKeyMaterial
        }
        var salt = Data("deck-dc-v3-salt|".utf8)
        appendLengthPrefixed(sessionId, to: &salt)
        appendLengthPrefixed(serverNonce, to: &salt)
        appendLengthPrefixed(clientNonce, to: &salt)

        let ikm = SymmetricKey(data: psk)
        let c2s = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Data("deck-dc-v3-c2s".utf8),
            outputByteCount: 32
        )
        let s2c = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: Data("deck-dc-v3-s2c".utf8),
            outputByteCount: 32
        )
        return DirectSessionKeys(
            sessionId: sessionId,
            sendKey: role == .client ? c2s : s2c,
            receiveKey: role == .client ? s2c : c2s,
            sendDirection: role.sendDirection,
            receiveDirection: role.receiveDirection
        )
    }

    static func directAAD(
        sessionId: Data,
        direction: String,
        kind: DirectEnvelopeKind,
        transferId: String,
        sequence: UInt32 = 0
    ) -> Data {
        var aad = Data("deck-dc-v3-aead|".utf8)
        appendLengthPrefixed(sessionId, to: &aad)
        appendLengthPrefixed(Data(direction.utf8), to: &aad)
        appendLengthPrefixed(Data(kind.rawValue.utf8), to: &aad)
        appendLengthPrefixed(Data(transferId.utf8), to: &aad)
        var seq = sequence.bigEndian
        withUnsafeBytes(of: &seq) { aad.append(contentsOf: $0) }
        return aad
    }

    static func sealDirectEnvelope(
        plaintext: Data,
        key: SymmetricKey,
        sessionId: Data,
        direction: String,
        kind: DirectEnvelopeKind,
        transferId: String,
        sequence: UInt32 = 0
    ) throws -> Data {
        let aad = directAAD(
            sessionId: sessionId,
            direction: direction,
            kind: kind,
            transferId: transferId,
            sequence: sequence
        )
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = box.combined else {
            throw CryptoError.encryptionFailed
        }
        return combined
    }

    static func openDirectEnvelope(
        ciphertext: Data,
        key: SymmetricKey,
        sessionId: Data,
        direction: String,
        kind: DirectEnvelopeKind,
        transferId: String,
        sequence: UInt32 = 0
    ) throws -> Data {
        let aad = directAAD(
            sessionId: sessionId,
            direction: direction,
            kind: kind,
            transferId: transferId,
            sequence: sequence
        )
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }

    // MARK: - Helpers

    private static func appendLengthPrefixed(_ chunk: Data, to buffer: inout Data) {
        var length = UInt32(chunk.count).bigEndian
        withUnsafeBytes(of: &length) { buffer.append(contentsOf: $0) }
        buffer.append(chunk)
    }
}
