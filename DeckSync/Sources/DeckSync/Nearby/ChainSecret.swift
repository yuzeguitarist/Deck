// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// A secret that two devices keep for their next connection. Each connection takes one, and both
/// devices go on to the next. Nobody can go back.
struct ChainSecret: Codable, Hashable, Sendable {
    /// What it was made with. It is not used with anything else.
    let suite: SuiteID
    let generation: Int
    private let bytes: Data

    private static let length = 48
    static let markLength = 16
    /// The highest generation that is taken from another device or from the store. Counting on from it cannot overflow.
    static let lastGeneration = 1 << 32

    private init(_ key: SymmetricKey, suite: Suite, generation: Int) {
        self.suite = suite.id
        self.generation = generation
        bytes = key.withUnsafeBytes { Data($0) }
    }

    /// The first one, from the whole agreement. It is newer than all that the two devices had.
    init(root: SymmetricKey, transcript: Data, suite: Suite, generation: Int) {
        self.init(suite.derivation.expand(root, suite.label("chain") + transcript, count: Self.length), suite: suite, generation: generation)
    }

    private var key: SymmetricKey { SymmetricKey(data: bytes) }

    func next(_ suite: Suite) -> ChainSecret {
        ChainSecret(suite.derivation.expand(key, suite.label("next connection"), count: Self.length), suite: suite, generation: generation + 1)
    }

    /// With fresh secrets that two devices have agreed on over a connection.
    func mixed(with fresh: [SymmetricKey], transcript: Data, _ suite: Suite) -> ChainSecret {
        ChainSecret(root: NearbyHandshake.combined(fresh, salt: key, suite), transcript: transcript, suite: suite, generation: generation + 1)
    }

    /// The secret of a connection.
    ///
    /// - Parameter shared: The secret that all devices of the person share.
    func root(_ suite: Suite, shared: VaultKey) -> SymmetricKey {
        suite.derivation.extract(suite.derivation.expand(key, suite.label("connection"), count: 48), salt: shared.derive("session", with: suite))
    }

    /// Shows to the other device which secret is meant, and to nobody else anything. It is another one
    /// for every connection.
    func tag(for random: Data, _ suite: Suite) -> Data {
        Data(suite.derivation.code(for: random, with: suite.derivation.expand(key, suite.label("tag"), count: 32)).prefix(NearbyHandshake.tagLength))
    }

    /// Names the secret inside a connection.
    func mark(_ suite: Suite) -> Data {
        suite.derivation.expand(key, suite.label("mark"), count: Self.markLength).withUnsafeBytes { Data($0) }
    }
}
