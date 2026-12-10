// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// Protects the frames of one connection after `NearbyHandshake`.
///
/// Each direction has a chain of keys. A frame takes the next key and the one before is dropped, so
/// somebody who gets into a device cannot open what it received earlier on the same connection. A
/// frame that is repeated, left out, turned around or from another connection does not open.
struct NearbySession: Sendable {
    /// Stands for everything that was said at the beginning of this connection, and so for the
    /// connection itself.
    let transcript: Data
    /// What a frame is longer than its content.
    var overhead: Int { suite.cipher.overhead }
    private let suite: Suite
    private var sending: Chain
    private var receiving: Chain

    /// - Parameter root: The secret of this connection.
    init(_ suite: Suite, root: SymmetricKey, transcript: Data, isCaller: Bool) {
        func chain(_ side: String) -> Chain { Chain(key: suite.derivation.expand(root, suite.label(side) + transcript, count: 32)) }
        self.suite = suite
        self.transcript = transcript
        (sending, receiving) = isCaller ? (chain("caller"), chain("host")) : (chain("host"), chain("caller"))
    }

    mutating func seal(_ plain: Data) throws -> Data {
        let frame = try suite.cipher.seal(plain, sending.message(suite), nonce: Chain.nonce(suite, sending.count), authenticating: Data())
        sending.advance(suite)
        return frame
    }

    mutating func open(_ frame: Data) throws -> Data {
        let plain = try open(frame, number: receiving.count)
        receiving.advance(suite)
        return plain
    }

    /// Tries the key that is in memory now.
    func open(_ frame: Data, number: UInt64) throws -> Data {
        try suite.cipher.open(frame, receiving.message(suite), nonce: Chain.nonce(suite, number), authenticating: Data())
    }

    private struct Chain {
        private var key: SymmetricKey
        private(set) var count: UInt64 = 0

        init(key: SymmetricKey) { self.key = key }

        func message(_ suite: Suite) -> SymmetricKey { suite.derivation.expand(key, suite.label("message"), count: 32) }

        /// Every key is for one frame. The number of the frame is in the nonce as well.
        static func nonce(_ suite: Suite, _ number: UInt64) -> Data {
            Data(count: suite.cipher.nonceLength - 8) + withUnsafeBytes(of: number.bigEndian) { Data($0) }
        }

        mutating func advance(_ suite: Suite) {
            key = suite.derivation.expand(key, suite.label("next message"), count: 32)
            count += 1
        }
    }
}
