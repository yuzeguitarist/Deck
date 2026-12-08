// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Where keys are kept. All devices of a person see the same ones, sooner or later.
public protocol KeyStore: Sendable {
    func keys() throws -> [VaultKey]
    func add(_ key: VaultKey) throws
}

/// The record that says which key counts. It can be created once.
public protocol KeyClaim: Sendable {
    func current() async throws -> VaultKey.ID?
    /// Returns the key that counts afterwards, which is another one when somebody was first.
    func create(_ id: VaultKey.ID) async throws -> VaultKey.ID
}

/// Brings all devices of a person to one key. The steps are those of Spec/Vault.tla.
public struct VaultOpener: Sendable {
    public enum Outcome: Sendable, Equatable {
        case open(VaultKey)
        /// Another device made the key, and the keychain has not brought it yet.
        case waiting(VaultKey.ID)
    }

    private let store: any KeyStore
    private let claim: any KeyClaim

    public init(store: any KeyStore, claim: any KeyClaim) {
        self.store = store
        self.claim = claim
    }

    public func open() async throws -> Outcome {
        if let id = try await claim.current() { return try wait(for: id) }
        let known = try store.keys()
        let key: VaultKey
        if let left = known.min(by: { $0.id < $1.id }) {
            // Left over from a run that ended before the claim.
            key = left
        } else {
            key = VaultKey()
            try store.add(key)
        }
        return try wait(for: try await claim.create(key.id))
    }

    private func wait(for id: VaultKey.ID) throws -> Outcome {
        try store.keys().first { $0.id == id }.map(Outcome.open) ?? .waiting(id)
    }
}
