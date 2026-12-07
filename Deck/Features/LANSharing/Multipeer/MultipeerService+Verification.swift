// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import MultipeerConnectivity
import CryptoKit

extension MultipeerService {
    // MARK: - TOTP Verification Flow

    func establishSecureConnection(with peer: PeerDevice) async -> Bool {
        // As sender, we must wait for the receiver's TOTP:
        // 1. Send the connection request
        // 2. Receiver generates and shows a TOTP
        // 3. Sender enters the TOTP
        // 4. After verification, a shared key is established

        if verificationContinuation != nil || activeVerificationPeerID != nil || pendingVerification != nil || isWaitingForCode || waitingCodePeerID != nil || totpGenerator != nil {
            await log.warn("Verification already in progress, rejecting new request for \(peer.displayName)")
            return false
        }

        return await withCheckedContinuation { continuation in
            self.verificationContinuation = continuation
            self.activeVerificationPeerID = peer.id

            let request = ["type": "verify_request"]
            guard let data = try? JSONEncoder().encode(request) else {
                self.verificationContinuation = nil
                self.activeVerificationPeerID = nil
                continuation.resume(returning: false)
                return
            }

            guard let session = session else {
                self.verificationContinuation = nil
                self.activeVerificationPeerID = nil
                continuation.resume(returning: false)
                return
            }

            do {
                try session.send(data, toPeers: [peer.id], with: .reliable)
                pendingVerification = peer

                setupVerificationTimeout()

                // Show the TOTP input UI so the user can enter the code displayed on the peer
                onTOTPInputRequired?(peer)
            } catch {
                self.verificationContinuation = nil
                self.activeVerificationPeerID = nil
                continuation.resume(returning: false)
            }
        }
    }

    func submitVerificationCode(_ code: String) {
        guard let peer = pendingVerification else { return }

        let verify = ["type": "verify_code", "code": code]
        guard let verifyData = try? JSONEncoder().encode(verify) else {
            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
            return
        }

        guard let session = session else {
            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
            return
        }

        do {
            try session.send(verifyData, toPeers: [peer.id], with: .reliable)
            // The result is returned via the delegate
        } catch {
            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
        }
    }

    func cancelVerification() {
        verificationTimeoutTask?.cancel()
        verificationTimeoutTask = nil
        pendingVerification = nil
        activeVerificationPeerID = nil
        waitingCodePeerID = nil
        isWaitingForCode = false
        totpGenerator = nil
        verificationContinuation?.resume(returning: false)
        verificationContinuation = nil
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

    func setupVerificationTimeout() {
        verificationTimeoutTask?.cancel()
        verificationTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(self?.verificationTimeout ?? 60) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.cancelVerification()
            await log.warn("TOTP verification timed out")
        }
    }

    // MARK: - Encryption Helpers

    nonisolated static func encryptWithSharedKey(_ data: Data, key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.seal(data, using: key)
            return sealedBox.combined
        } catch {
            return nil
        }
    }

    nonisolated static func decryptWithSharedKey(_ data: Data, key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            return nil
        }
    }
}
