// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// The keys of the person's iCloud for nearby devices.
struct NearbyVault: Sendable {
    /// The one that counts, or that counted when this device last had one.
    var current: VaultKey?
    /// Those before it. Only devices that were known under them can still connect.
    var former: [VaultKey] = []
    /// Whether other devices get the current one from this device.
    var isHandedOn = false
    /// Who may have it.
    var grant: Vault.Grant?
    /// Another device has handed over a key. Returns whether it is the one that counts.
    var take: @Sendable (VaultOffer) async -> Bool = { _ in false }
}
