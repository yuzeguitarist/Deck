// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import MultipeerConnectivity

extension MultipeerService {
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

        let rawSecurityMode = (values["securityMode"] ?? values["sm"] ?? "").lowercased()
        let securityModeEnabled = rawSecurityMode == "1" || rawSecurityMode == "true"

        return PeerRuntimeMetadata(
            deviceId: normalizedMetadataValue(values["deviceId"] ?? values["did"]),
            isSecurityModeEnabled: securityModeEnabled,
            protocolVersion: parseProtocolNumber(values["protocolVersion"] ?? values["pv"]),
            minimumSupportedProtocolVersion: parseProtocolNumber(values["minimumSupportedProtocolVersion"] ?? values["mpv"]),
            appVersion: normalizedMetadataValue(values["appVersion"] ?? values["av"])
        )
    }

    func parsePeerMetadata(from context: Data?) -> PeerRuntimeMetadata? {
        guard let context,
              let payload = try? JSONDecoder().decode([String: String].self, from: context) else {
            return nil
        }
        return parsePeerMetadata(from: payload)
    }

    func mergedMetadata(_ current: PeerRuntimeMetadata?, with incoming: PeerRuntimeMetadata?) -> PeerRuntimeMetadata? {
        guard let incoming else { return current }
        guard let current else { return incoming }

        return PeerRuntimeMetadata(
            deviceId: normalizedMetadataValue(incoming.deviceId) ?? normalizedMetadataValue(current.deviceId),
            isSecurityModeEnabled: incoming.isSecurityModeEnabled || current.isSecurityModeEnabled,
            protocolVersion: incoming.protocolVersion ?? current.protocolVersion,
            minimumSupportedProtocolVersion: incoming.minimumSupportedProtocolVersion ?? current.minimumSupportedProtocolVersion,
            appVersion: incoming.appVersion ?? current.appVersion
        )
    }

    func makeDiscoveryInfo() -> [String: String] {
        [
            "securityMode": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "sm": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "did": DeckUserDefaults.lanSharingDeviceIdentifier,
            "pv": "\(currentProtocolVersion)",
            "mpv": "\(minimumSupportedProtocolVersion)",
            "av": currentAppVersionString()
        ]
    }

    func makeInvitationContext() -> Data? {
        let payload = [
            "securityMode": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "sm": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "did": DeckUserDefaults.lanSharingDeviceIdentifier,
            "pv": "\(currentProtocolVersion)",
            "mpv": "\(minimumSupportedProtocolVersion)",
            "av": currentAppVersionString()
        ]
        return try? JSONEncoder().encode(payload)
    }

    func compatibility(for metadata: PeerRuntimeMetadata?) -> PeerCompatibility {
        let remoteProtocolVersion = metadata?.protocolVersion ?? minimumSupportedProtocolVersion
        let remoteMinimumSupportedProtocolVersion = metadata?.minimumSupportedProtocolVersion ?? minimumSupportedProtocolVersion
        let isCompatible = remoteMinimumSupportedProtocolVersion <= currentProtocolVersion
            && remoteProtocolVersion >= minimumSupportedProtocolVersion

        return PeerCompatibility(
            remoteProtocolVersion: remoteProtocolVersion,
            remoteMinimumSupportedProtocolVersion: remoteMinimumSupportedProtocolVersion,
            isCompatible: isCompatible,
            usesLegacyFallback: metadata?.protocolVersion == nil || metadata?.deviceId == nil
        )
    }

    private func rememberedPeerIndex(for peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Int? {
        if let deviceId = normalizedMetadataValue(metadata?.deviceId),
           let exactMatch = rememberedPeers.firstIndex(where: { $0.id == deviceId || normalizedMetadataValue($0.deviceId) == deviceId }) {
            return exactMatch
        }

        let legacyDisplayName = peerID.displayName
        return rememberedPeers.firstIndex { record in
            let candidate = record.legacyDisplayName ?? record.displayName
            if normalizedMetadataValue(metadata?.deviceId) != nil {
                return normalizedMetadataValue(record.deviceId) == nil && candidate == legacyDisplayName
            }
            return candidate == legacyDisplayName
        }
    }

    private func rememberedPeer(for peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> RememberedLANPeer? {
        guard let index = rememberedPeerIndex(for: peerID, metadata: metadata) else { return nil }
        return rememberedPeers[index]
    }

    private func rememberedPeerNames(_ record: RememberedLANPeer) -> Set<String> {
        Set([record.legacyDisplayName, record.displayName]
            .compactMap { normalizedMetadataValue($0) })
    }

    private func rememberedRecordsReferToSamePeer(_ lhs: RememberedLANPeer, _ rhs: RememberedLANPeer) -> Bool {
        let lhsDeviceId = normalizedMetadataValue(lhs.deviceId) ?? (lhs.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(lhs.id))
        let rhsDeviceId = normalizedMetadataValue(rhs.deviceId) ?? (rhs.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(rhs.id))

        if let lhsDeviceId, let rhsDeviceId, lhsDeviceId == rhsDeviceId {
            return true
        }
        if let lhsDeviceId, normalizedMetadataValue(rhs.id) == lhsDeviceId {
            return true
        }
        if let rhsDeviceId, normalizedMetadataValue(lhs.id) == rhsDeviceId {
            return true
        }

        let lhsNames = rememberedPeerNames(lhs)
        let rhsNames = rememberedPeerNames(rhs)
        if !lhsNames.isDisjoint(with: rhsNames), (lhsDeviceId == nil || rhsDeviceId == nil) {
            return true
        }

        return lhs.id == rhs.id
    }

    private func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case (.some(let l), .some(let r)):
            return max(l, r)
        case (.some(let l), .none):
            return l
        case (.none, .some(let r)):
            return r
        case (.none, .none):
            return nil
        }
    }

    private func mergeRememberedPeerRecords(_ newer: RememberedLANPeer, _ older: RememberedLANPeer) -> RememberedLANPeer {
        let mergedDeviceId = normalizedMetadataValue(newer.deviceId)
            ?? (newer.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(newer.id))
            ?? normalizedMetadataValue(older.deviceId)
            ?? (older.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(older.id))
        let mergedId = mergedDeviceId ?? newer.id
        let mergedDisplayName = normalizedMetadataValue(newer.displayName) ?? normalizedMetadataValue(older.displayName) ?? newer.displayName

        return RememberedLANPeer(
            id: mergedId,
            deviceId: mergedDeviceId,
            legacyDisplayName: newer.legacyDisplayName ?? older.legacyDisplayName,
            displayName: mergedDisplayName,
            isSecurityModeEnabled: newer.isSecurityModeEnabled || older.isSecurityModeEnabled,
            isTrusted: newer.isTrusted || older.isTrusted,
            lastSeenAt: maxDate(newer.lastSeenAt, older.lastSeenAt),
            lastConnectedAt: maxDate(newer.lastConnectedAt, older.lastConnectedAt),
            protocolVersion: newer.protocolVersion ?? older.protocolVersion,
            minimumSupportedProtocolVersion: newer.minimumSupportedProtocolVersion ?? older.minimumSupportedProtocolVersion,
            appVersion: newer.appVersion ?? older.appVersion,
            updatedAt: max(newer.updatedAt, older.updatedAt)
        )
    }

    private func deduplicatedRememberedPeers(_ peers: [RememberedLANPeer]) -> [RememberedLANPeer] {
        var result: [RememberedLANPeer] = []
        let sorted = peers.sorted { $0.updatedAt > $1.updatedAt }

        for record in sorted {
            if let index = result.firstIndex(where: { rememberedRecordsReferToSamePeer($0, record) }) {
                result[index] = mergeRememberedPeerRecords(result[index], record)
            } else {
                result.append(record)
            }
        }

        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    func loadRememberedPeers() {
        let saved = DeckUserDefaults.lanSharingRememberedPeers
        let deduplicated = deduplicatedRememberedPeers(saved)
        rememberedPeers = deduplicated

        if deduplicated != saved.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            DeckUserDefaults.lanSharingRememberedPeers = deduplicated
            log.warn("LAN sharing: Normalized duplicate remembered peer records")
        }
    }

    private func persistRememberedPeers() {
        rememberedPeers = deduplicatedRememberedPeers(rememberedPeers)
        rememberedPeers.sort { $0.updatedAt > $1.updatedAt }
        DeckUserDefaults.lanSharingRememberedPeers = rememberedPeers
    }

    func rememberTrustedPeer(_ peerID: MCPeerID) {
        let metadata = peerMetadata[peerID]
        let now = Date()
        let resolvedSecurityMode = metadata?.isSecurityModeEnabled
            ?? connectedPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? discoveredPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? false

        let fallbackId = "legacy:\(peerID.displayName)"
        let targetId = normalizedMetadataValue(metadata?.deviceId) ?? fallbackId
        let existingIndex = rememberedPeerIndex(for: peerID, metadata: metadata)

        var record = existingIndex.map { rememberedPeers[$0] } ?? RememberedLANPeer(
            id: targetId,
            deviceId: normalizedMetadataValue(metadata?.deviceId),
            legacyDisplayName: peerID.displayName,
            displayName: peerID.displayName,
            isSecurityModeEnabled: resolvedSecurityMode,
            isTrusted: true,
            lastSeenAt: now,
            lastConnectedAt: now,
            protocolVersion: metadata?.protocolVersion,
            minimumSupportedProtocolVersion: metadata?.minimumSupportedProtocolVersion,
            appVersion: metadata?.appVersion,
            updatedAt: now
        )

        record = RememberedLANPeer(
            id: targetId,
            deviceId: normalizedMetadataValue(metadata?.deviceId) ?? record.deviceId,
            legacyDisplayName: record.legacyDisplayName ?? peerID.displayName,
            displayName: peerID.displayName,
            isSecurityModeEnabled: metadata?.isSecurityModeEnabled ?? resolvedSecurityMode,
            isTrusted: true,
            lastSeenAt: now,
            lastConnectedAt: now,
            protocolVersion: metadata?.protocolVersion ?? record.protocolVersion,
            minimumSupportedProtocolVersion: metadata?.minimumSupportedProtocolVersion ?? record.minimumSupportedProtocolVersion,
            appVersion: metadata?.appVersion ?? record.appVersion,
            updatedAt: now
        )

        if let existingIndex {
            rememberedPeers[existingIndex] = record
        } else {
            rememberedPeers.append(record)
        }

        persistRememberedPeers()
    }

    func shouldAutoReconnect(to peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Bool {
        guard let rememberedPeer = rememberedPeer(for: peerID, metadata: metadata),
              rememberedPeer.isTrusted else {
            return false
        }
        return compatibility(for: metadata).isCompatible
    }

    func shouldInitiateAutoConnection(to peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Bool {
        if let remoteDeviceId = normalizedMetadataValue(metadata?.deviceId) {
            return DeckUserDefaults.lanSharingDeviceIdentifier < remoteDeviceId
        }

        let localDisplayName = self.peerID?.displayName ?? DeckUserDefaults.lanSharingDeviceName
        return localDisplayName < peerID.displayName
    }

    func forgetRememberedPeer(_ peer: RememberedLANPeer) {
        rememberedPeers.removeAll { rememberedRecordsReferToSamePeer($0, peer) }
        persistRememberedPeers()
    }
}
