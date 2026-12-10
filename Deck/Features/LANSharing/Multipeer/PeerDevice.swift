// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import MultipeerConnectivity

// MARK: - Models

struct PeerDevice: Identifiable, Hashable {
    let id: MCPeerID
    var displayName: String { id.displayName }
    var isSecurityModeEnabled: Bool = false
    /// Whether this peer speaks LAN Sharing Protocol v3 (Deck 1.4.8+).
    var isProtocolCompatible: Bool = true

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: PeerDevice, rhs: PeerDevice) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Pending Invitation

struct PendingInvitation {
    let peerID: MCPeerID
    let peerName: String
    let handler: (Bool, MCSession?) -> Void
    let timestamp: Date
}

struct PeerRuntimeMetadata: Sendable {
    var deviceId: String?
    var identityPublicKey: Data?
    var isSecurityModeEnabled: Bool
    var protocolVersion: Int?
    var minimumSupportedProtocolVersion: Int?
    var appVersion: String?
}

struct PeerCompatibility: Sendable {
    let remoteProtocolVersion: Int
    let remoteMinimumSupportedProtocolVersion: Int
    let isCompatible: Bool
}
