// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
@preconcurrency import MultipeerConnectivity

extension MultipeerService {
    // MARK: - v3 Commit-then-Reveal X25519 SAS Key Agreement (N02 / D06)

    func establishSecureConnection(with peer: PeerDevice) async -> Bool {
        guard peer.isProtocolCompatible else {
            await log.warn("Multipeer v3: rejecting verification with incompatible peer \(peer.displayName)")
            return false
        }

        if verificationContinuation != nil || activeVerificationPeerID != nil || pendingVerification != nil
            || isWaitingForCode || waitingCodePeerID != nil || outgoingPairing != nil || incomingPairing != nil {
            await log.warn("Verification already in progress, rejecting new request for \(peer.displayName)")
            return false
        }

        guard let session = session,
              let localIdentityPublicKeyRaw,
              let senderNonce = try? LANProtocolV3.randomBytes(32) else {
            return false
        }

        let ephemeralPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        let senderCommit = LANProtocolV3.multipeerPairCommitment(
            senderEphemeralPublicKeyRaw: ephemeralPrivateKey.publicKey.rawRepresentation,
            senderNonce: senderNonce,
            senderIdentityPublicKeyRaw: localIdentityPublicKeyRaw
        )
        let commitMessage: [String: String] = [
            "type": "verify_commit_v3",
            "pv": "\(currentProtocolVersion)",
            "commit": senderCommit.base64EncodedString(),
            "idPub": localIdentityPublicKeyRaw.base64EncodedString()
        ]
        guard let commitData = try? JSONEncoder().encode(commitMessage) else { return false }

        return await withCheckedContinuation { continuation in
            self.verificationContinuation = continuation
            self.activeVerificationPeerID = peer.id
            self.pendingVerification = peer
            self.outgoingPairing = OutgoingPairingState(
                peer: peer,
                ephemeralPrivateKey: ephemeralPrivateKey,
                senderNonce: senderNonce,
                senderCommit: senderCommit
            )

            do {
                try session.send(commitData, toPeers: [peer.id], with: .reliable)
                setupVerificationTimeout()
            } catch {
                self.resetVerificationState(result: false)
            }
        }
    }

    func handleVerifyCommitV3(_ message: [String: String], from peerID: MCPeerID) {
        guard connectedPeers.contains(where: { $0.id == peerID }) else {
            return
        }
        if let cooldownUntil = pairingCommitCooldownUntil[peerID], cooldownUntil > Date() {
            sendControlMessage(["type": "verify_failed_v3", "reason": "rate_limited"], to: peerID)
            return
        }
        guard !isWaitingForCode,
              incomingPairing == nil,
              waitingCodePeerID == nil,
              outgoingPairing == nil,
              activeVerificationPeerID == nil,
              pendingVerification == nil else {
            sendControlMessage(["type": "verify_failed_v3", "reason": "busy"], to: peerID)
            return
        }

        guard message["pv"] == "\(currentProtocolVersion)",
              let localIdentityPublicKeyRaw,
              let commitStr = message["commit"],
              let senderCommit = Data(base64Encoded: commitStr),
              senderCommit.count == 32,
              let idPubStr = message["idPub"],
              let senderIdPub = Data(base64Encoded: idPubStr),
              senderIdPub.count == 32,
              let receiverNonce = try? LANProtocolV3.randomBytes(32) else {
            sendControlMessage(["type": "verify_failed_v3", "reason": "invalid_commit"], to: peerID)
            return
        }

        // If this peer is already remembered, refuse any identity key mismatch (anti-spoofing, N03).
        if let deviceId = peerMetadata[peerID]?.deviceId,
           let remembered = rememberedPeer(forDeviceId: deviceId),
           !LANProtocolV3.constantTimeEquals(remembered.identityPublicKey, senderIdPub) {
            log.warn("Multipeer v3: peer \(peerID.displayName) presented mismatched Ed25519 key during pairing")
            sendControlMessage(["type": "verify_failed_v3", "reason": "identity_mismatch"], to: peerID)
            return
        }

        let receiverEphKey = Curve25519.KeyAgreement.PrivateKey()
        incomingPairing = IncomingPairingState(
            peerID: peerID,
            senderCommit: senderCommit,
            senderIdentityPublicKey: senderIdPub,
            ephemeralPrivateKey: receiverEphKey,
            receiverNonce: receiverNonce
        )
        waitingCodePeerID = peerID
        // Use a short 10s window while waiting for `verify_reveal_v3` so a stalled commit cannot
        // squat on the single pairing slot for 60s.
        setupVerificationTimeout(seconds: 10, cooldownPeerID: peerID)

        let challenge: [String: String] = [
            "type": "verify_challenge_v3",
            "pv": "\(currentProtocolVersion)",
            "ephPub": receiverEphKey.publicKey.rawRepresentation.base64EncodedString(),
            "nonce": receiverNonce.base64EncodedString(),
            "idPub": localIdentityPublicKeyRaw.base64EncodedString()
        ]
        sendControlMessage(challenge, to: peerID)
    }

    func handleVerifyChallengeV3(_ message: [String: String], from peerID: MCPeerID) {
        guard var state = outgoingPairing,
              activeVerificationPeerID == peerID,
              state.peer.id == peerID,
              state.peerEphemeralPublicKey == nil,
              !state.hasSubmittedLocalCode else {
            log.warn("Multipeer v3: ignoring unexpected verify_challenge_v3 from \(peerID.displayName)")
            return
        }

        guard message["pv"] == "\(currentProtocolVersion)",
              let ephPubStr = message["ephPub"],
              let receiverEphPub = Data(base64Encoded: ephPubStr),
              receiverEphPub.count == 32,
              let nonceStr = message["nonce"],
              let receiverNonce = Data(base64Encoded: nonceStr),
              receiverNonce.count == 32,
              let idPubStr = message["idPub"],
              let receiverIdPub = Data(base64Encoded: idPubStr),
              receiverIdPub.count == 32 else {
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        if let deviceId = peerMetadata[peerID]?.deviceId,
           let remembered = rememberedPeer(forDeviceId: deviceId),
           !LANProtocolV3.constantTimeEquals(remembered.identityPublicKey, receiverIdPub) {
            log.warn("Multipeer v3: peer \(peerID.displayName) presented mismatched Ed25519 key in challenge")
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        guard let localIdentityPublicKeyRaw,
              let derived = try? LANProtocolV3.deriveMultipeerSASKeys(
            localEphemeralPrivateKey: state.ephemeralPrivateKey,
            remoteEphemeralPublicKeyRaw: receiverEphPub,
            senderCommit: state.senderCommit,
            senderEphemeralPublicKeyRaw: state.ephemeralPrivateKey.publicKey.rawRepresentation,
            receiverEphemeralPublicKeyRaw: receiverEphPub,
            senderNonce: state.senderNonce,
            receiverNonce: receiverNonce,
            senderIdentityPublicKeyRaw: localIdentityPublicKeyRaw,
            receiverIdentityPublicKeyRaw: receiverIdPub,
            role: .initiator
        ) else {
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        state.peerEphemeralPublicKey = receiverEphPub
        state.peerNonce = receiverNonce
        state.peerIdentityPublicKey = receiverIdPub
        state.expectedSASCode = derived.sasCode
        state.senderConfirmTag = derived.senderConfirmTag
        state.expectedReceiverTag = derived.receiverConfirmTag
        state.transcriptHash = derived.transcriptHash
        state.derivedSessionKeys = derived.sessionKeys
        outgoingPairing = state

        let reveal: [String: String] = [
            "type": "verify_reveal_v3",
            "ephPub": state.ephemeralPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            "nonce": state.senderNonce.base64EncodedString()
        ]
        guard sendControlMessage(reveal, to: peerID) else {
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        // Now ask the local user to enter the 6-digit SAS code displayed on the peer.
        onTOTPInputRequired?(state.peer)
    }

    func handleVerifyRevealV3(_ message: [String: String], from peerID: MCPeerID) {
        guard var state = incomingPairing,
              waitingCodePeerID == peerID,
              state.peerID == peerID,
              state.senderEphemeralPublicKey == nil else {
            sendControlMessage(["type": "verify_failed_v3", "reason": "unexpected_reveal"], to: peerID)
            return
        }

        guard let ephPubStr = message["ephPub"],
              let localIdentityPublicKeyRaw,
              let senderEphPub = Data(base64Encoded: ephPubStr),
              senderEphPub.count == 32,
              let nonceStr = message["nonce"],
              let senderNonce = Data(base64Encoded: nonceStr),
              senderNonce.count == 32,
              let derived = try? LANProtocolV3.deriveMultipeerSASKeys(
                localEphemeralPrivateKey: state.ephemeralPrivateKey,
                remoteEphemeralPublicKeyRaw: senderEphPub,
                senderCommit: state.senderCommit,
                senderEphemeralPublicKeyRaw: senderEphPub,
                receiverEphemeralPublicKeyRaw: state.ephemeralPrivateKey.publicKey.rawRepresentation,
                senderNonce: senderNonce,
                receiverNonce: state.receiverNonce,
                senderIdentityPublicKeyRaw: state.senderIdentityPublicKey,
                receiverIdentityPublicKeyRaw: localIdentityPublicKeyRaw,
                role: .responder
              ) else {
            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil
            incomingPairing = nil
            isWaitingForCode = false
            waitingCodePeerID = nil
            pairingCommitCooldownUntil[peerID] = Date().addingTimeInterval(15)
            sendControlMessage(["type": "verify_failed_v3", "reason": "invalid_reveal"], to: peerID)
            onVerificationFailed?()
            return
        }

        state.senderEphemeralPublicKey = senderEphPub
        state.senderNonce = senderNonce
        state.pairingCode = derived.sasCode
        state.expectedSenderTag = derived.senderConfirmTag
        state.receiverConfirmTag = derived.receiverConfirmTag
        state.transcriptHash = derived.transcriptHash
        state.derivedSessionKeys = derived.sessionKeys
        incomingPairing = state
        isWaitingForCode = true
        // Escalate to the full human SAS display timeout now that the commit-reveal succeeded.
        setupVerificationTimeout(seconds: verificationTimeout)
        onCodeRequired?(derived.sasCode)
    }

    func submitVerificationCode(_ code: String) {
        guard var state = outgoingPairing,
              let peer = pendingVerification,
              state.peer.id == peer.id,
              let expectedSAS = state.expectedSASCode,
              let senderConfirmTag = state.senderConfirmTag,
              let transcriptHash = state.transcriptHash,
              !state.hasSubmittedLocalCode else {
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        // Verify the 6-digit SAS locally before releasing any confirmation MAC or signature
        // so an active MITM obtains zero offline brute-force oracle (N02 / D06).
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 6,
              LANProtocolV3.constantTimeEquals(Data(trimmed.utf8), Data(expectedSAS.utf8)) else {
            sendControlMessage(["type": "verify_failed_v3", "reason": "sas_mismatch"], to: peer.id)
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        guard let localIdentityPrivateKey,
              let idSig = try? localIdentityPrivateKey.signature(for: transcriptHash) else {
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        state.hasSubmittedLocalCode = true
        outgoingPairing = state

        let confirm: [String: String] = [
            "type": "verify_confirm_v3",
            "tag": senderConfirmTag.base64EncodedString(),
            "sig": idSig.base64EncodedString()
        ]
        guard sendControlMessage(confirm, to: peer.id) else {
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }
    }

    func handleVerifyConfirmV3(_ message: [String: String], from peerID: MCPeerID) {
        guard let state = incomingPairing,
              waitingCodePeerID == peerID,
              state.peerID == peerID,
              isWaitingForCode,
              let expectedSenderTag = state.expectedSenderTag,
              let receiverConfirmTag = state.receiverConfirmTag,
              let transcriptHash = state.transcriptHash,
              let sessionKeys = state.derivedSessionKeys else {
            sendControlMessage(["type": "verify_failed_v3", "reason": "no_pending_request"], to: peerID)
            return
        }

        verificationTimeoutTask?.cancel()
        verificationTimeoutTask = nil

        guard let tagStr = message["tag"],
              let localIdentityPrivateKey,
              let senderTag = Data(base64Encoded: tagStr),
              let sigStr = message["sig"],
              let senderSig = Data(base64Encoded: sigStr),
              LANProtocolV3.constantTimeEquals(senderTag, expectedSenderTag),
              let senderPubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: state.senderIdentityPublicKey),
              senderPubKey.isValidSignature(senderSig, for: transcriptHash),
              let receiverSig = try? localIdentityPrivateKey.signature(for: transcriptHash) else {
            incomingPairing = nil
            isWaitingForCode = false
            waitingCodePeerID = nil
            sendControlMessage(["type": "verify_failed_v3", "reason": "invalid_confirm"], to: peerID)
            onVerificationFailed?()
            return
        }

        if let oldKeys = peerSessionKeys[peerID] {
            replayTracker.reset(sessionId: oldKeys.sessionId)
        }
        peerSessionGenerations[peerID, default: 0] &+= 1
        peerSessionKeys[peerID] = sessionKeys
        replayTracker.reset(sessionId: sessionKeys.sessionId)
        verifiedIdentityPublicKeys[peerID] = state.senderIdentityPublicKey
        rememberTrustedPeer(peerID, verifiedPublicKey: state.senderIdentityPublicKey)
        incomingPairing = nil
        isWaitingForCode = false
        waitingCodePeerID = nil

        let accept: [String: String] = [
            "type": "verify_accept_v3",
            "tag": receiverConfirmTag.base64EncodedString(),
            "sig": receiverSig.base64EncodedString()
        ]
        sendControlMessage(accept, to: peerID)
        onVerificationSuccess?()
    }

    func handleVerifyAcceptV3(_ message: [String: String], from peerID: MCPeerID) {
        // Reject any unsolicited verify_accept_v3 before local SAS match & submission (N02 / D06).
        guard let state = outgoingPairing,
              activeVerificationPeerID == peerID,
              pendingVerification?.id == peerID,
              verificationContinuation != nil,
              state.hasSubmittedLocalCode,
              let expectedTag = state.expectedReceiverTag,
              let transcriptHash = state.transcriptHash,
              let sessionKeys = state.derivedSessionKeys,
              let peerIdPub = state.peerIdentityPublicKey else {
            log.warn("Multipeer v3: rejecting unsolicited verify_accept_v3 from \(peerID.displayName)")
            return
        }

        guard let tagStr = message["tag"],
              let receiverTag = Data(base64Encoded: tagStr),
              let sigStr = message["sig"],
              let receiverSig = Data(base64Encoded: sigStr),
              LANProtocolV3.constantTimeEquals(receiverTag, expectedTag),
              let peerPubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: peerIdPub),
              peerPubKey.isValidSignature(receiverSig, for: transcriptHash) else {
            log.warn("Multipeer v3: invalid peer confirmation/signature in verify_accept_v3 from \(peerID.displayName)")
            resetVerificationState(result: false)
            onVerificationFailed?()
            return
        }

        if let oldKeys = peerSessionKeys[peerID] {
            replayTracker.reset(sessionId: oldKeys.sessionId)
        }
        peerSessionGenerations[peerID, default: 0] &+= 1
        peerSessionKeys[peerID] = sessionKeys
        replayTracker.reset(sessionId: sessionKeys.sessionId)
        verifiedIdentityPublicKeys[peerID] = peerIdPub
        rememberTrustedPeer(peerID, verifiedPublicKey: peerIdPub)
        resetVerificationState(result: true)
        onVerificationSuccess?()
    }

    func handleVerifyFailedV3(from peerID: MCPeerID) {
        guard activeVerificationPeerID == peerID || waitingCodePeerID == peerID else {
            log.warn("Ignoring verify_failed_v3 from unexpected peer \(peerID.displayName)")
            return
        }
        log.warn("Multipeer v3 pairing verification failed with \(peerID.displayName)")
        resetVerificationState(result: false)
        onVerificationFailed?()
    }

    // MARK: - Post-Connect Ed25519 Identity Challenge (N03)

    func sendIdentityChallenge(to peerID: MCPeerID, expectedPublicKey: Data? = nil) {
        guard let nonce = try? LANProtocolV3.randomBytes(32) else { return }
        pendingIdentityChallenges[peerID] = (nonce: nonce, expectedPublicKey: expectedPublicKey)
        let challenge: [String: String] = [
            "type": "id_challenge_v3",
            "nonce": nonce.base64EncodedString(),
            "did": DeckUserDefaults.lanSharingDeviceIdentifier
        ]
        sendControlMessage(challenge, to: peerID)
    }

    func handleIdentityChallengeV3(_ message: [String: String], from peerID: MCPeerID) {
        guard let nonceStr = message["nonce"],
              let localIdentityPrivateKey,
              let nonce = Data(base64Encoded: nonceStr),
              nonce.count >= 16,
              let challengerDid = normalizedMetadataValue(message["did"]) else {
            return
        }
        let localDid = DeckUserDefaults.lanSharingDeviceIdentifier
        guard let signature = try? LANProtocolV3.signIdentityChallenge(
            privateKey: localIdentityPrivateKey,
            challengerDeviceId: challengerDid,
            responderDeviceId: localDid,
            challengeNonce: nonce
        ) else {
            return
        }
        let response: [String: String] = [
            "type": "id_response_v3",
            "did": localDid,
            "pk": localIdentityPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            "sig": signature.base64EncodedString()
        ]
        sendControlMessage(response, to: peerID)
    }

    func handleIdentityResponseV3(_ message: [String: String], from peerID: MCPeerID) {
        guard let pending = pendingIdentityChallenges.removeValue(forKey: peerID),
              let responderDid = normalizedMetadataValue(message["did"]),
              let pkStr = message["pk"],
              let publicKey = Data(base64Encoded: pkStr),
              publicKey.count == 32,
              let sigStr = message["sig"],
              let signature = Data(base64Encoded: sigStr) else {
            return
        }

        if let expected = pending.expectedPublicKey,
           !LANProtocolV3.constantTimeEquals(expected, publicKey) {
            log.warn("Multipeer v3: peer \(peerID.displayName) failed pinned identity verification")
            return
        }

        // Never overwrite an already-remembered deviceId with a conflicting Ed25519 key (N03).
        if let remembered = rememberedPeer(forDeviceId: responderDid),
           !LANProtocolV3.constantTimeEquals(remembered.identityPublicKey, publicKey) {
            log.warn("Multipeer v3: peer \(peerID.displayName) presented conflicting Ed25519 key for remembered device \(responderDid)")
            return
        }

        guard LANProtocolV3.verifyIdentityChallenge(
            signature: signature,
            publicKeyRaw: publicKey,
            challengerDeviceId: DeckUserDefaults.lanSharingDeviceIdentifier,
            responderDeviceId: responderDid,
            challengeNonce: pending.nonce
        ) else {
            log.warn("Multipeer v3: invalid Ed25519 identity challenge response from \(peerID.displayName)")
            return
        }

        // Update metadata with verified deviceId/publicKey.
        var meta = peerMetadata[peerID] ?? PeerRuntimeMetadata(
            deviceId: responderDid,
            identityPublicKey: publicKey,
            isSecurityModeEnabled: false,
            protocolVersion: currentProtocolVersion,
            minimumSupportedProtocolVersion: minimumSupportedProtocolVersion,
            appVersion: nil
        )
        meta.deviceId = responderDid
        meta.identityPublicKey = publicKey
        peerMetadata[peerID] = meta

        verifiedIdentityPublicKeys[peerID] = publicKey
        // In Security Mode, pin new peers only after human-confirmed Commit-then-Reveal SAS pairing succeeds.
        if !DeckUserDefaults.securityModeEnabled && !meta.isSecurityModeEnabled {
            rememberTrustedPeer(peerID, verifiedPublicKey: publicKey)
        }
    }

    @discardableResult
    func sendControlMessage(_ payload: [String: String], to peerID: MCPeerID) -> Bool {
        guard let session = session,
              let data = try? JSONEncoder().encode(payload) else {
            return false
        }
        do {
            try session.send(data, toPeers: [peerID], with: .reliable)
            return true
        } catch {
            return false
        }
    }

    func cancelVerification() {
        resetVerificationState(result: false)
    }

    private func resetVerificationState(result: Bool) {
        verificationTimeoutTask?.cancel()
        verificationTimeoutTask = nil
        pendingVerification = nil
        outgoingPairing = nil
        incomingPairing = nil
        activeVerificationPeerID = nil
        waitingCodePeerID = nil
        isWaitingForCode = false
        let cont = verificationContinuation
        verificationContinuation = nil
        cont?.resume(returning: result)
    }

    // MARK: - Invitation Authorization

    func acceptInvitation() {
        guard let invitation = pendingInvitation else { return }
        invitationTimeoutTask?.cancel()
        invitationTimeoutTask = nil
        guard let session = ensureSession() else {
            invitation.handler(false, nil)
            pendingInvitation = nil
            log.warn("Rejected invitation from \(invitation.peerName): session unavailable")
            return
        }
        invitation.handler(true, session)
        pendingInvitation = nil
        log.info("Accepted invitation from \(invitation.peerName)")
    }

    func rejectInvitation() {
        guard let invitation = pendingInvitation else { return }
        invitationTimeoutTask?.cancel()
        invitationTimeoutTask = nil
        invitation.handler(false, nil)
        pendingInvitation = nil
        log.info("Rejected invitation from \(invitation.peerName)")
    }

    func setupInvitationTimeout() {
        invitationTimeoutTask?.cancel()
        invitationTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(self?.invitationTimeout ?? 30) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.rejectInvitation()
            await log.warn("Invitation timed out")
        }
    }

    func setupVerificationTimeout(seconds: TimeInterval? = nil, cooldownPeerID: MCPeerID? = nil) {
        verificationTimeoutTask?.cancel()
        let timeoutSeconds = seconds ?? verificationTimeout
        verificationTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            if let cooldownPeerID {
                self?.pairingCommitCooldownUntil[cooldownPeerID] = Date().addingTimeInterval(15)
            }
            self?.cancelVerification()
            await log.warn("Multipeer v3 pairing verification timed out")
        }
    }
}
