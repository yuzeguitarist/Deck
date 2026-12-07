// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SwiftUI

enum ReleaseNotesRenderer {
    static func render(_ text: String) -> NSAttributedString {
        let prepared = prepare(text)
        let lines = prepared.components(separatedBy: "\n")
        let output = NSMutableAttributedString()
        var previousWasBlank = false
        var inCodeBlock = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }

            if trimmed.isEmpty {
                if !previousWasBlank {
                    output.append(NSAttributedString(string: "\n"))
                }
                previousWasBlank = true
                continue
            }
            previousWasBlank = false

            if inCodeBlock {
                let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                let line = renderInline(rawLine, baseFont: codeFont, color: NSColor(SettingsColors.textSecondary))
                append(line, to: output, paragraphStyle: paragraphStyle())
                continue
            }

            if let heading = parseHeading(from: trimmed) {
                let font = headingFont(level: heading.level)
                let line = renderInline(heading.text, baseFont: font, color: NSColor(SettingsColors.textPrimary))
                append(
                    line,
                    to: output,
                    paragraphStyle: paragraphStyle(spacingAfter: headingSpacing(level: heading.level))
                )
                continue
            }

            if isHorizontalRule(trimmed) {
                let hr = NSAttributedString(
                    string: "----------------",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11),
                        .foregroundColor: NSColor(SettingsColors.divider)
                    ]
                )
                append(hr, to: output, paragraphStyle: paragraphStyle(spacingAfter: 4))
                continue
            }

            if let quote = parseBlockquote(from: rawLine) {
                let font = italicFont(base: NSFont.systemFont(ofSize: 13))
                let content = "| " + quote
                let line = renderInline(content, baseFont: font, color: NSColor(SettingsColors.textSecondary))
                append(line, to: output, paragraphStyle: paragraphStyle(headIndent: 10, firstLineHeadIndent: 0))
                continue
            }

            if let listItem = parseListItem(from: trimmed) {
                let font = NSFont.systemFont(ofSize: 13)
                let line = renderInline(listItem, baseFont: font, color: NSColor(SettingsColors.textPrimary))
                append(line, to: output, paragraphStyle: paragraphStyle(headIndent: 14, firstLineHeadIndent: 0))
                continue
            }

            let line = renderInline(rawLine, baseFont: NSFont.systemFont(ofSize: 13), color: NSColor(SettingsColors.textPrimary))
            append(line, to: output, paragraphStyle: paragraphStyle())
        }

        return output
    }

    private static func prepare(_ text: String) -> String {
        var result = text
        result = result.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: "\r", with: "\n")
        result = result.replacingOccurrences(
            of: "<br\\s*/?>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        result = result.replacingOccurrences(
            of: "</p>",
            with: "\n\n",
            options: [.regularExpression, .caseInsensitive]
        )
        result = result.replacingOccurrences(
            of: "<p[^>]*>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        result = result.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        result = decodeHTMLEntities(result)
        result = collapseExtraLineBreaks(in: result)
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private static func collapseExtraLineBreaks(in text: String) -> String {
        text.replacingOccurrences(
            of: "\n{2,}",
            with: "\n",
            options: [.regularExpression]
        )
    }

    private static func renderInline(
        _ text: String,
        baseFont: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )

        let base: NSAttributedString
        if let parsed = try? AttributedString(markdown: text, options: options) {
            base = NSAttributedString(parsed)
        } else {
            base = NSAttributedString(string: text)
        }

        let mutable = NSMutableAttributedString(attributedString: base)
        let full = NSRange(location: 0, length: mutable.length)
        mutable.addAttribute(.font, value: baseFont, range: full)
        mutable.addAttribute(.foregroundColor, value: color, range: full)

        mutable.enumerateAttribute(.inlinePresentationIntent, in: full) { value, range, _ in
            guard let intent = value as? InlinePresentationIntent else { return }
            var font = baseFont
            if intent.contains(.stronglyEmphasized) {
                font = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .bold)
            }
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            mutable.addAttribute(.font, value: font, range: range)
        }

        mutable.enumerateAttribute(.link, in: full) { value, range, _ in
            guard value != nil else { return }
            mutable.addAttributes([
                .foregroundColor: NSColor(SettingsColors.accent),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: range)
        }

        return mutable
    }

    private static func parseHeading(from line: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard level > 0, level <= 6 else { return nil }
        let index = line.index(line.startIndex, offsetBy: level)
        guard index < line.endIndex, line[index] == " " else { return nil }
        let text = String(line[line.index(after: index)...]).trimmingCharacters(in: .whitespaces)
        return (level, text.isEmpty ? line : text)
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let trimmed = line.replacingOccurrences(of: " ", with: "")
        return trimmed == "---" || trimmed == "***" || trimmed == "___"
    }

    private static func parseBlockquote(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(">") else { return nil }
        var content = trimmed
        content.removeFirst()
        if content.hasPrefix(" ") { content.removeFirst() }
        return content.trimmingCharacters(in: .whitespaces)
    }

    private static func parseListItem(from line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            let content = line.dropFirst(2)
            return "- " + content
        }

        if let dotIndex = line.firstIndex(of: ".") {
            let numberPart = line[..<dotIndex]
            if !numberPart.isEmpty, numberPart.allSatisfy({ $0.isNumber }) {
                let rest = line[line.index(after: dotIndex)...]
                if rest.hasPrefix(" ") {
                    let content = rest.dropFirst()
                    return "\(numberPart). " + content
                }
            }
        }

        return nil
    }

    private static func headingFont(level: Int) -> NSFont {
        switch level {
        case 1: return NSFont.systemFont(ofSize: 16, weight: .bold)
        case 2: return NSFont.systemFont(ofSize: 15, weight: .semibold)
        case 3: return NSFont.systemFont(ofSize: 14, weight: .semibold)
        case 4: return NSFont.systemFont(ofSize: 13, weight: .semibold)
        case 5: return NSFont.systemFont(ofSize: 13, weight: .medium)
        default: return NSFont.systemFont(ofSize: 13, weight: .regular)
        }
    }

    private static func headingSpacing(level: Int) -> CGFloat {
        switch level {
        case 1: return 4
        case 2: return 3
        default: return 2
        }
    }

    private static func italicFont(base: NSFont) -> NSFont {
        NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }

    private static func paragraphStyle(
        spacingAfter: CGFloat = 0,
        headIndent: CGFloat = 0,
        firstLineHeadIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = spacingAfter
        style.headIndent = headIndent
        style.firstLineHeadIndent = firstLineHeadIndent
        return style
    }

    private static func append(
        _ line: NSAttributedString,
        to output: NSMutableAttributedString,
        paragraphStyle: NSParagraphStyle
    ) {
        let mutable = NSMutableAttributedString(attributedString: line)
        let full = NSRange(location: 0, length: mutable.length)
        mutable.addAttribute(.paragraphStyle, value: paragraphStyle, range: full)
        output.append(mutable)
        output.append(NSAttributedString(string: "\n"))
    }

}
