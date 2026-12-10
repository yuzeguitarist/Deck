import Foundation
import Testing

/// The prepared text must answer every search as `String.contains` does.
@Suite("Character-indexed text")
struct CharacterIndexedTextTests {
    private struct Generator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }

        mutating func below(_ limit: Int) -> Int { Int(next() % UInt64(limit)) }
    }

    /// The first 42 are single ASCII scalars. The others join their neighbours, equal an ASCII character
    /// without being one, or are longer than one scalar.
    nonisolated private static let pieces: [String] = [
        "a", "b", "c", "d", "e", "f", "g", "i", "l", "n", "o", "r", "s", "t", "u", " ", " ", "\n", "\r", "x",
        "{", "}", "(", ")", ";", ":", "\"", "<", ">", "=", "-", ".", "@", "#", "$", "&", "|", "`", "*", "[", "]", "/",
        "\r\n", "\u{301}", "\u{200D}", "\u{FE0F}", "\u{20E3}", "\u{37E}", "\u{1FEF}", "\u{212A}", "\u{600}", "中", "文",
        "é", "e\u{301}", "👍🏽", "👨‍👩‍👧", "🇨🇳", "\u{0}", "\u{7F}", "K", "ß", "İ", "ǅ", "\u{1F1E8}", "\u{93F}", "\u{915}\u{94D}",
        "\u{200B}", "\u{FEFF}",
    ]

    nonisolated private static let needles: [String] = [
        "def ", "\nend", " end", "{\n", "[\n", "=>", "func ", "fi", "{", "}", ";", "`", "k", "e", "\":", "    ", "- [x]",
        "#", "*", "a", "\n", "\r", "\r\n", "", "é", "中", "e\u{301}", "\u{37E}", "::", "->", "</", "$(", "&&", "||", "#{",
        "do |", "```", "**", "](http", "px;", "<t>", "@",
    ]

    nonisolated private static let zeroWidth: [Unicode.Scalar] = ["\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}"]

    private static func text(_ generator: inout Generator, pieces count: Int) -> String {
        var text = ""
        for _ in 0..<generator.below(60) {
            text += pieces[generator.below(count)]
        }
        return text
    }

    private static func scalars(_ text: String) -> String {
        text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    }

    /// The text as Swift stores it and as AppKit hands it over. `String.contains` searches the two in
    /// different ways when the text is not ASCII.
    private static func storages(of text: String) -> [String] {
        [text, NSString(string: text) as String]
    }

    @Test("Random texts answer as String.contains does", arguments: [false, true])
    func randomTexts(withJoinedCharacters: Bool) {
        let pieceCount = withJoinedCharacters ? Self.pieces.count : 42
        var generator = Generator(state: UInt64(pieceCount))
        var found = 0
        for _ in 0..<3_000 {
            let lowercased = Self.text(&generator, pieces: pieceCount).lowercased()
            var needles = Self.needles
            // Needles cut from the text itself, between characters.
            let characters = Array(lowercased)
            if characters.count > 2 {
                for _ in 0..<4 {
                    let start = generator.below(characters.count - 1)
                    let length = 1 + generator.below(min(5, characters.count - start - 1))
                    needles.append(String(characters[start..<start + length]))
                }
            }
            for text in Self.storages(of: lowercased) {
                let indexed = CharacterIndexedText(text)
                for needle in needles {
                    let expected = text.contains(needle)
                    if expected { found += 1 }
                    #expect(
                        indexed.contains(CharacterIndexedText.Needle(needle)) == expected,
                        "\(Self.scalars(text)) and \(Self.scalars(needle))"
                    )
                }
                #expect(CharacterIndexedText.containsLineFeed(text) == text.contains("\n"), "\(Self.scalars(text))")
                #expect(
                    CharacterIndexedText.containsScalar(from: Self.zeroWidth, in: text)
                        == text.unicodeScalars.contains(where: Self.zeroWidth.contains),
                    "\(Self.scalars(text))"
                )
            }
        }
        #expect(found > 10_000)
    }

    @Test("A character that equals an ASCII character is found as that character")
    func equalCharacters() {
        // The Greek question mark equals the semicolon, the Greek varia the grave accent.
        #expect(CharacterIndexedText("a\u{37E}b").contains(.init(";")))
        #expect(CharacterIndexedText("a\u{37E}b").contains(.init("a;b")))
        #expect(CharacterIndexedText("\u{1FEF}\u{1FEF}\u{1FEF}").contains(.init("```")))
        #expect("a\u{37E}b".contains("a;b"))
    }

    @Test("A character of several scalars is not its first scalar")
    func joinedCharacters() {
        #expect(!CharacterIndexedText("{\r\n}").contains(.init("{\n")))
        #expect(!CharacterIndexedText("else\u{301}").contains(.init("else")))
        #expect(CharacterIndexedText("else\u{301}").contains(.init("els")))
        #expect(!CharacterIndexedText("#\u{FE0F}\u{20E3} title").contains(.init("# ")))
        #expect(CharacterIndexedText("{\r\n}").contains(.init("{\r\n}")))
        #expect(!CharacterIndexedText.containsLineFeed("one\r\ntwo\r\n"))
        #expect(CharacterIndexedText.containsLineFeed("one\r\ntwo\n"))
    }

    @Test("A needle that AppKit made is searched as String.contains searches it")
    func needlesFromAppKit() {
        // ASCII in sixteen-bit storage.
        let needles = ["\n", "{\n", "a", "end"].map { NSString(characters: Array($0.utf16), length: $0.utf16.count) as String }
        for text in ["{\r\n}", "{\n}", "a\u{200D}b", "中\r\nend", "plain end"].flatMap(Self.storages(of:)) {
            for needle in needles {
                #expect(CharacterIndexedText(text).contains(.init(needle)) == text.contains(needle), "\(Self.scalars(text)) and \(Self.scalars(needle))")
            }
        }
    }

    @Test("A needle is found at the start, at the end, and not past the end")
    func edges() {
        let text = CharacterIndexedText("func main")
        #expect(text.contains(.init("func ")))
        #expect(text.contains(.init("main")))
        #expect(text.contains(.init("func main")))
        #expect(!text.contains(.init("func main ")))
        #expect(!text.contains(.init("mainx")))
        #expect(!CharacterIndexedText("").contains(.init("a")))
        #expect(CharacterIndexedText("").contains(.init("")) == "".contains(""))
        #expect(!CharacterIndexedText.containsLineFeed(""))
        #expect(!CharacterIndexedText.containsScalar(from: Self.zeroWidth, in: ""))
        #expect(CharacterIndexedText.containsScalar(from: Self.zeroWidth, in: "\u{FEFF}"))
        #expect(CharacterIndexedText.containsScalar(from: Self.zeroWidth, in: "中文\u{200C}"))
    }

    @Test("Two ASCII scalars are two characters, except a carriage return and a line feed")
    func asciiPairs() {
        for first in UInt8(0)..<0x80 {
            for second in UInt8(0)..<0x80 {
                let pair = String(String.UnicodeScalarView([Unicode.Scalar(first), Unicode.Scalar(second)]))
                #expect(pair.count == (first == 0x0D && second == 0x0A ? 1 : 2))
            }
        }
    }

    @Test("A text in Swift's own storage is the same text")
    func nativeStorage() {
        let texts = [
            "", "plain", "中文 and text", "a👍🏽é e\u{301} \u{FEFF}中", String(repeating: "长文本。\r\n", count: 500),
            NSString(characters: [0x61, 0xD800, 0x4E2D, 0x62], length: 4) as String,
        ]
        for text in texts.flatMap(Self.storages(of:)) {
            let native = text.inNativeStorage
            #expect(native == text)
            #expect(Array(native.unicodeScalars) == Array(text.unicodeScalars))
            #expect(Array(native.utf16) == Array(text.utf16))
        }
        #expect((NSString(string: "中文 and text") as String).inNativeStorage.isContiguousUTF8)
    }

    @Test("Native prefix advances by Swift characters even for multi-unit clusters")
    func nativePrefixMultiUnit() {
        // 5,500 decomposed Hangul syllables (3 UTF-16 units each = 16,500 UTF-16 units) plus a marker inside 8,000 chars.
        let cluster = "\u{1100}\u{1161}\u{11A8}"
        let marker = "ID110101199003071234"
        let combined = String(repeating: cluster, count: 5_500) + marker + String(repeating: "x", count: 5_000)
        let bridged = NSString(string: combined) as String
        let prefix = bridged.nativePrefix(8_000)
        #expect(prefix.isContiguousUTF8)
        #expect(prefix.count == 8_000)
        #expect(prefix.contains(marker))
    }
}
