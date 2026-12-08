// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

struct DocumentTests {
    @Test func joiningIsALattice() {
        var dice = Dice(1)
        for _ in 0..<20_000 {
            let (a, b, c) = (Document.random(&dice), Document.random(&dice), Document.random(&dice))
            #expect(a.joined(with: b) == b.joined(with: a))
            #expect(a.joined(with: b).joined(with: c) == a.joined(with: b.joined(with: c)))
            #expect(a.joined(with: a) == a)
            #expect(a.isIncluded(in: a.joined(with: b)))
            #expect(a.joined(with: b).fields.allSatisfy { $0.stamp > max(a.floor, b.floor) })
        }
    }

    @Test func aDeleteWinsOverOlderWritesOnly() {
        var clip = Document()
        clip.set(Document.content, to: Data("a".utf8), at: Stamp(time: 1, device: 1))
        clip.set(2, to: Data("title".utf8), at: Stamp(time: 2, device: 1))
        var deleted = clip
        deleted.delete(at: Stamp(time: 5, device: 2))
        #expect(!deleted.isAlive && deleted.fields.isEmpty)

        var renamed = clip
        renamed.set(2, to: Data("late".utf8), at: Stamp(time: 8, device: 1))
        #expect(!renamed.joined(with: deleted).isAlive)

        var copied = clip
        copied.set(Document.content, to: Data("a".utf8), at: Stamp(time: 9, device: 1))
        let back = copied.joined(with: deleted)
        #expect(back.isAlive && back[2] == nil)
    }

    @Test func unknownFieldsSurvive() throws {
        var document = Document()
        document.set(200, to: Data("from a newer Deck".utf8), at: Stamp(time: 3, device: 7))
        document.set(Document.content, to: Data("x".utf8), at: Stamp(time: 4, device: 1))
        let decoded = try Document(decoding: document.encoded())
        #expect(decoded == document)
        #expect(decoded[200] == Data("from a newer Deck".utf8))
    }

    @Test func theClockNeverGoesBack() {
        var clock = HybridClock(device: 1)
        let first = clock.tick(milliseconds: 1000)
        let second = clock.tick(milliseconds: 10)
        clock.observe(Stamp(time: 5000 << 16, device: 2))
        let third = clock.tick(milliseconds: 20)
        #expect(first < second && second < third && third.milliseconds == 5000)
    }

    @Test func damagedBytesAreRefused() throws {
        var dice = Dice(2)
        for _ in 0..<5_000 {
            var bytes = Document.random(&dice).encoded()
            #expect(throws: Never.self) { try Document(decoding: bytes) }
            switch dice.roll(3) {
            case 0: bytes = bytes.prefix(dice.roll(bytes.count))
            case 1: bytes.append(UInt8(dice.roll(256)))
            default: bytes[dice.roll(bytes.count)] ^= UInt8(1 << dice.roll(8))
            }
            _ = try? Document(decoding: Data(bytes))
        }
        #expect(throws: WireError.unsupported(version: 9)) { try Document(decoding: Data([9])) }
        #expect(throws: WireError.truncated) { try Document(decoding: Data()) }
    }
}
