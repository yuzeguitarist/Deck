// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
@preconcurrency import MultipeerConnectivity
import Security

extension MultipeerService {
    private nonisolated static let identityKeychainService = "com.deck.lanshare.identity"
    private nonisolated static let identityKeychainAccount = "ed25519_identity_v3"

    nonisolated enum IdentityKeyLoadResult: Sendable {
        case loaded(Curve25519.Signing.PrivateKey)
        case temporarilyUnavailable
        case failed
    }

    nonisolated static func loadOrCreateIdentityKey() -> IdentityKeyLoadResult {
        #if DEBUG
        if MemOptIsolation.isActive {
            do {
                if let raw = try IsolatedKeychain.read(identityKeychainAccount) {
                    return .loaded(try Curve25519.Signing.PrivateKey(rawRepresentation: raw))
                }
                let generated = Curve25519.Signing.PrivateKey()
                IsolatedKeychain[identityKeychainAccount] = generated.rawRepresentation
                return .loaded(generated)
            } catch is IsolatedKeychain.Locked {
                return .temporarilyUnavailable
            } catch {
                return .failed
            }
        }
        #endif

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: identityKeychainService,
            kSecAttrAccount as String: identityKeychainAccount,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let copyStatus = SecItemCopyMatching(query as CFDictionary, &result)
        if copyStatus == errSecSuccess {
            guard let raw = result as? Data,
                  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
                return identityKeyLoadFailure(errSecDecode)
            }
            return .loaded(key)
        }

        // Only write a newly generated identity key when Keychain explicitly reports errSecItemNotFound
        // so transient Keychain errors (e.g. locked Keychain) never clobber an existing identity.
        guard copyStatus == errSecItemNotFound else {
            return identityKeyLoadFailure(copyStatus)
        }

        let generated = Curve25519.Signing.PrivateKey()
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: identityKeychainService,
            kSecAttrAccount as String: identityKeychainAccount,
            kSecValueData as String: generated.rawRepresentation,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess { return .loaded(generated) }
        if status == errSecDuplicateItem {
            var existingResult: AnyObject?
            let existingStatus = SecItemCopyMatching(query as CFDictionary, &existingResult)
            guard existingStatus == errSecSuccess else { return identityKeyLoadFailure(existingStatus) }
            guard let raw = existingResult as? Data,
                  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
                return identityKeyLoadFailure(errSecDecode)
            }
            return .loaded(key)
        }
        return identityKeyLoadFailure(status)
    }

    private nonisolated static func identityKeyLoadFailure(_ status: OSStatus) -> IdentityKeyLoadResult {
        if status == errSecInteractionNotAllowed || status == errSecNotAvailable {
            return .temporarilyUnavailable
        }
        log.error("LAN sharing: Cannot load persistent Ed25519 identity (status=\(status)); discovery was not started")
        return .failed
    }

    func normalizedMetadataValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func parseProtocolNumber(_ value: String?) -> Int? {
        guard let normalized = normalizedMetadataValue(value),
              let number = Int(normalized),
              number > 0 else {
            return nil
        }
        return number
    }

    func parsePeerMetadata(from values: [String: String]?) -> PeerRuntimeMetadata? {
        guard let values else { return nil }

        let rawSecurityMode = (values["sm"] ?? values["securityMode"] ?? "").lowercased()
        let securityModeEnabled = rawSecurityMode == "1" || rawSecurityMode == "true"
        let publicKey: Data? = {
            guard let encoded = normalizedMetadataValue(values["pk"]),
                  let data = Data(base64Encoded: encoded),
                  data.count == 32 else {
                return nil
            }
            return data
        }()

        return PeerRuntimeMetadata(
            deviceId: normalizedMetadataValue(values["did"] ?? values["deviceId"]),
            identityPublicKey: publicKey,
            isSecurityModeEnabled: securityModeEnabled,
            protocolVersion: parseProtocolNumber(values["pv"] ?? values["protocolVersion"]),
            minimumSupportedProtocolVersion: parseProtocolNumber(values["mpv"] ?? values["minimumSupportedProtocolVersion"]),
            appVersion: normalizedMetadataValue(values["av"] ?? values["appVersion"])
        )
    }

    func parseRawContextDictionary(from context: Data?) -> [String: String]? {
        guard let context else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: context)
    }

    func mergedMetadata(_ current: PeerRuntimeMetadata?, with incoming: PeerRuntimeMetadata?) -> PeerRuntimeMetadata? {
        guard let incoming else { return current }
        guard let current else { return incoming }

        return PeerRuntimeMetadata(
            deviceId: normalizedMetadataValue(incoming.deviceId) ?? normalizedMetadataValue(current.deviceId),
            identityPublicKey: incoming.identityPublicKey ?? current.identityPublicKey,
            isSecurityModeEnabled: incoming.isSecurityModeEnabled || current.isSecurityModeEnabled,
            protocolVersion: incoming.protocolVersion ?? current.protocolVersion,
            minimumSupportedProtocolVersion: incoming.minimumSupportedProtocolVersion ?? current.minimumSupportedProtocolVersion,
            appVersion: incoming.appVersion ?? current.appVersion
        )
    }

    func makeDiscoveryInfo(publicKey: Data) -> [String: String] {
        [
            "sm": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "did": DeckUserDefaults.lanSharingDeviceIdentifier,
            "pk": publicKey.base64EncodedString(),
            "pv": "\(currentProtocolVersion)",
            "mpv": "\(minimumSupportedProtocolVersion)",
            "av": currentAppVersionString()
        ]
    }

    /// Builds a v3 invitation context. When the target peer's deviceId is known, attaches a fresh
    /// Ed25519 signature over `(senderDeviceId, targetDeviceId, timestamp, inviteNonce)` so a
    /// remembered peer can cryptographically authenticate auto-accept without trusting Bonjour names (N03).
    func makeInvitationContext(for targetPeerID: MCPeerID?) -> Data? {
        guard let localIdentityPrivateKey else { return nil }
        let localDeviceId = DeckUserDefaults.lanSharingDeviceIdentifier
        var payload: [String: String] = [
            "sm": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "did": localDeviceId,
            "pk": localIdentityPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            "pv": "\(currentProtocolVersion)",
            "mpv": "\(minimumSupportedProtocolVersion)",
            "av": currentAppVersionString()
        ]

        if let targetPeerID,
           let targetDeviceId = normalizedMetadataValue(peerMetadata[targetPeerID]?.deviceId),
           let inviteNonce = try? LANProtocolV3.randomBytes(16) {
            let ts = Int64(Date().timeIntervalSince1970)
            if let signature = try? LANProtocolV3.signInvite(
                privateKey: localIdentityPrivateKey,
                senderDeviceId: localDeviceId,
                targetDeviceId: targetDeviceId,
                timestamp: ts,
                inviteNonce: inviteNonce
            ) {
                payload["ts"] = "\(ts)"
                payload["nonce"] = inviteNonce.base64EncodedString()
                payload["sig"] = signature.base64EncodedString()
            }
        }

        return try? JSONEncoder().encode(payload)
    }

    func compatibility(for metadata: PeerRuntimeMetadata?) -> PeerCompatibility {
        let remoteVersion = metadata?.protocolVersion ?? 0
        let remoteMin = metadata?.minimumSupportedProtocolVersion ?? remoteVersion
        let isCompatible = LANProtocolV3.isProtocolCompatible(
            remoteVersion: metadata?.protocolVersion,
            remoteMinimum: metadata?.minimumSupportedProtocolVersion,
            localVersion: currentProtocolVersion,
            localMinimum: minimumSupportedProtocolVersion
        )
        return PeerCompatibility(
            remoteProtocolVersion: remoteVersion,
            remoteMinimumSupportedProtocolVersion: remoteMin,
            isCompatible: isCompatible
        )
    }

    func rememberedPeer(forDeviceId deviceId: String?) -> RememberedLANPeer? {
        guard let deviceId = normalizedMetadataValue(deviceId) else { return nil }
        return rememberedPeers.first { $0.deviceId == deviceId || $0.id == deviceId }
    }

    /// Cryptographically verifies whether an inbound invitation comes from a pinned remembered v3 peer (N03 / D05).
    /// Returns the verified pinned Ed25519 public key on success, or nil if manual confirmation is required.
    func verifyRememberedInvitation(
        rawContext: [String: String]?,
        metadata: PeerRuntimeMetadata?
    ) -> Data? {
        guard compatibility(for: metadata).isCompatible,
              let senderDeviceId = normalizedMetadataValue(metadata?.deviceId),
              let advertisedKey = metadata?.identityPublicKey,
              let remembered = rememberedPeer(forDeviceId: senderDeviceId),
              remembered.isTrusted,
              LANProtocolV3.constantTimeEquals(remembered.identityPublicKey, advertisedKey),
              let rawContext,
              let tsString = rawContext["ts"],
              let timestamp = Int64(tsString),
              let nonceBase64 = rawContext["nonce"],
              let inviteNonce = Data(base64Encoded: nonceBase64),
              let sigBase64 = rawContext["sig"],
              let signature = Data(base64Encoded: sigBase64) else {
            return nil
        }

        pruneExpiredInviteNonces()
        guard seenInviteNonces[inviteNonce] == nil else {
            log.warn("LAN sharing: rejected replayed invitation nonce from device \(senderDeviceId)")
            return nil
        }

        let localDeviceId = DeckUserDefaults.lanSharingDeviceIdentifier
        guard LANProtocolV3.verifyInvite(
            signature: signature,
            publicKeyRaw: remembered.identityPublicKey,
            senderDeviceId: senderDeviceId,
            targetDeviceId: localDeviceId,
            timestamp: timestamp,
            inviteNonce: inviteNonce
        ) else {
            log.warn("LAN sharing: invalid Ed25519 invite signature for claimed device \(senderDeviceId)")
            return nil
        }

        seenInviteNonces[inviteNonce] = Date()
        return remembered.identityPublicKey
    }

    private func pruneExpiredInviteNonces() {
        let cutoff = Date().addingTimeInterval(-(LANProtocolV3.inviteTimestampWindowSeconds * 2))
        seenInviteNonces = seenInviteNonces.filter { $0.value >= cutoff }
    }

    func loadRememberedPeers() {
        // Legacy 1.4.7 records lack pinned Ed25519 identity keys and fail decoding cleanly -> fresh v3 list.
        let saved = DeckUserDefaults.lanSharingRememberedPeers.filter {
            $0.identityPublicKey.count == 32 && $0.protocolVersion >= minimumSupportedProtocolVersion
        }
        var seenIds = Set<String>()
        var deduplicated: [RememberedLANPeer] = []
        for peer in saved.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            if seenIds.insert(peer.deviceId).inserted {
                deduplicated.append(peer)
            }
        }
        rememberedPeers = deduplicated
        if deduplicated != DeckUserDefaults.lanSharingRememberedPeers {
            DeckUserDefaults.lanSharingRememberedPeers = deduplicated
        }
    }

    private func persistRememberedPeers() {
        rememberedPeers.sort { $0.updatedAt > $1.updatedAt }
        DeckUserDefaults.lanSharingRememberedPeers = rememberedPeers
    }

    /// Pins a peer's cryptographically verified Ed25519 identity public key (N03).
    func rememberTrustedPeer(_ peerID: MCPeerID, verifiedPublicKey: Data) {
        guard verifiedPublicKey.count == 32 else { return }
        let metadata = peerMetadata[peerID]
        guard let deviceId = normalizedMetadataValue(metadata?.deviceId) else { return }

        let now = Date()
        let resolvedSecurityMode = metadata?.isSecurityModeEnabled
            ?? connectedPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? discoveredPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? false

        let record = RememberedLANPeer(
            id: deviceId,
            deviceId: deviceId,
            identityPublicKey: verifiedPublicKey,
            displayName: peerID.displayName,
            isSecurityModeEnabled: resolvedSecurityMode,
            isTrusted: true,
            lastSeenAt: now,
            lastConnectedAt: now,
            protocolVersion: metadata?.protocolVersion ?? currentProtocolVersion,
            minimumSupportedProtocolVersion: metadata?.minimumSupportedProtocolVersion ?? minimumSupportedProtocolVersion,
            appVersion: metadata?.appVersion,
            updatedAt: now
        )

        if let existingIndex = rememberedPeers.firstIndex(where: { $0.deviceId == deviceId }) {
            // Never silently overwrite a previously pinned Ed25519 key for the same deviceId (N03).
            guard LANProtocolV3.constantTimeEquals(rememberedPeers[existingIndex].identityPublicKey, verifiedPublicKey) else {
                log.warn("LAN sharing: refusing to overwrite pinned Ed25519 key for device \(deviceId)")
                return
            }
            rememberedPeers[existingIndex] = record
        } else {
            rememberedPeers.append(record)
        }
        persistRememberedPeers()
    }

    func shouldAutoReconnect(to peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Bool {
        guard compatibility(for: metadata).isCompatible,
              let advertisedKey = metadata?.identityPublicKey,
              let remembered = rememberedPeer(forDeviceId: metadata?.deviceId),
              remembered.isTrusted else {
            return false
        }
        return LANProtocolV3.constantTimeEquals(remembered.identityPublicKey, advertisedKey)
    }

    func shouldInitiateAutoConnection(to peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Bool {
        guard let remoteDeviceId = normalizedMetadataValue(metadata?.deviceId) else { return false }
        return DeckUserDefaults.lanSharingDeviceIdentifier < remoteDeviceId
    }

    func forgetRememberedPeer(_ peer: RememberedLANPeer) {
        rememberedPeers.removeAll { $0.deviceId == peer.deviceId || $0.id == peer.id }
        persistRememberedPeers()
    }
}
