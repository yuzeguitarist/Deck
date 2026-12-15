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
            #expect(Padding.unpack(Padding.pack(plain), maxLength: plain.count) == plain)
        }
    }

    @Test func compressedPayloadsAboveTheLimitAreRefused() throws {
        // 5 MiB of zeros compresses to a few KB under LZFSE, exceeding the 4 MiB `.records` limit.
        let bomb = Data(repeating: 0, count: 5 * 1024 * 1024)
        let packed = Padding.pack(bomb, compressing: true)
        #expect(packed.count < 64 * 1024)
        #expect(Padding.unpack(packed, maxLength: 64 * 1024) == nil)
        #expect(Padding.unpack(packed, maxLength: bomb.count) == bomb)
        #expect(Padding.unpack(packed, maxLength: bomb.count - 1) == nil)

        // Uncompressed payloads above maxLength are also rejected.
        let rawPacked = Padding.pack(Data(repeating: 7, count: 1024), compressing: false)
        #expect(Padding.unpack(rawPacked, maxLength: 512) == nil)
        #expect(Padding.unpack(rawPacked, maxLength: 1024) == Data(repeating: 7, count: 1024))

        // Sealer enforces purpose-specific plaintext limits.
        let sealedRecord = try sealer.seal(bomb, as: "bomb", for: .records, compressing: true)
        #expect(throws: SealError.rejected) { try sealer.open(sealedRecord, as: "bomb", for: .records) }
        // Same size fits inside `.blobs` (64 MiB limit).
        let sealedBlob = try sealer.seal(bomb, as: "bomb", for: .blobs, compressing: true)
        #expect(try sealer.open(sealedBlob, as: "bomb", for: .blobs) == bomb)

        // Trailing bytes after a valid LZFSE stream (including a second `bvx$` end marker) are rejected.
        var reader = ByteReader(packed)
        let flag = try reader.byte()
        #expect(flag == 1)
        let compressed = try reader.bytes()
        for trailer in [Data([0xAA]), Data([0xAA, 0xBB]), Data("bvx$".utf8), Data([1, 2, 3]) + Data("bvx$".utf8)] {
            var writer = ByteWriter()
            writer.byte(1)
            writer.bytes(compressed + trailer)
            #expect(Padding.unpack(writer.data, maxLength: bomb.count) == nil)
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
