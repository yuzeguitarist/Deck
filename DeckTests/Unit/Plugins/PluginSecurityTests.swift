// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("Plugin network permission policy and sandbox guarantees")
struct PluginSecurityTests {
    @Test("Exact script hash matches; modified script hash revokes authorization (D03 / CLI-04)")
    func hashModificationRevokesAuthorization() {
        let hashes = ["weather": "aaa111"]
        #expect(PluginPermissionPolicy.isPersistedHashAuthorized(pluginId: "weather", scriptHash: "AAA111", authorizedHashes: hashes))
        #expect(!PluginPermissionPolicy.isPersistedHashAuthorized(pluginId: "weather", scriptHash: "bbb222", authorizedHashes: hashes))
        #expect(PluginPermissionPolicy.isHashModified(pluginId: "weather", scriptHash: "bbb222", authorizedHashes: hashes))
        #expect(!PluginPermissionPolicy.isPersistedHashAuthorized(pluginId: "weather", scriptHash: nil, authorizedHashes: hashes))
        #expect(!PluginPermissionPolicy.isPersistedHashAuthorized(pluginId: "weather", scriptHash: "   ", authorizedHashes: hashes))
    }

    @Test("Ephemeral chat approval grants current run only for the approved hash without mutating persisted state (AI-08)")
    func ephemeralApprovalDoesNotMutatePersistedState() {
        let hashes: [String: String] = [:]
        #expect(!PluginPermissionPolicy.isNetworkAllowed(pluginId: "p1", scriptHash: "abc", authorizedHashes: hashes, ephemeralApprovedHash: nil))
        #expect(PluginPermissionPolicy.isNetworkAllowed(pluginId: "p1", scriptHash: "abc", authorizedHashes: hashes, ephemeralApprovedHash: "ABC"))
        #expect(!PluginPermissionPolicy.isNetworkAllowed(pluginId: "p1", scriptHash: "modified", authorizedHashes: hashes, ephemeralApprovedHash: "abc"))
        #expect(!PluginPermissionPolicy.isPersistedHashAuthorized(pluginId: "p1", scriptHash: "abc", authorizedHashes: hashes))
    }

    @Test("Property test: any hash mismatch across 200 random pairs never grants persistent access")
    func propertyHashMismatchAlwaysDenied() {
        for i in 0..<200 {
            let oldHash = String(format: "%064x", i)
            let newHash = String(format: "%064x", i + 1)
            let authorized = ["plugin-\(i)": oldHash]
            #expect(PluginPermissionPolicy.isPersistedHashAuthorized(pluginId: "plugin-\(i)", scriptHash: oldHash, authorizedHashes: authorized))
            #expect(!PluginPermissionPolicy.isPersistedHashAuthorized(pluginId: "plugin-\(i)", scriptHash: newHash, authorizedHashes: authorized))
        }
    }
}
