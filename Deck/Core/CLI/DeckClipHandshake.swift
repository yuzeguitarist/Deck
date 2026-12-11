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
        var hmac = HMAC<SHA256>(key: token)
        "deck client 2".utf8.withContiguousStorageIfAvailable { hmac.update(data: $0) }
            ?? hmac.update(data: Data("deck client 2".utf8))
        hmac.update(data: nonces)
        return hmac.finalize() == proof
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
        var hmac = HMAC<SHA256>(key: token)
        var copy = purpose
        copy.withUTF8 { hmac.update(data: $0) }
        hmac.update(data: nonces)
        return Data(hmac.finalize())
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
        let current = count
        count += 1
        var hmac = HMAC<SHA256>(key: key)
        withUnsafeBytes(of: current.bigEndian) { hmac.update(data: $0) }
        hmac.update(data: body)
        return Data(hmac.finalize())
    }

    /// The body of a signed frame, or nil when its signature is wrong.
    mutating func open(_ frame: Data) -> Data? {
        let current = count
        count += 1
        guard frame.count >= Self.macSize else { return nil }
        let macEnd = frame.index(frame.startIndex, offsetBy: Self.macSize)
        let macSlice = frame[frame.startIndex..<macEnd]
        let bodySlice = frame[macEnd..<frame.endIndex]
        var hmac = HMAC<SHA256>(key: key)
        withUnsafeBytes(of: current.bigEndian) { hmac.update(data: $0) }
        hmac.update(data: bodySlice)
        guard hmac.finalize() == macSlice else { return nil }
        return Data(bodySlice)
    }
}
