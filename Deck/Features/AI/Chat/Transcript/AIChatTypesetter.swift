// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Sets the text of an answer: one attributed string for each paragraph, heading, list item and
/// quote. Code and tables are views of their own.
enum AIChatTypesetter {
    static let bodySize: CGFloat = 14
    nonisolated static let bodyLine: CGFloat = 22
    /// How far each level of a list moves its text in, and the room between a marker and its text.
    static let listStep: CGFloat = 26
    static let markerGap: CGFloat = 7
    nonisolated static let quoteStep: CGFloat = 16

    private struct InternedFontKey: Hashable {
        let name: String
        let pointSize: CGFloat
        let traits: UInt32
        let m11: CGFloat
        let m12: CGFloat
        let m21: CGFloat
        let m22: CGFloat
        let tX: CGFloat
        let tY: CGFloat
    }

    private static var internedFonts: [InternedFontKey: NSFont] = [:]

    /// Returns a canonical `NSFont` instance for the given font metrics so `UIFoundation`
    /// shares a single `_glyphAdvancementCache` across every prose run and table cell.
    static func internFont(_ font: NSFont) -> NSFont {
        let t = font.textTransform
        let key = InternedFontKey(
            name: font.fontName,
            pointSize: font.pointSize,
            traits: font.fontDescriptor.symbolicTraits.rawValue,
            m11: t.m11, m12: t.m12, m21: t.m21, m22: t.m22, tX: t.tX, tY: t.tY
        )
        if let cached = internedFonts[key] { return cached }
        internedFonts[key] = font
        return font
    }

    /// Resolves CJK/fallback fonts before any `NSTextTableBlock` attaches and interns each
    /// resolved `NSFont` (avoids macOS 27's per-cell `.PingFangUITextSC` cache duplication).
    static func internResolvedFonts(in text: NSMutableAttributedString) {
        let full = NSRange(location: 0, length: text.length)
        guard full.length > 0 else { return }
        text.fixFontAttribute(in: full)
        text.enumerateAttribute(.font, in: full, options: []) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let canonical = internFont(font)
            if canonical !== font {
                text.addAttribute(.font, value: canonical, range: range)
            }
        }
    }

    private struct Style {
        var size = bodySize
        var weight = NSFont.Weight.regular
        var line = bodyLine
        var color = AIChatColors.ink

        var font: NSFont { .systemFont(ofSize: size, weight: weight) }
    }

    /// - Parameter previous: The block above it in the same text, which the space between them depends on.
    static func text(_ block: MarkdownBlock, after previous: MarkdownBlock?, isUnfinished: Bool) -> NSAttributedString {
        var style = Style()
        if block.quoteDepth > 0 { style.color = AIChatColors.quote }
        let indent = CGFloat(block.listDepth) * listStep + CGFloat(block.quoteDepth) * quoteStep
        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = indent
        paragraph.firstLineHeadIndent = indent
        paragraph.lineBreakStrategy = .standard
        paragraph.paragraphSpacingBefore = previous.map { space(above: block, after: $0) } ?? 0

        let output = NSMutableAttributedString()
        switch block.content {
        case .paragraph(let text):
            append(text, style: style, isUnfinished: isUnfinished, to: output)
        case .heading(let level, let text):
            (style.size, style.line) = switch level {
            case 1: (19, 27)
            case 2: (17, 25)
            case 3: (15, 23)
            default: (bodySize, bodyLine)
            }
            style.weight = .semibold
            append(text, style: style, isUnfinished: isUnfinished, to: output)
        case .item(let marker, let text):
            let start = CGFloat(block.listDepth - 1) * listStep + CGFloat(block.quoteDepth) * quoteStep
            paragraph.firstLineHeadIndent = start
            paragraph.tabStops = [
                NSTextTab(textAlignment: .right, location: indent - markerGap),
                NSTextTab(textAlignment: .left, location: indent)
            ]
            output.append(self.marker(marker, depth: block.listDepth, style: style))
            append(text, style: style, isUnfinished: isUnfinished, to: output)
        case .math(let formula):
            paragraph.alignment = .center
            output.append(LaTeXPreviewRenderer.renderDisplayMath(formula, baseFont: style.font, color: style.color))
            // A formula can be taller than a line of text.
            output.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: output.length))
            return output
        case .rule:
            output.append(NSAttributedString(string: "\u{A0}", attributes: [.font: style.font, .aiChatRule: true]))
        case .code, .table:
            break
        }
        paragraph.minimumLineHeight = style.line
        paragraph.maximumLineHeight = style.line
        let range = NSRange(location: 0, length: output.length)
        output.addAttributes([.paragraphStyle: paragraph, .aiChatBaseline: baseline(of: style.font, line: style.line)], range: range)
        if block.quoteDepth > 0 { output.addAttribute(.aiChatQuote, value: block.quoteDepth, range: range) }
        internResolvedFonts(in: output)
        return output
    }

    /// A message as it was written.
    static func plain(_ text: String) -> NSAttributedString {
        let style = Style()
        return plain(text, font: style.font, line: style.line, color: style.color)
    }

    /// What a tool got and gave.
    static func output(_ text: String) -> NSAttributedString {
        plain(text, font: .monospacedSystemFont(ofSize: 11.5, weight: .regular), line: 17, color: AIChatColors.secondaryInk)
    }

    private static func plain(_ text: String, font: NSFont, line: CGFloat, color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        return NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph, .aiChatBaseline: baseline(of: font, line: line)
        ])
    }

    // MARK: - Tables

    private static let cellLine: CGFloat = 20
    static let cellBaseline = baseline(of: .systemFont(ofSize: 13), line: cellLine)

    static func cell(_ text: String, isHeader: Bool, isUnfinished: Bool) -> NSAttributedString {
        let output = NSMutableAttributedString()
        append(text, style: Style(size: 13, weight: isHeader ? .semibold : .regular, line: cellLine), isUnfinished: isUnfinished, to: output)
        internResolvedFonts(in: output)
        return output
    }

    static var cellStyle: NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakStrategy = .standard
        style.minimumLineHeight = cellLine
        style.maximumLineHeight = cellLine
        return style
    }

    // MARK: - Parts

    private static func append(_ text: String, style: Style, isUnfinished: Bool, to output: NSMutableAttributedString) {
        for run in MarkdownInline.runs(in: text, linksAddresses: true, isUnfinished: isUnfinished) {
            guard !run.isMath else {
                output.append(LaTeXPreviewRenderer.renderInlineMath(run.text, baseFont: style.font, color: style.color))
                continue
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font(for: run.traits, style: style), .foregroundColor: style.color]
            // Chinese, Japanese and Korean have no italics of their own.
            if run.traits.contains(.emphasis), !run.traits.contains(.code), run.text.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) {
                attributes[.font] = font(for: run.traits.subtracting(.emphasis), style: style)
                attributes[.obliqueness] = 0.18
            }
            if run.traits.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.traits.contains(.code) {
                attributes[.backgroundColor] = AIChatColors.inlineCode
                // Room for the ends of the plate behind the code.
                if output.length > 0 {
                    output.addAttribute(.kern, value: 3.5, range: NSRange(location: output.length - 1, length: 1))
                }
            }
            if let link = run.link, let address = MarkdownInline.address(of: link) {
                attributes[.link] = address
                attributes[.toolTip] = link
            }
            // A line break inside a paragraph is not the end of it.
            let piece = NSMutableAttributedString(string: run.text.replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: attributes)
            if run.traits.contains(.code), piece.length > 0 {
                piece.addAttribute(.kern, value: 3.5, range: NSRange(location: piece.length - 1, length: 1))
            }
            output.append(piece)
        }
    }

    private static func font(for traits: MarkdownInline.Traits, style: Style) -> NSFont {
        let weight = traits.contains(.strong) ? NSFont.Weight.semibold : style.weight
        let font = traits.contains(.code)
            ? NSFont.monospacedSystemFont(ofSize: style.size - 1.5, weight: weight)
            : NSFont.systemFont(ofSize: style.size, weight: weight)
        return traits.contains(.emphasis) ? MarkdownPreviewRenderer.italicFont(base: font) : font
    }

    private static func marker(_ marker: MarkdownBlock.Marker, depth: Int, style: Style) -> NSAttributedString {
        let (shown, source): (NSAttributedString, String) = switch marker {
        case .bullet: (NSAttributedString(string: ["•", "◦", "▪︎"][(depth - 1) % 3]), "- ")
        case .number(let number): (NSAttributedString(string: "\(number)."), "\(number). ")
        case .task(let isChecked): (NSAttributedString(attachment: isChecked ? checkedBox : emptyBox), isChecked ? "- [x] " : "- [ ] ")
        }
        let output = NSMutableAttributedString(string: "\t")
        output.append(shown)
        output.append(NSAttributedString(string: "\t"))
        output.addAttributes([
            .font: NSFont.monospacedDigitSystemFont(ofSize: style.size - 0.5, weight: style.weight),
            .foregroundColor: AIChatColors.secondaryInk,
            .aiChatMarker: String(repeating: "  ", count: depth - 1) + source
        ], range: NSRange(location: 0, length: output.length))
        return output
    }

    private static let checkedBox = box("checkmark.square", NSLocalizedString("已完成", comment: "AI chat: a task that is done, for VoiceOver"))
    private static let emptyBox = box("square", NSLocalizedString("未完成", comment: "AI chat: a task that is not done, for VoiceOver"))

    private static func box(_ symbol: String, _ description: String) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        let shape = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular).applying(.init(paletteColors: [AIChatColors.secondaryInk]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?.withSymbolConfiguration(shape) else { return attachment }
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -2.5, width: image.size.width, height: image.size.height)
        return attachment
    }

    /// Where text of `font` stands in a line of height `line`: its capitals and Chinese characters in
    /// the middle, the same in every line, whatever other fonts are in it.
    private static func baseline(of font: NSFont, line: CGFloat) -> CGFloat {
        ((line - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
    }

    private static func space(above block: MarkdownBlock, after previous: MarkdownBlock) -> CGFloat {
        switch (previous.content, block.content) {
        case (_, .heading(let level, _)): return level <= 2 ? 20 : 16
        case (.heading, _): return 6
        case (.item, .item): return block.isSpaced ? 8 : 3
        case (.rule, _), (_, .rule): return 6
        case (.item, .paragraph) where block.listDepth > 0: return 6
        default: return 10
        }
    }
}

nonisolated extension NSAttributedString.Key {
    /// Distance from the top of a line to its baseline.
    static let aiChatBaseline = NSAttributedString.Key("aiChatBaseline")
    /// How many quotes the text is in.
    static let aiChatQuote = NSAttributedString.Key("aiChatQuote")
    /// Stands for a horizontal rule.
    static let aiChatRule = NSAttributedString.Key("aiChatRule")
    /// The marker of a list item as Markdown writes it, which is how it is copied.
    static let aiChatMarker = NSAttributedString.Key("aiChatMarker")
}
