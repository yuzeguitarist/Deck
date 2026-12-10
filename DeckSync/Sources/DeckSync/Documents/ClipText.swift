// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// The text of a clip as it is in its record: all of it, or its beginning when it is long. The
/// blob of the clip then has the whole text.
public struct ClipText: Sendable, Equatable {
    public static let limit = 64 * 1024
    public static let beginning = 4 * 1024

    public let inline: String
    public let isWhole: Bool

    public init(_ text: String) {
        guard text.utf8.count > Self.limit else {
            inline = text
            isWhole = true
            return
        }
        var end = text.utf8.index(text.startIndex, offsetBy: Self.beginning)
        while end > text.startIndex, end.samePosition(in: text) == nil { end = text.utf8.index(before: end) }
        inline = String(text[..<end])
        isWhole = false
    }
}

extension Clip.Content {
    /// Whether `text` is all of the text. Devices count the length of a text in characters or in
    /// UTF-16 units.
    public var isWhole: Bool { length <= text.utf16.count }
}
