// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// Spec/Vault.tla on the real code: devices that start at the same time, with a keychain that
/// is late.
struct VaultTests {
    private actor Cloud: KeyClaim {
        private var winner: VaultKey.ID?
        func current() async throws -> VaultKey.ID? {
            await Task.yield()
            return winner
        }
        func create(_ id: VaultKey.ID) async throws -> VaultKey.ID {
            await Task.yield()
            if winner == nil { winner = id }
            return winner ?? id
        }
    }

    private final class Chain: KeyStore, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [VaultKey] = []
        func keys() throws -> [VaultKey] { lock.withLock { stored } }
        func add(_ key: VaultKey) throws { lock.withLock { if !stored.contains(key) { stored.append(key) } } }
    }

    @Test func devicesThatStartTogetherUseOneKey() async throws {
        for _ in 0..<200 {
            let cloud = Cloud()
            let chains = (0..<4).map { _ in Chain() }
            let first = try await withThrowingTaskGroup(of: VaultOpener.Outcome.self) { group in
                for chain in chains { group.addTask { try await VaultOpener(store: chain, claim: cloud).open() } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            #expect(first.count { if case .open = $0 { true } else { false } } == 1)

            let all = try chains.flatMap { try $0.keys() }
            for chain in chains { for key in all { try chain.add(key) } }
            var ids: Set<VaultKey.ID> = []
            for chain in chains {
                guard case .open(let key) = try await VaultOpener(store: chain, claim: cloud).open() else {
                    Issue.record("A device is still waiting")
                    continue
                }
                ids.insert(key.id)
            }
            #expect(ids.count == 1)
        }
    }

    @Test func aKeyThatWasNotClaimedIsUsedAgain() async throws {
        let chain = Chain()
        let left = VaultKey()
        try chain.add(left)
        #expect(try await VaultOpener(store: chain, claim: Cloud()).open() == .open(left))
    }
}
