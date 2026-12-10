// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

struct SealerTests {
    private let sealer = Sealer(key: VaultKey())

    @Test func opensOnlyUnderItsOwnNameAndKey() throws {
        let plain = Data("a secret".utf8)
        let sealed = try sealer.seal(plain, as: "one")
        #expect(try sealer.open(sealed, as: "one") == plain)
        #expect(throws: SealError.rejected) { try sealer.open(sealed, as: "two") }
        #expect(throws: SealError.rejected) { try sealer.open(sealed, as: "one", for: .blobs) }

        let other = Sealer(key: VaultKey())
        #expect(throws: SealError.unknownKey(sealer.key.id)) { try other.open(sealed, as: "one") }
    }

    @Test func aSingleChangedBitIsRefused() throws {
        let sealed = try sealer.seal(Data("a secret".utf8), as: "one")
        for index in sealed.indices {
            var damaged = sealed
            damaged[index] ^= 1
            #expect(throws: SealError.self) { try sealer.open(damaged, as: "one") }
        }
    }

    @Test func nothingShowsInTheRecord() throws {
        let key = DocumentKey(.clip, "hello".hashedHex)
        let same = Sealer(key: try #require(VaultKey(bytes: sealer.key.bytes)))
        #expect(sealer.name(of: key) == same.name(of: key))
        #expect(sealer.name(of: key) != Sealer(key: VaultKey()).name(of: key))
        #expect(!sealer.name(of: key).contains("hello".hashedHex.prefix(8)))
        #expect(try sealer.seal(Data("yes".utf8), as: "a").count == sealer.seal(Data("no, not at all".utf8), as: "a").count)
        #expect(try sealer.seal(Data("yes".utf8), as: "a") != sealer.seal(Data("yes".utf8), as: "a"))
    }

    @Test func lengthsTakeFewValues() {
        let seen = Set((1...100_000).map(Padding.padme))
        #expect(seen.count < 250)
        #expect((1...100_000).allSatisfy { Padding.padme($0) >= $0 && Padding.padme($0) <= max(128, $0 + $0 / 8) })
    }

    @Test func compressionIsReversible() throws {
        for length in [0, 1, 255, 256, 5_000, 200_000] {
            let plain = Data(String(repeating: "Deck 剪贴板 ", count: length / 8 + 1).utf8.prefix(length))
            #expect(Padding.unpack(Padding.pack(plain)) == plain)
        }
    }
}

extension String {
    var hashedHex: String { Data(utf8).map { String(format: "%02x", $0 ^ 0x5A) }.joined() }

    /// A newer Deck may seal in another way. Such a record is kept and not taken for damaged.
    @Test func anUnknownVersionIsNotDamage() throws {
        let sealer = Sealer(key: VaultKey())
        var sealed = try sealer.seal(Data([1]), as: "a")
        sealed[0] = 9
        #expect(throws: SealError.unknownVersion(9)) { try sealer.open(sealed, as: "a") }
        #expect(throws: SealError.malformed) { try sealer.open(Data([1, 2]), as: "a") }
    }
}
