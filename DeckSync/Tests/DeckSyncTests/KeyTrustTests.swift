// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// The steps of `CloudLink` with its key. The link itself needs iCloud.
struct KeyTrustTests {
    private let old = Sealer(key: VaultKey()), new = Sealer(key: VaultKey())

    /// The app starts with the key that it knew, which reads at once. Another account may have signed in since, or
    /// the key may have been replaced: messages wait for a look in this run, and clips for one a short while ago.
    @Test func messagesWaitForALook() {
        let start = ContinuousClock.now
        var trust = KeyTrust()
        trust.run(with: old, isChecked: false, at: start)
        #expect(trust.sealer?.key == old.key)
        #expect(trust.forMessages == nil)
        #expect(!trust.isVerified(at: start))

        let counts = trust.found(trust.look(), at: start)
        #expect(counts)
        #expect(trust.forMessages?.key == old.key)
        #expect(trust.isVerified(at: start))
        let later = start + .seconds(Vault.checkInterval + 1)
        #expect(!trust.isVerified(at: later))
        #expect(trust.forMessages?.key == old.key)
    }

    /// Something changes while a look is under way: the account, or the key that another device handed over. The
    /// key leaves messages at once, and what the look found counts for nothing.
    @Test func aChangeTakesTheKeyFromMessagesAtOnce() {
        var trust = KeyTrust()
        trust.run(with: old, isChecked: true)
        #expect(trust.forMessages?.key == old.key)
        let look = trust.look()
        trust.doubt()
        #expect(trust.forMessages == nil)
        let counts = trust.found(look)
        #expect(!counts)
        #expect(trust.forMessages == nil)
        #expect(!trust.isVerified())

        // The link begins again with the key that counts now, and the look of the old run is over.
        let begun = trust.look()
        trust.run(with: new, isChecked: true)
        #expect(trust.forMessages?.key == new.key)
        trust.doubt()
        let countsLate = trust.found(begun)
        #expect(!countsLate)
        #expect(trust.forMessages == nil)

        // Without an account nothing is read either.
        trust.run(with: new, isChecked: true)
        trust.drop()
        #expect(trust.sealer == nil && trust.forMessages == nil)
        let countsWithout = trust.found(trust.look())
        #expect(!countsWithout)
    }
}
