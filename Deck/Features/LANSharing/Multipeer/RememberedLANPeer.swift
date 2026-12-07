// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct RememberedLANPeer: Codable, Hashable, Identifiable {
    let id: String
    var deviceId: String?
    var legacyDisplayName: String?
    var displayName: String
    var isSecurityModeEnabled: Bool
    var isTrusted: Bool
    var lastSeenAt: Date?
    var lastConnectedAt: Date?
    var protocolVersion: Int?
    var minimumSupportedProtocolVersion: Int?
    var appVersion: String?
    var updatedAt: Date
}
