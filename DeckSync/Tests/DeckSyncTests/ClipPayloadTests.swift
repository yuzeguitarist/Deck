// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

@Suite("The data of a clip beside its record")
struct ClipPayloadTests {
    @Test("Data without an archive is the blob itself")
    func plain() {
        for data in [Data(), Data("{\\rtf1 a}".utf8), Data([0xFF, 0xD8, 0xFF, 0xE0]), Data([0xFF])] {
            let payload = ClipPayload(data: data)
            #expect(payload.blob == data)
            #expect(ClipPayload(blob: payload.blob) == payload)
        }
    }

    @Test("Data and archive come back from a blob, also from a slice of other data")
    func archive() {
        for (data, archive) in [(Data("text".utf8), Data("archive".utf8)), (Data(), Data()), (Data(count: 70_000), Data([1]))] {
            let payload = ClipPayload(data: data, archive: archive)
            #expect(ClipPayload(blob: payload.blob) == payload)
            #expect(ClipPayload(blob: (Data([9, 9, 9]) + payload.blob).dropFirst(3)) == payload)
        }
        #expect(ClipPayload(data: Data("ab".utf8), archive: Data("c".utf8)).blob == Data([0xFF, 1, 0, 0, 0, 2, 0x61, 0x62, 0x63]))
    }

    @Test("A blob that was cut short is not a payload")
    func cut() {
        let blob = ClipPayload(data: Data("text".utf8), archive: Data()).blob
        for length in 2..<blob.count { #expect(ClipPayload(blob: blob.prefix(length)) == nil) }
    }

    @Test("A text of up to 64 KB is whole in the record")
    func text() {
        let limit = String(repeating: "a", count: ClipText.limit)
        #expect(ClipText(limit).isWhole)
        #expect(ClipText(limit).inline == limit)
        let long = ClipText(limit + "a")
        #expect(!long.isWhole)
        #expect(long.inline == String(repeating: "a", count: ClipText.beginning))
    }

    @Test("A long text is cut between characters", arguments: ["汉", "é", "e\u{301}", "👨‍👩‍👧‍👦", "\r\n"])
    func cutBetweenCharacters(character: String) {
        for offset in 0..<3 {
            let text = String(repeating: "a", count: offset) + String(repeating: character, count: 40_000)
            let cut = ClipText(text)
            #expect(text.hasPrefix(cut.inline))
            #expect(cut.inline.utf8.count <= ClipText.beginning)
            #expect(cut.inline.utf8.count > ClipText.beginning - character.utf8.count)
            #expect(cut.inline.dropFirst(offset).allSatisfy { String($0) == character })
            for length in [text.count, text.utf16.count] { #expect(!Clip.Content(kind: .text, type: "", text: cut.inline, length: length).isWhole) }
        }
        let whole = String(repeating: character, count: 10)
        for length in [whole.count, whole.utf16.count] { #expect(Clip.Content(kind: .text, type: "", text: whole, length: length).isWhole) }
    }
}
