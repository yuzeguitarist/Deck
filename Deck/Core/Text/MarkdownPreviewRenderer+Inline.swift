// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension MarkdownPreviewRenderer {
    nonisolated static func renderInlinePlainText(_ text: String) -> String {
        MarkdownInline.runs(in: text)
            .map { $0.isMath ? LaTeXPreviewRenderer.plainText(for: $0.text) : $0.text }
            .joined()
    }

    nonisolated static func renderInline(
        _ text: String,
        baseFont: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        for run in MarkdownInline.runs(in: text) {
            let color = run.link == nil ? color : NSColor.controlAccentColor
            output.append(run.isMath
                ? LaTeXPreviewRenderer.renderInlineMath(run.text, baseFont: baseFont, color: color)
                : styled(run, baseFont: baseFont, color: color))
        }
        return output
    }

    private nonisolated static func styled(_ run: MarkdownInline.Run, baseFont: NSFont, color: NSColor) -> NSAttributedString {
        var font: NSFont
        if run.traits.contains(.code) {
            font = NSFont.monospacedSystemFont(
                ofSize: max(11, baseFont.pointSize - 1),
                weight: run.traits.contains(.strong) ? .semibold : .regular
            )
        } else if run.traits.contains(.strong) {
            font = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .bold)
        } else {
            font = baseFont
        }

        if run.traits.contains(.emphasis) {
            font = italicFont(base: font)
        }

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]

        if run.traits.contains(.code) {
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor
        }

        if run.traits.contains(.strikethrough) {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }

        if let link = run.link {
            attributes[.link] = URL(string: link) ?? link
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }

        return NSAttributedString(string: displaySafeText(run.text), attributes: attributes)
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
