// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// A block of a Markdown text. Lists and quotes are not containers: each of their blocks says how
/// deep it is in them, which is what drawing them needs.
nonisolated struct MarkdownBlock: Equatable, Sendable {
    enum Marker: Equatable, Sendable {
        case bullet
        case number(Int)
        case task(isChecked: Bool)
    }

    enum Content: Equatable, Sendable {
        /// Line breaks are kept.
        case paragraph(String)
        case heading(level: Int, text: String)
        case item(Marker, text: String)
        case code(language: String, text: String)
        case table(header: [String], alignments: [MarkdownTableAlignment], rows: [[String]])
        /// A formula in TeX on lines of its own.
        case math(String)
        case rule
    }

    var content: Content
    /// How many lists it is in. 1 for an item of a list that is in no other.
    var listDepth = 0
    var quoteDepth = 0
    /// Whether a blank line is above it.
    var isSpaced = false
}
