// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension MarkdownPreviewRenderer {
    nonisolated static func renderInlinePlainText(_ text: String) -> String {
        guard text.rangeOfCharacter(from: inlineTriggerCharacters) != nil else {
            return text
        }

        var output = String()
        output.reserveCapacity(text.count)
        appendInlinePlainText(text, to: &output)
        return output
    }

    private nonisolated static func appendInlinePlainText(
        _ text: String,
        to output: inout String
    ) {
        var index = text.startIndex

        while index < text.endIndex {
            if let math = LaTeXPreviewRenderer.parseInlineMath(in: text, at: index) {
                output.append(LaTeXPreviewRenderer.plainText(for: math.expression))
                index = math.endIndex
                continue
            }

            if let math = LaTeXPreviewRenderer.parseBareInlineMathCommand(in: text, at: index) {
                output.append(LaTeXPreviewRenderer.plainText(for: math.expression))
                index = math.endIndex
                continue
            }

            if let link = parseInlineLink(in: text, at: index) {
                appendInlinePlainText(link.label, to: &output)
                index = link.endIndex
                continue
            }

            if hasPrefix("**", in: text, at: index),
               let closing = closingMarker("**", in: text, after: text.index(index, offsetBy: 2)) {
                let innerStart = text.index(index, offsetBy: 2)
                if innerStart < closing {
                    appendInlinePlainText(String(text[innerStart..<closing]), to: &output)
                    index = text.index(closing, offsetBy: 2)
                    continue
                }
            }

            if hasPrefix("__", in: text, at: index),
               let closing = closingMarker("__", in: text, after: text.index(index, offsetBy: 2)) {
                let innerStart = text.index(index, offsetBy: 2)
                if innerStart < closing {
                    appendInlinePlainText(String(text[innerStart..<closing]), to: &output)
                    index = text.index(closing, offsetBy: 2)
                    continue
                }
            }

            if hasPrefix("~~", in: text, at: index),
               let closing = closingMarker("~~", in: text, after: text.index(index, offsetBy: 2)) {
                let innerStart = text.index(index, offsetBy: 2)
                if innerStart < closing {
                    appendInlinePlainText(String(text[innerStart..<closing]), to: &output)
                    index = text.index(closing, offsetBy: 2)
                    continue
                }
            }

            if hasPrefix("`", in: text, at: index),
               let closing = closingMarker("`", in: text, after: text.index(after: index)) {
                let innerStart = text.index(after: index)
                if innerStart < closing {
                    output.append(String(text[innerStart..<closing]))
                    index = text.index(after: closing)
                    continue
                }
            }

            if let marker = singleEmphasisMarker(in: text, at: index),
               let closing = closingMarker(String(marker), in: text, after: text.index(after: index)) {
                let innerStart = text.index(after: index)
                if innerStart < closing {
                    appendInlinePlainText(String(text[innerStart..<closing]), to: &output)
                    index = text.index(after: closing)
                    continue
                }
            }

            let next = nextInlineDelimiter(in: text, after: index)
            if next > index {
                output.append(String(text[index..<next]))
                index = next
            } else {
                output.append(text[index])
                index = text.index(after: index)
            }
        }
    }

    nonisolated static func renderInline(
        _ text: String,
        baseFont: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        guard text.rangeOfCharacter(from: inlineTriggerCharacters) != nil else {
            return attributedString(text, font: baseFont, color: color)
        }

        let mutable = NSMutableAttributedString()
        appendInline(
            text,
            traits: InlineTraits(),
            baseFont: baseFont,
            color: color,
            to: mutable
        )
        return mutable
    }

    private struct InlineTraits {
        var strong: Bool = false
        var emphasized: Bool = false
        var code: Bool = false
        var strikethrough: Bool = false
        var linkTarget: String?

        nonisolated func adding(
            strong: Bool = false,
            emphasized: Bool = false,
            code: Bool = false,
            strikethrough: Bool = false,
            linkTarget: String? = nil
        ) -> InlineTraits {
            InlineTraits(
                strong: self.strong || strong,
                emphasized: self.emphasized || emphasized,
                code: self.code || code,
                strikethrough: self.strikethrough || strikethrough,
                linkTarget: linkTarget ?? self.linkTarget
            )
        }
    }

    private nonisolated static func appendInline(
        _ text: String,
        traits: InlineTraits,
        baseFont: NSFont,
        color: NSColor,
        to output: NSMutableAttributedString
    ) {
        var index = text.startIndex

        while index < text.endIndex {
            if !traits.code,
               let math = LaTeXPreviewRenderer.parseInlineMath(in: text, at: index) {
                output.append(
                    LaTeXPreviewRenderer.renderInlineMath(
                        math.expression,
                        baseFont: baseFont,
                        color: traits.linkTarget == nil ? color : NSColor.controlAccentColor
                    )
                )
                index = math.endIndex
                continue
            }

            if !traits.code,
               let math = LaTeXPreviewRenderer.parseBareInlineMathCommand(in: text, at: index) {
                output.append(
                    LaTeXPreviewRenderer.renderInlineMath(
                        math.expression,
                        baseFont: baseFont,
                        color: traits.linkTarget == nil ? color : NSColor.controlAccentColor
                    )
                )
                index = math.endIndex
                continue
            }

            if !traits.code,
               let link = parseInlineLink(in: text, at: index) {
                appendInline(
                    link.label,
                    traits: traits.adding(linkTarget: link.target),
                    baseFont: baseFont,
                    color: color,
                    to: output
                )
                index = link.endIndex
                continue
            }

            if !traits.code,
               hasPrefix("**", in: text, at: index),
               let closing = closingMarker("**", in: text, after: text.index(index, offsetBy: 2)) {
                let innerStart = text.index(index, offsetBy: 2)
                if innerStart < closing {
                    appendInline(
                        String(text[innerStart..<closing]),
                        traits: traits.adding(strong: true),
                        baseFont: baseFont,
                        color: color,
                        to: output
                    )
                    index = text.index(closing, offsetBy: 2)
                    continue
                }
            }

            if !traits.code,
               hasPrefix("__", in: text, at: index),
               let closing = closingMarker("__", in: text, after: text.index(index, offsetBy: 2)) {
                let innerStart = text.index(index, offsetBy: 2)
                if innerStart < closing {
                    appendInline(
                        String(text[innerStart..<closing]),
                        traits: traits.adding(strong: true),
                        baseFont: baseFont,
                        color: color,
                        to: output
                    )
                    index = text.index(closing, offsetBy: 2)
                    continue
                }
            }

            if !traits.code,
               hasPrefix("~~", in: text, at: index),
               let closing = closingMarker("~~", in: text, after: text.index(index, offsetBy: 2)) {
                let innerStart = text.index(index, offsetBy: 2)
                if innerStart < closing {
                    appendInline(
                        String(text[innerStart..<closing]),
                        traits: traits.adding(strikethrough: true),
                        baseFont: baseFont,
                        color: color,
                        to: output
                    )
                    index = text.index(closing, offsetBy: 2)
                    continue
                }
            }

            if hasPrefix("`", in: text, at: index),
               let closing = closingMarker("`", in: text, after: text.index(after: index)) {
                let innerStart = text.index(after: index)
                if innerStart < closing {
                    appendInline(
                        String(text[innerStart..<closing]),
                        traits: traits.adding(code: true),
                        baseFont: baseFont,
                        color: color,
                        to: output
                    )
                    index = text.index(after: closing)
                    continue
                }
            }

            if !traits.code,
               let marker = singleEmphasisMarker(in: text, at: index),
               let closing = closingMarker(String(marker), in: text, after: text.index(after: index)) {
                let innerStart = text.index(after: index)
                if innerStart < closing {
                    appendInline(
                        String(text[innerStart..<closing]),
                        traits: traits.adding(emphasized: true),
                        baseFont: baseFont,
                        color: color,
                        to: output
                    )
                    index = text.index(after: closing)
                    continue
                }
            }

            let next = nextInlineDelimiter(in: text, after: index)
            if next > index {
                appendStyled(
                    String(text[index..<next]),
                    traits: traits,
                    baseFont: baseFont,
                    color: color,
                    to: output
                )
                index = next
            } else {
                appendStyled(
                    String(text[index]),
                    traits: traits,
                    baseFont: baseFont,
                    color: color,
                    to: output
                )
                index = text.index(after: index)
            }
        }
    }

    private nonisolated static func appendStyled(
        _ text: String,
        traits: InlineTraits,
        baseFont: NSFont,
        color: NSColor,
        to output: NSMutableAttributedString
    ) {
        guard !text.isEmpty else { return }
        let safeText = displaySafeText(text)
        guard !safeText.isEmpty else { return }

        var font: NSFont
        if traits.code {
            font = NSFont.monospacedSystemFont(
                ofSize: max(11, baseFont.pointSize - 1),
                weight: traits.strong ? .semibold : .regular
            )
        } else if traits.strong {
            font = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .bold)
        } else {
            font = baseFont
        }

        if traits.emphasized {
            font = italicFont(base: font)
        }

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: traits.linkTarget == nil ? color : NSColor.controlAccentColor
        ]

        if traits.code {
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor
        }

        if traits.strikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }

        if let linkTarget = traits.linkTarget {
            attributes[.link] = URL(string: linkTarget) ?? linkTarget
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }

        output.append(NSAttributedString(string: safeText, attributes: attributes))
    }

    private nonisolated static func hasPrefix(_ marker: String, in text: String, at index: String.Index) -> Bool {
        text[index...].hasPrefix(marker)
    }

    private nonisolated static func closingMarker(
        _ marker: String,
        in text: String,
        after index: String.Index
    ) -> String.Index? {
        text.range(of: marker, range: index..<text.endIndex)?.lowerBound
    }

    private nonisolated static func singleEmphasisMarker(in text: String, at index: String.Index) -> Character? {
        let character = text[index]
        guard character == "*" || character == "_" else { return nil }
        guard text.index(after: index) < text.endIndex else { return nil }
        if character == "*" && hasPrefix("**", in: text, at: index) { return nil }
        if character == "_" && hasPrefix("__", in: text, at: index) { return nil }
        return character
    }

    private nonisolated static func nextInlineDelimiter(in text: String, after index: String.Index) -> String.Index {
        var cursor = index
        while cursor < text.endIndex {
            switch text[cursor] {
            case "*", "_", "`", "[", "~", "$", "\\":
                return cursor
            default:
                cursor = text.index(after: cursor)
            }
        }
        return text.endIndex
    }

    private nonisolated static func parseInlineLink(
        in text: String,
        at index: String.Index
    ) -> (label: String, target: String, endIndex: String.Index)? {
        guard text[index] == "[" else { return nil }
        let labelStart = text.index(after: index)
        guard let labelEnd = firstIndex(
            of: "]",
            in: text,
            from: labelStart,
            maxCharacters: inlineLinkLabelScanLimit
        ) else { return nil }
        let parenStart = text.index(after: labelEnd)
        guard parenStart < text.endIndex, text[parenStart] == "(" else { return nil }
        let targetStart = text.index(after: parenStart)
        guard let targetEnd = firstIndex(
            of: ")",
            in: text,
            from: targetStart,
            maxCharacters: inlineLinkTargetScanLimit
        ) else { return nil }

        let label = String(text[labelStart..<labelEnd])
        let target = String(text[targetStart..<targetEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !target.isEmpty else { return nil }

        return (label, target, text.index(after: targetEnd))
    }

    private nonisolated static func firstIndex(
        of character: Character,
        in text: String,
        from start: String.Index,
        maxCharacters: Int
    ) -> String.Index? {
        var cursor = start
        var scanned = 0
        while cursor < text.endIndex, scanned < maxCharacters {
            if text[cursor] == character {
                return cursor
            }
            cursor = text.index(after: cursor)
            scanned += 1
        }
        return nil
    }

    private nonisolated static func displaySafeText(_ text: String) -> String {
        let lineClipped = middleTruncated(
            text,
            maxCharacters: maxRenderableInlineTextCharacters,
            headCharacters: 6_144,
            tailCharacters: 1_536
        )
        guard lineClipped.count > maxRenderableUnbrokenRunCharacters else { return lineClipped }

        var output = String()
        output.reserveCapacity(min(lineClipped.count, maxRenderableInlineTextCharacters))

        var runStart = lineClipped.startIndex
        var cursor = lineClipped.startIndex
        var runLength = 0

        func appendRun(upTo runEnd: String.Index) {
            guard runStart < runEnd else { return }
            let run = String(lineClipped[runStart..<runEnd])
            if runLength > maxRenderableUnbrokenRunCharacters {
                output.append(
                    middleTruncated(
                        run,
                        maxCharacters: maxRenderableUnbrokenRunCharacters,
                        headCharacters: 512,
                        tailCharacters: 192
                    )
                )
            } else {
                output.append(run)
            }
        }

        while cursor < lineClipped.endIndex {
            let character = lineClipped[cursor]
            let next = lineClipped.index(after: cursor)
            if character.isWhitespace {
                appendRun(upTo: cursor)
                output.append(character)
                runStart = next
                runLength = 0
            } else {
                runLength += 1
            }
            cursor = next
        }

        appendRun(upTo: lineClipped.endIndex)
        return output
    }

    private nonisolated static func middleTruncated(
        _ text: String,
        maxCharacters: Int,
        headCharacters: Int,
        tailCharacters: Int
    ) -> String {
        guard maxCharacters > 1, text.count > maxCharacters else { return text }
        let safeTail = min(max(0, tailCharacters), maxCharacters - 1)
        let safeHead = min(max(1, headCharacters), maxCharacters - safeTail - 1)
        let headEnd = text.index(text.startIndex, offsetBy: safeHead)
        let tailStart = text.index(text.endIndex, offsetBy: -safeTail)
        return String(text[..<headEnd]) + "…" + String(text[tailStart...])
    }

    nonisolated static func attributedString(
        _ text: String,
        font: NSFont,
        color: NSColor,
        backgroundColor: NSColor? = nil
    ) -> NSAttributedString {
        let safeText = displaySafeText(text)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        if let backgroundColor {
            attributes[.backgroundColor] = backgroundColor
        }
        return NSAttributedString(string: safeText, attributes: attributes)
    }
}
