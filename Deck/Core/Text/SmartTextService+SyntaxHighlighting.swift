// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension SmartTextService {
    // MARK: - Syntax Highlighting
    
    nonisolated func highlightedAttributedString(for text: String, language: CodeLanguage) -> NSAttributedString {
        let length = text.utf16.count
        let cacheKey: NSString? = length <= Self.syntaxHighlightCacheCharacterLimit
            ? syntaxHighlightCacheKey(for: text, language: language, length: length)
            : nil
        if let cacheKey, let cached = syntaxHighlightCache.object(forKey: cacheKey) {
            return cached
        }

        let attributedString = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ])
        attributedString.beginEditing()
        enumerateSyntaxColors(in: text, language: language) { range, color in
            attributedString.addAttribute(.foregroundColor, value: color, range: range)
        }
        attributedString.endEditing()

        guard let cacheKey else { return attributedString }
        let immutable = NSAttributedString(attributedString: attributedString)
        syntaxHighlightCache.setObject(immutable, forKey: cacheKey, cost: max(1, length * 96))
        return immutable
    }

    nonisolated func enumerateSyntaxColors(
        in text: String,
        language: CodeLanguage,
        _ apply: (NSRange, NSColor) -> Void
    ) {
        let tokens = scanSyntaxTokens(in: text, language: language)
        guard !tokens.isEmpty else { return }
        let palette = SyntaxTokenKind.allCases.map(syntaxColor(for:))
        for token in tokens {
            apply(token.range, palette[token.kind.rawValue])
        }
    }

    // MARK: - Viewport highlighting

    /// A top-level scanner position and the state needed to resume from it.
    struct SyntaxCheckpoint: Equatable, Sendable {
        let offset: Int
        let state: SyntaxScanState
    }

    /// One linear pass that records resumable positions about every `interval`
    /// UTF-16 units, preferring line starts. Cost is a scan without token storage,
    /// so memory stays O(length / interval).
    nonisolated func syntaxCheckpoints(
        in units: [UInt16],
        language: CodeLanguage,
        interval: Int = 8_192,
        isCancelled: () -> Bool = { false }
    ) -> [SyntaxCheckpoint] {
        var checkpoints = [SyntaxCheckpoint(offset: 0, state: SyntaxScanState())]
        var next = interval
        var start = 0
        var state = SyntaxScanState()
        // Scan in slices so a cancelled pass stops quickly.
        while start < units.count, !isCancelled() {
            start = scanSyntaxTokens(
                units: units,
                from: start,
                until: min(units.count, start + 262_144),
                state: &state,
                language: language,
                checkpoint: { index, state in
                    guard index >= next else { return }
                    let atLineStart = Self.isNewline(units[index - 1])
                    guard atLineStart || index >= next + interval * 4 else { return }
                    checkpoints.append(SyntaxCheckpoint(offset: index, state: state))
                    next = index + interval
                },
                emit: { _ in }
            )
        }
        return checkpoints
    }

    /// Which document units to copy, and where to start scanning, to color `range`.
    struct SyntaxViewportWindow: Equatable, Sendable {
        let checkpoint: SyntaxCheckpoint
        let units: NSRange
    }

    /// `checkpoints` must be sorted and start at offset 0. The window starts `context`
    /// units before the resume checkpoint (for look-behind) and ends `lookahead` units
    /// after the first checkpoint at or past the end of `range`; no token can cross a
    /// checkpoint, so every token touching `range` is complete inside the window.
    nonisolated static func syntaxViewportWindow(
        for range: NSRange,
        checkpoints: [SyntaxCheckpoint],
        documentLength: Int,
        context: Int = 4_096,
        lookahead: Int = 4_096
    ) -> SyntaxViewportWindow {
        var low = 0, high = checkpoints.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if checkpoints[mid].offset <= range.location { low = mid } else { high = mid - 1 }
        }
        let checkpoint = checkpoints[low]
        let end = NSMaxRange(range)
        var stop = documentLength
        var index = low + 1
        while index < checkpoints.count {
            if checkpoints[index].offset >= end { stop = checkpoints[index].offset; break }
            index += 1
        }
        let start = max(0, checkpoint.offset - context)
        let finish = min(documentLength, stop + lookahead)
        return SyntaxViewportWindow(checkpoint: checkpoint, units: NSRange(location: start, length: max(0, finish - start)))
    }

    /// Colors for the tokens that intersect `range` (document UTF-16 offsets).
    /// `window` holds the document units starting at `windowOffset`; it must start
    /// at or before `checkpoint.offset` and should extend past the next checkpoint
    /// after `range` so lookahead sees the same text as a full scan.
    nonisolated func enumerateSyntaxColors(
        window: [UInt16],
        windowOffset: Int,
        from checkpoint: SyntaxCheckpoint,
        covering range: NSRange,
        language: CodeLanguage,
        _ apply: (NSRange, NSColor) -> Void
    ) {
        guard checkpoint.offset >= windowOffset, range.length > 0 else { return }
        let palette = SyntaxTokenKind.allCases.map(syntaxColor(for:))
        var state = checkpoint.state
        scanSyntaxTokens(
            units: window,
            from: checkpoint.offset - windowOffset,
            until: min(window.count, NSMaxRange(range) - windowOffset),
            state: &state,
            language: language
        ) { token in
            let documentRange = NSRange(location: token.range.location + windowOffset, length: token.range.length)
            let visible = NSIntersectionRange(documentRange, range)
            if visible.length > 0 { apply(visible, palette[token.kind.rawValue]) }
        }
    }

    /// Zed / Tree-sitter highlighting maps syntax capture names to theme colors.
    /// Deck avoids a full grammar runtime (install size, cold start) but uses the same capture layering in one linear scan:
    /// mutually exclusive tokens (comment / string / number / keyword / function / type / property) are scanned once, with no overlay of multiple regex passes.
    nonisolated enum SyntaxTokenKind: Int, CaseIterable {
        case plain
        case keyword
        case controlKeyword
        case preprocessor
        case function
        case method
        case type
        case property
        case string
        case number
        case comment
        case boolean
        case constant
        case variableSpecial
        case attribute
        case tag
        case operatorSymbol
        case punctuation
    }

    struct SyntaxToken {
        let range: NSRange
        let kind: SyntaxTokenKind
    }

    struct SyntaxScanState: Equatable, Sendable {
        var expectingFunctionName = false
        var expectingTypeName = false
    }

    struct SyntaxProfile {
        let keywords: Set<String>
        let controlKeywords: Set<String>
        let constants: Set<String>
        let builtins: Set<String>
        let builtinTypes: Set<String>
        let functionDeclarationKeywords: Set<String>
        let typeDeclarationKeywords: Set<String>
        let slashLineComments: Bool
        let hashLineComments: Bool
        let sqlLineComments: Bool
        let blockComments: Bool
        let singleQuotedStrings: Bool
        let doubleQuotedStrings: Bool
        let backtickStrings: Bool
        let tripleQuotedStrings: Bool
        let sigilVariables: Bool
    }
}
