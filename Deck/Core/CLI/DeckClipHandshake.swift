// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// How Deck and deckclip prove to each other that they know the token. The token itself is never
/// sent: each side signs both sides' nonces with it, and every later frame is signed with a key made
/// from all three. The Rust side is deckclip-core's `auth`.
nonisolated struct DeckClipHandshake {
    static let nonceSize = 32

    private let token: SymmetricKey
    private let nonces: Data

    init(token: String, clientNonce: Data, serverNonce: Data) {
        self.token = SymmetricKey(data: Data(token.utf8))
        nonces = clientNonce + serverNonce
    }

    /// What proves Deck to deckclip.
    var serverProof: Data { sign("deck server 2") }

    /// Whether `proof` was made by something that knows the token.
    func clientIsGenuine(_ proof: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data("deck client 2".utf8) + nonces, using: token)
    }

    /// The keys of the frames deckclip sends and of the ones it receives.
    func frameKeys() -> (client: DeckClipFrameKey, server: DeckClipFrameKey) {
        let session = SymmetricKey(data: sign("deck session 2"))
        func key(_ purpose: String) -> DeckClipFrameKey {
            DeckClipFrameKey(SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: Data(purpose.utf8), using: session)))
        }
        return (key("client to server"), key("server to client"))
    }

    private func sign(_ purpose: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(purpose.utf8) + nonces, using: token))
    }
}

/// Signs or checks one direction's frames. Each frame counts up, so none can be repeated, dropped or
/// swapped without the next check failing.
nonisolated struct DeckClipFrameKey {
    static let macSize = 32

    private let key: SymmetricKey
    private var count: UInt64 = 0

    init(_ key: SymmetricKey) {
        self.key = key
    }

    mutating func sign(_ body: Data) -> Data {
        defer { count += 1 }
        return Data(HMAC<SHA256>.authenticationCode(for: counter + body, using: key))
    }

    /// The body of a signed frame, or nil when its signature is wrong.
    mutating func open(_ frame: Data) -> Data? {
        defer { count += 1 }
        let body = Data(frame.dropFirst(Self.macSize))
        guard frame.count >= Self.macSize,
              HMAC<SHA256>.isValidAuthenticationCode(frame.prefix(Self.macSize), authenticating: counter + body, using: key)
        else { return nil }
        return body
    }

    private var counter: Data {
        withUnsafeBytes(of: count.bigEndian) { Data($0) }
    }
}
