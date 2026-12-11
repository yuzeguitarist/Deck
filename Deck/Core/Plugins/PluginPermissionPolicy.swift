// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Pure hash-bound authorization check for script plugin network access (D03 / CLI-04 / AI-08).
///
/// Authorization applies strictly to the exact script SHA-256 that the user approved.
/// Changing the script invalidates authorization instead of silently rebinding the hash.
nonisolated enum PluginPermissionPolicy {
    static func isPersistedHashAuthorized(
        pluginId: String,
        scriptHash: String?,
        authorizedHashes: [String: String]
    ) -> Bool {
        guard let normalized = normalizedHash(scriptHash),
              let stored = normalizedHash(authorizedHashes[pluginId]) else {
            return false
        }
        return stored == normalized
    }

    static func isHashModified(
        pluginId: String,
        scriptHash: String?,
        authorizedHashes: [String: String]
    ) -> Bool {
        guard let normalized = normalizedHash(scriptHash),
              let stored = normalizedHash(authorizedHashes[pluginId]) else {
            return false
        }
        return stored != normalized
    }

    static func isNetworkAllowed(
        pluginId: String,
        scriptHash: String?,
        authorizedHashes: [String: String],
        ephemeralApprovedHash: String?
    ) -> Bool {
        guard let normalized = normalizedHash(scriptHash) else { return false }
        if let approved = normalizedHash(ephemeralApprovedHash), approved == normalized {
            return true
        }
        return isPersistedHashAuthorized(
            pluginId: pluginId,
            scriptHash: normalized,
            authorizedHashes: authorizedHashes
        )
    }

    private static func normalizedHash(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }
}
