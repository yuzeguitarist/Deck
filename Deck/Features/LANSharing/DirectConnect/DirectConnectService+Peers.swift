// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network
import CryptoKit

extension DirectConnectService {
    static func loadPersistedPortHints() -> [String: NWEndpoint.Port] {
        DeckUserDefaults.directConnectPortHints.reduce(into: [String: NWEndpoint.Port]()) { partialResult, entry in
            guard let port = UInt16(exactly: entry.value),
                  let endpointPort = NWEndpoint.Port(rawValue: port) else {
                return
            }
            partialResult[entry.key] = endpointPort
        }
    }

    private func persistPortHints() {
        let serialized = lastKnownGoodPortByIP.reduce(into: [String: Int]()) { partialResult, entry in
            partialResult[entry.key] = Int(entry.value.rawValue)
        }
        DeckUserDefaults.directConnectPortHints = serialized
    }

    func updateLastKnownPort(for ipAddress: String, port: NWEndpoint.Port) {
        lastKnownGoodPortByIP[ipAddress] = port
        persistPortHints()

        guard let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }
        if manualPeers[index].lastKnownPort != port.rawValue {
            manualPeers[index].lastKnownPort = port.rawValue
            saveManualPeers()
        }
    }

    func updatePeerProtocolMetadata(
        for ipAddress: String,
        protocolVersion: Int?,
        minimumSupportedProtocolVersion: Int?,
        appVersion: String?
    ) {
        guard let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }

        var didChange = false

        if let protocolVersion, manualPeers[index].protocolVersion != protocolVersion {
            manualPeers[index].protocolVersion = protocolVersion
            didChange = true
        }

        if let minimumSupportedProtocolVersion,
           manualPeers[index].minimumSupportedProtocolVersion != minimumSupportedProtocolVersion {
            manualPeers[index].minimumSupportedProtocolVersion = minimumSupportedProtocolVersion
            didChange = true
        }

        if let appVersion,
           !appVersion.isEmpty,
           manualPeers[index].appVersion != appVersion {
            manualPeers[index].appVersion = appVersion
            didChange = true
        }

        if didChange {
            saveManualPeers()
        }
    }

    // MARK: - Manual Peer Management

    struct ManualPeer: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        var ipAddress: String
        var displayName: String
        var psk: String  // Pre-Shared Key for authentication (secure mode only)
        var isConnected: Bool = false
        var lastSeen: Date?
        var protocolVersion: Int?
        var minimumSupportedProtocolVersion: Int?
        var appVersion: String?
        var lastKnownPort: UInt16?

        init(ipAddress: String, displayName: String = "", psk: String = "") {
            self.id = UUID()
            self.ipAddress = ipAddress
            self.displayName = displayName.isEmpty ? ipAddress : displayName
            self.psk = psk.isEmpty ? Self.generatePSK() : psk
        }

        static func generatePSK() -> String {
            // 32 random bytes (256-bit PSK), base64-encoded.
            if let data = try? LANProtocolV3.randomBytes(32) {
                return data.base64EncodedString()
            }
            let fallbackKey = SymmetricKey(size: .bits256)
            return fallbackKey.withUnsafeBytes { Data($0).base64EncodedString() }
        }

        enum CodingKeys: String, CodingKey {
            case id
            case ipAddress
            case displayName
            case psk
            case isConnected
            case lastSeen
            case protocolVersion
            case minimumSupportedProtocolVersion
            case appVersion
            case lastKnownPort
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            ipAddress = try container.decode(String.self, forKey: .ipAddress)
            displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ipAddress
            psk = try container.decodeIfPresent(String.self, forKey: .psk) ?? ""
            isConnected = try container.decodeIfPresent(Bool.self, forKey: .isConnected) ?? false
            lastSeen = try container.decodeIfPresent(Date.self, forKey: .lastSeen)
            protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
            minimumSupportedProtocolVersion = try container.decodeIfPresent(Int.self, forKey: .minimumSupportedProtocolVersion)
            appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
            lastKnownPort = try container.decodeIfPresent(UInt16.self, forKey: .lastKnownPort)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(ipAddress, forKey: .ipAddress)
            try container.encode(displayName, forKey: .displayName)
            try container.encode(isConnected, forKey: .isConnected)
            try container.encodeIfPresent(lastSeen, forKey: .lastSeen)
            try container.encodeIfPresent(protocolVersion, forKey: .protocolVersion)
            try container.encodeIfPresent(minimumSupportedProtocolVersion, forKey: .minimumSupportedProtocolVersion)
            try container.encodeIfPresent(appVersion, forKey: .appVersion)
            try container.encodeIfPresent(lastKnownPort, forKey: .lastKnownPort)
        }
    }

    private struct PSKKeychain {
        private static let service = "com.deck.directconnect.psk"

        enum LoadResult {
            case found(String)
            case notFound
            case error(OSStatus)
        }

        static func loadPSK(for peerId: UUID) -> LoadResult {
            var query = baseQuery(for: peerId)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound {
                return .notFound
            }
            guard status == errSecSuccess,
                  let data = result as? Data,
                  let value = String(data: data, encoding: .utf8) else {
                return .error(status)
            }
            return .found(value)
        }

        static func savePSK(_ psk: String, for peerId: UUID) -> Bool {
            guard let data = psk.data(using: .utf8) else { return false }
            let query = baseQuery(for: peerId)
            let updateAttributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
            if updateStatus == errSecSuccess {
                return true
            }
            if updateStatus != errSecItemNotFound {
                log.error("DirectConnect: Failed to update PSK in Keychain: \(updateStatus)")
                return false
            }

            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            if addStatus != errSecSuccess {
                log.error("DirectConnect: Failed to save PSK to Keychain: \(addStatus)")
                return false
            }
            return true
        }

        static func deletePSK(for peerId: UUID) {
            let query = baseQuery(for: peerId)
            SecItemDelete(query as CFDictionary)
        }

        private static func baseQuery(for peerId: UUID) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: peerId.uuidString
            ]
        }
    }

    // MARK: - Manual Peer Operations

    @discardableResult
    func addManualPeer(ipAddress: String, displayName: String = "") -> Bool {
        let normalizedIP = normalizedIPv4Address(ipAddress)

        guard isValidIPAddress(normalizedIP) else {
            log.warn("DirectConnect: Invalid IP address: \(ipAddress)")
            return false
        }

        guard !manualPeers.contains(where: { normalizedIPv4Address($0.ipAddress) == normalizedIP }) else {
            log.debug("DirectConnect: Peer already exists: \(normalizedIP)")
            return false
        }

        let peer = ManualPeer(ipAddress: normalizedIP, displayName: displayName)
        // Persist PSK to Keychain before adding peer so Keychain failure never silently leaves an unpersisted PSK (N20).
        guard PSKKeychain.savePSK(peer.psk, for: peer.id) else {
            log.error("DirectConnect: Aborted adding manual peer \(normalizedIP) because saving PSK to Keychain failed")
            return false
        }
        manualPeers.append(peer)
        saveManualPeers()

        if isListening {
            connectToPeer(peer)
        }

        log.info("DirectConnect: Added manual peer: \(normalizedIP) with PSK")
        return true
    }

    func removeManualPeer(_ peer: ManualPeer) {
        if let connection = connections[peer.ipAddress] {
            connection.cancel()
            connections.removeValue(forKey: peer.ipAddress)
        }
        bufferStore.clear(for: peer.ipAddress)
        streamStore.clear(ipAddress: peer.ipAddress)
        activeConnectionRegistry.remove(for: peer.ipAddress)
        connectionIdentifiers.removeValue(forKey: peer.ipAddress)
        connectionOutboundStartedAt.removeValue(forKey: peer.ipAddress)
        connectionRoles.removeValue(forKey: peer.ipAddress)
        outboundConnectEpoch.removeValue(forKey: peer.ipAddress)
        authenticatedConnections.remove(peer.ipAddress)
        sessionKeysByIP.removeValue(forKey: peer.ipAddress)
        pendingServerHandshakes.removeValue(forKey: peer.ipAddress)
        pendingClientHandshakes.removeValue(forKey: peer.ipAddress)

        manualPeers.removeAll { $0.id == peer.id }
        lastKnownGoodPortByIP.removeValue(forKey: peer.ipAddress)
        PSKKeychain.deletePSK(for: peer.id)
        saveManualPeers()
        log.info("DirectConnect: Removed manual peer: \(peer.ipAddress)")
    }

    func reconnectPeer(_ peer: ManualPeer) {
        markAsDisconnected(peer.ipAddress)

        if let connection = connections[peer.ipAddress] {
            connection.cancel()
            connections.removeValue(forKey: peer.ipAddress)
        }
        bufferStore.clear(for: peer.ipAddress)
        streamStore.clear(ipAddress: peer.ipAddress)
        activeConnectionRegistry.remove(for: peer.ipAddress)
        connectionIdentifiers.removeValue(forKey: peer.ipAddress)
        connectionOutboundStartedAt.removeValue(forKey: peer.ipAddress)
        connectionRoles.removeValue(forKey: peer.ipAddress)
        authenticatedConnections.remove(peer.ipAddress)
        sessionKeysByIP.removeValue(forKey: peer.ipAddress)
        pendingServerHandshakes.removeValue(forKey: peer.ipAddress)
        pendingClientHandshakes.removeValue(forKey: peer.ipAddress)

        connectToPeer(peer)
    }

    /// Returns the PSK for an IP (shown to the user for pairing).
    func getPSK(for ipAddress: String) -> String? {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }) else {
            return nil
        }
        if !peer.psk.isEmpty {
            return peer.psk
        }
        if case .found(let stored) = PSKKeychain.loadPSK(for: peer.id) {
            return stored
        }
        return nil
    }

    /// Updates the PSK (the user enters the peer's PSK manually).
    @discardableResult
    func updatePSK(for ipAddress: String, psk: String) -> Bool {
        guard let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) else { return false }

        let trimmed = psk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = Data(base64Encoded: trimmed), [16, 24, 32].contains(decoded.count) else {
            log.error("DirectConnect: Rejected invalid PSK for \(ipAddress) (expected base64-encoded 16/24/32 bytes)")
            return false
        }

        // Write Keychain first; do not mutate in-memory state if Keychain write fails (N20).
        guard PSKKeychain.savePSK(trimmed, for: manualPeers[index].id) else {
            log.error("DirectConnect: Aborted updating PSK for \(ipAddress) because saving to Keychain failed")
            return false
        }

        manualPeers[index].psk = trimmed
        saveManualPeers()
        reconnectPeer(manualPeers[index])
        return true
    }

    // MARK: - Persistence

    func loadManualPeers() {
        guard let data = UserDefaults.standard.data(forKey: "directConnectManualPeers") else {
            manualPeers = []
            refreshConnectedManualPeersMenuCache()
            return
        }

        do {
            let peers = try JSONDecoder().decode([ManualPeer].self, from: data)
            var didMigrate = false
            var hydratedPeers = peers.map { peer in
                var p = peer
                p.ipAddress = normalizedIPv4Address(p.ipAddress)
                p.isConnected = false

                switch PSKKeychain.loadPSK(for: p.id) {
                case .found(let stored):
                    p.psk = stored
                case .notFound:
                    if !p.psk.isEmpty {
                        if PSKKeychain.savePSK(p.psk, for: p.id) {
                            didMigrate = true
                        }
                    } else {
                        let generated = ManualPeer.generatePSK()
                        p.psk = generated
                        if PSKKeychain.savePSK(generated, for: p.id) {
                            didMigrate = true
                        }
                    }
                case .error(let status):
                    // Preserve any existing Keychain PSK on transient Keychain errors (e.g. locked Keychain).
                    log.error("DirectConnect: Keychain lookup failed for peer \(p.ipAddress) (status=\(status)); preserving existing Keychain entry")
                    p.psk = ""
                }

                if p.lastKnownPort == nil,
                   let persistedPort = lastKnownGoodPortByIP[p.ipAddress]?.rawValue {
                    p.lastKnownPort = persistedPort
                    didMigrate = true
                }

                return p
            }

            let deduplication = deduplicateManualPeers(hydratedPeers)
            hydratedPeers = deduplication.peers
            if !deduplication.removedPeerIds.isEmpty || hydratedPeers.count != peers.count {
                didMigrate = true
                for peerId in deduplication.removedPeerIds {
                    PSKKeychain.deletePSK(for: peerId)
                }
                log.warn("DirectConnect: Removed \(deduplication.removedPeerIds.count) duplicate manual peer credential(s)")
            }

            let previousHintCount = lastKnownGoodPortByIP.count
            let validIPAddresses = Set(hydratedPeers.map(\.ipAddress))
            lastKnownGoodPortByIP = lastKnownGoodPortByIP.filter { validIPAddresses.contains($0.key) }
            if lastKnownGoodPortByIP.count != previousHintCount {
                didMigrate = true
            }

            for peer in hydratedPeers {
                if let storedPort = peer.lastKnownPort,
                   let endpointPort = NWEndpoint.Port(rawValue: storedPort) {
                    lastKnownGoodPortByIP[peer.ipAddress] = endpointPort
                }
            }

            manualPeers = hydratedPeers
            refreshConnectedManualPeersMenuCache()

            if didMigrate {
                saveManualPeers()
                persistPortHints()
            }
        } catch {
            log.error("DirectConnect: Failed to decode saved peers; clearing corrupted data. Error: \(error)")
            UserDefaults.standard.removeObject(forKey: "directConnectManualPeers")
            manualPeers = []
            refreshConnectedManualPeersMenuCache()
        }
    }

    func saveManualPeers() {
        refreshConnectedManualPeersMenuCache()
        // Save all manually added peers (PSK excluded)
        if let data = try? JSONEncoder().encode(manualPeers) {
            UserDefaults.standard.set(data, forKey: "directConnectManualPeers")
        }
        persistPortHints()
    }

    func connectedManualPeersMenuSnapshot() -> [ManualPeer] {
        menuSnapshotLock.lock()
        defer { menuSnapshotLock.unlock() }
        return connectedManualPeersMenuCache
    }

    private func refreshConnectedManualPeersMenuCache() {
        let connected = manualPeers.filter(\.isConnected)
        menuSnapshotLock.lock()
        connectedManualPeersMenuCache = connected
        menuSnapshotLock.unlock()
    }


    private func normalizedIPv4Address(_ ipAddress: String) -> String {
        ipAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func deduplicateManualPeers(_ peers: [ManualPeer]) -> (peers: [ManualPeer], removedPeerIds: [UUID]) {
        var grouped: [String: [ManualPeer]] = [:]
        for peer in peers {
            let key = normalizedIPv4Address(peer.ipAddress)
            guard !key.isEmpty else { continue }
            grouped[key, default: []].append(peer)
        }

        var result: [ManualPeer] = []
        var removedPeerIds: [UUID] = []

        for ipAddress in grouped.keys.sorted() {
            guard let group = grouped[ipAddress], !group.isEmpty else { continue }
            var sorted = group.sorted { lhs, rhs in
                let lhsSeen = lhs.lastSeen ?? .distantPast
                let rhsSeen = rhs.lastSeen ?? .distantPast
                if lhsSeen != rhsSeen { return lhsSeen > rhsSeen }
                if (lhs.lastKnownPort != nil) != (rhs.lastKnownPort != nil) {
                    return lhs.lastKnownPort != nil
                }
                return lhs.displayName < rhs.displayName
            }

            var keep = sorted.removeFirst()
            keep.ipAddress = ipAddress
            keep.isConnected = false

            for duplicate in sorted {
                removedPeerIds.append(duplicate.id)

                if keep.displayName == keep.ipAddress,
                   !duplicate.displayName.isEmpty,
                   duplicate.displayName != duplicate.ipAddress {
                    keep.displayName = duplicate.displayName
                }
                if keep.lastSeen == nil || (duplicate.lastSeen ?? .distantPast) > (keep.lastSeen ?? .distantPast) {
                    keep.lastSeen = duplicate.lastSeen
                }
                if keep.protocolVersion == nil {
                    keep.protocolVersion = duplicate.protocolVersion
                }
                if keep.minimumSupportedProtocolVersion == nil {
                    keep.minimumSupportedProtocolVersion = duplicate.minimumSupportedProtocolVersion
                }
                if keep.appVersion == nil {
                    keep.appVersion = duplicate.appVersion
                }
                if keep.lastKnownPort == nil {
                    keep.lastKnownPort = duplicate.lastKnownPort
                }
                if keep.psk.isEmpty, !duplicate.psk.isEmpty {
                    keep.psk = duplicate.psk
                }
            }

            result.append(keep)
        }

        result.sort { lhs, rhs in
            let lhsSeen = lhs.lastSeen ?? .distantPast
            let rhsSeen = rhs.lastSeen ?? .distantPast
            if lhsSeen != rhsSeen { return lhsSeen > rhsSeen }
            return lhs.ipAddress < rhs.ipAddress
        }

        return (result, removedPeerIds)
    }

    // MARK: - Helpers

    private func isValidIPAddress(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part), num >= 0, num <= 255 else { return false }
            return true
        }
    }
}
