// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A text prepared for many searches, each of which answers what `String.contains` answers.
///
/// `String.contains` compares character by character and finds the characters of the text again for every
/// search. Here every character becomes one byte, once: an ASCII character its own value, a character that
/// equals no ASCII character a value that no needle has. A needle of ASCII characters is then found by a
/// search for its bytes, and any other needle by `String.contains` itself.
///
/// A string that AppKit made of text other than ASCII is searched by `String.contains` the way `NSString`
/// searches, which is not character by character. Such a text is left to it altogether.
nonisolated struct CharacterIndexedText: Sendable {
    /// A text to look for.
    struct Needle: Sendable {
        let text: String
        /// One byte per character, or `nil` for a needle that is left to `String.contains`: one with a
        /// character that is not a single ASCII scalar, or one that AppKit made.
        fileprivate let bytes: [UInt8]?

        init(_ text: String) {
            self.text = text
            let isASCII = !text.isEmpty && text.isContiguousUTF8 && text.allSatisfy { $0.utf8.count == 1 }
            bytes = isASCII ? Array(text.utf8) : nil
        }
    }

    /// The byte of a character that equals no ASCII character.
    private static let unmatched: UInt8 = 0x80

    private let text: String
    /// One byte per character, or `nil` for a text that is left to `String.contains`.
    private let bytes: [UInt8]?

    init(_ text: String) {
        self.text = text
        bytes = text.utf8.withContiguousStorageIfAvailable { utf8 in
            // In ASCII only a carriage return and the line feed after it form one character.
            utf8.allSatisfy { $0 < 0x80 && $0 != 0x0D } ? Array(utf8) : text.map(Self.byte(for:))
        }
    }

    func contains(_ needle: Needle) -> Bool {
        guard let bytes, let wanted = needle.bytes else { return text.contains(needle.text) }
        return bytes.withUnsafeBytes { haystack in
            wanted.withUnsafeBytes { Self.find($0, in: haystack) }
        }
    }

    /// What `text.contains("\n")` answers: whether a line feed is a character of the text. The line feed
    /// after a carriage return is not; the two are one character.
    static func containsLineFeed(_ text: String) -> Bool {
        let answer = text.utf8.withContiguousStorageIfAvailable { utf8 in
            var previous: UInt8 = 0
            for byte in utf8 {
                if byte == 0x0A, previous != 0x0D { return true }
                previous = byte
            }
            return false
        }
        return answer ?? text.contains("\n")
    }

    /// Whether a text has one of the scalars.
    static func containsScalar(from scalars: [Unicode.Scalar], in text: String) -> Bool {
        let text = text.inNativeStorage
        let answer = text.utf8.withContiguousStorageIfAvailable { utf8 in
            scalars.contains { scalar in
                Array(String(scalar).utf8).withUnsafeBytes { find($0, in: UnsafeRawBufferPointer(utf8)) }
            }
        }
        return answer ?? text.unicodeScalars.contains(where: scalars.contains)
    }

    /// Whether the bytes `wanted`, of which there is at least one, are in `haystack`.
    private static func find(_ wanted: UnsafeRawBufferPointer, in haystack: UnsafeRawBufferPointer) -> Bool {
        guard wanted.count <= haystack.count, var from = haystack.baseAddress else { return false }
        let first = Int32(wanted[0])
        let rest = wanted.count - 1
        // The places where `wanted` can begin.
        var left = haystack.count - rest
        while left > 0, let found = UnsafeRawPointer(memchr(from, first, left)) {
            if rest == 0 || memcmp(found + 1, wanted.baseAddress! + 1, rest) == 0 { return true }
            left -= from.distance(to: found) + 1
            from = found + 1
        }
        return false
    }

    /// Lookup table for characters canonically equal to an ASCII character (e.g. U+037E -> ';').
    private static let asciiBytes: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        map.reserveCapacity(128)
        for value in UInt8(0)..<0x80 {
            map[Character(Unicode.Scalar(value))] = value
        }
        return map
    }()

    private static func byte(for character: Character) -> UInt8 {
        let utf8 = character.utf8
        if utf8.count == 1 { return utf8[utf8.startIndex] }
        // A character that equals an ASCII character is ordered where that character is: before U+0080.
        guard character < "\u{80}" else { return unmatched }
        return asciiBytes[character] ?? unmatched
    }
}
