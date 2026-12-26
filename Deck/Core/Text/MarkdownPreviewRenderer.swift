// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum MarkdownPreviewRenderer {
    // Rendering is linear (~0.5 ms per 1K characters) and a text view lays out what is in sight first,
    // so previews keep up to 1M characters.
    nonisolated static let defaultMaxLength = 1_000_000
    nonisolated static let fileReadLimitBytes = 3 * 1024 * 1024
    nonisolated static let copyPlainTextMaxLength = 2_000_000
    nonisolated static let copyPlainTextFileReadLimitBytes = 2 * 1024 * 1024
    nonisolated static let maxRenderableInlineTextCharacters = 8_192
    nonisolated static let maxRenderableUnbrokenRunCharacters = 768

    private nonisolated static let lineSpacing: CGFloat = 2.5
    nonisolated(unsafe) static let baseFont = NSFont.systemFont(ofSize: 13)
    nonisolated(unsafe) private static let secondaryFont = NSFont.systemFont(ofSize: 13)
    nonisolated(unsafe) private static let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    /// `tableColumns` is how many columns of a table have room beside each other.
    nonisolated static func render(
        _ text: String,
        maxLength: Int = defaultMaxLength,
        tableColumns: Int = 6,
        forceTruncated: Bool = false
    ) -> MarkdownPreviewRenderResult {
        let prepared = preparedContent(text, maxLength: maxLength, forceTruncated: forceTruncated)
        return MarkdownPreviewRenderResult(
            attributedContent: renderDocument(prepared.content, tableColumns: tableColumns),
            isTruncated: prepared.isTruncated
        )
    }

    nonisolated static func plainText(
        _ text: String,
        maxLength: Int = copyPlainTextMaxLength
    ) -> String {
        let prepared = preparedContent(text, maxLength: maxLength)
        return renderPlainTextDocument(prepared.content)
    }

    nonisolated static func readMarkdownFileText(
        atPath path: String,
        maxBytes: Int = fileReadLimitBytes
    ) -> String? {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
        guard values?.isRegularFile == true else {
            return nil
        }

        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let safeMaxBytes = max(1, maxBytes)
            let data = try handle.read(upToCount: safeMaxBytes) ?? Data()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    private nonisolated static func normalizeLineEndings(_ text: String) -> String {
        guard text.range(of: "\r") != nil else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private nonisolated static func preparedContent(
        _ text: String,
        maxLength: Int,
        forceTruncated: Bool = false
    ) -> (content: String, isTruncated: Bool) {
        var content = normalizeLineEndings(text)
        var isTruncated = forceTruncated

        if content.utf16.count > maxLength {
            let prefix = content.prefix(maxLength)
            if prefix.endIndex != content.endIndex {
                content = String(prefix)
                isTruncated = true
            }
        }

        if isTruncated {
            let suffix = content.hasSuffix("\n") ? "\n…" : "\n\n…"
            content += suffix
        }

        return (content, isTruncated)
    }

    private nonisolated static func renderDocument(_ text: String, tableColumns: Int) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let mayHaveTables = text.contains("|") && text.contains("---")
        let lines = text.components(separatedBy: "\n")
        var codeFence: MarkdownCodeFence?
        var codeStyle = NSParagraphStyle.default
        var styledFence: (language: SmartTextService.CodeLanguage, start: Int, text: String)?
        var quoteStyle = NSParagraphStyle.default
        var lineIndex = 0
        var isInBlockquote = false

        func enterBlockquote() {
            guard !isInBlockquote else { return }
            isInBlockquote = true
            quoteStyle = blockStyle(quoteBlock(), spacingAfter: 2)
        }

        func appendCodeLine(_ rawLine: String) {
            let line = attributedString(rawLine.isEmpty ? " " : rawLine, font: codeFont, color: NSColor.labelColor)
            appendLine(line, to: output, paragraphStyle: codeStyle)
            styledFence?.text.append(line.string)
            styledFence?.text.append("\n")
        }

        func finishCodeFence() {
            guard let fence = styledFence else { return }
            styledFence = nil
            guard !Task.isCancelled else { return }
            // Scan the visible fence as a whole so comments and strings may span lines.
            SmartTextService.shared.enumerateSyntaxColors(in: fence.text, language: fence.language) { range, color in
                output.addAttribute(.foregroundColor, value: color, range: NSRange(location: fence.start + range.location, length: range.length))
            }
        }

        while lineIndex < lines.count {
            if Task.isCancelled { break }

            let rawLine = lines[lineIndex]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let fence = codeFence {
                isInBlockquote = false
                if fence.closes(on: trimmed) {
                    finishCodeFence()
                    codeFence = nil
                } else {
                    appendCodeLine(rawLine)
                }
                lineIndex += 1
                continue
            }

            if let fence = MarkdownCodeFence(opening: trimmed) {
                isInBlockquote = false
                codeFence = fence
                codeStyle = blockStyle(codeBlock())
                if let language = fencedCodeLanguage(from: fence.info) {
                    styledFence = (language, output.length, "")
                }
                lineIndex += 1
                continue
            }

            if trimmed.isEmpty {
                isInBlockquote = false
                appendBlankLine(to: output)
                lineIndex += 1
                continue
            }

            if let displayMath = LaTeXPreviewRenderer.parseDisplayMathBlock(lines: lines, startIndex: lineIndex) {
                isInBlockquote = false
                let line = LaTeXPreviewRenderer.renderDisplayMath(
                    displayMath.expression,
                    baseFont: baseFont,
                    color: NSColor.labelColor
                )
                appendLine(
                    line,
                    to: output,
                    paragraphStyle: paragraphStyle(
                        spacingBefore: 4,
                        spacingAfter: 6,
                        alignment: .center
                    )
                )
                lineIndex += displayMath.sourceLineCount
                continue
            }

            if let standaloneMath = LaTeXPreviewRenderer.parseStandaloneMathLine(rawLine) {
                isInBlockquote = false
                let line = LaTeXPreviewRenderer.renderDisplayMath(
                    standaloneMath,
                    baseFont: baseFont,
                    color: NSColor.labelColor
                )
                appendLine(
                    line,
                    to: output,
                    paragraphStyle: paragraphStyle(
                        spacingBefore: 4,
                        spacingAfter: 6,
                        alignment: .center
                    )
                )
                lineIndex += 1
                continue
            }

            if mayHaveTables,
               let table = parseTableBlock(lines: lines, startIndex: lineIndex) {
                isInBlockquote = false
                output.append(renderTable(table, room: tableColumns))
                lineIndex += table.sourceLineCount
                continue
            }

            if let heading = MarkdownLine.heading(trimmed) {
                isInBlockquote = false
                let font = headingFont(level: heading.level)
                let line = renderInline(
                    heading.text,
                    baseFont: font,
                    color: NSColor.labelColor
                )
                appendLine(
                    line,
                    to: output,
                    paragraphStyle: paragraphStyle(
                        spacingBefore: output.length == 0 ? 0 : headingSpacing(level: heading.level),
                        spacingAfter: headingSpacing(level: heading.level) / 2
                    )
                )
                lineIndex += 1
                continue
            }

            if MarkdownLine.isRule(trimmed) {
                isInBlockquote = false
                output.append(renderRule())
                lineIndex += 1
                continue
            }

            if let quote = MarkdownLine.quote(rawLine)?.trimmingCharacters(in: .whitespaces) {
                enterBlockquote()
                let line = renderInline(
                    quote,
                    baseFont: secondaryFont,
                    color: NSColor.secondaryLabelColor
                )
                appendLine(line, to: output, paragraphStyle: quoteStyle)
                lineIndex += 1
                continue
            }

            if isInBlockquote,
               isLazyBlockquoteContinuation(rawLine) {
                let line = renderInline(
                    rawLine.trimmingCharacters(in: .whitespaces),
                    baseFont: secondaryFont,
                    color: NSColor.secondaryLabelColor
                )
                appendLine(line, to: output, paragraphStyle: quoteStyle)
                lineIndex += 1
                continue
            }

            isInBlockquote = false

            if let item = MarkdownLine.item(rawLine) {
                let marker = listPrefix(of: item).trimmingCharacters(in: .whitespaces)
                let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                    .font: item.number != nil ? listNumberFont : item.isChecked == nil ? bulletFont : baseFont,
                    .foregroundColor: item.number == nil && item.isChecked == nil ? NSColor.secondaryLabelColor : NSColor.labelColor,
                ])
                line.append(renderInline(item.text, baseFont: baseFont, color: NSColor.labelColor))
                appendLine(line, to: output, paragraphStyle: listStyle(for: item))
                lineIndex += 1
                continue
            }

            let line = renderInline(rawLine, baseFont: baseFont, color: NSColor.labelColor)
            appendLine(line, to: output, paragraphStyle: paragraphStyle(spacingAfter: 2))
            lineIndex += 1
        }

        finishCodeFence()
        return output
    }

    private nonisolated static func renderPlainTextDocument(_ text: String) -> String {
        let shouldParseTables = text.contains("|") && text.contains("---")
        let lines = text.components(separatedBy: "\n")
        var output = String()
        output.reserveCapacity(text.count + lines.count)
        var codeFence: MarkdownCodeFence?
        var lineIndex = 0
        var isInBlockquoteGroup = false

        func appendLine(_ line: String) {
            output.append(line)
            output.append("\n")
        }

        func resetBlockquoteGroup() {
            isInBlockquoteGroup = false
        }

        while lineIndex < lines.count {
            if Task.isCancelled { break }

            let rawLine = lines[lineIndex]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let fence = codeFence {
                resetBlockquoteGroup()
                if fence.closes(on: trimmed) {
                    codeFence = nil
                } else {
                    appendLine(rawLine)
                }
                lineIndex += 1
                continue
            }

            if let fence = MarkdownCodeFence(opening: trimmed) {
                resetBlockquoteGroup()
                codeFence = fence
                lineIndex += 1
                continue
            }

            if trimmed.isEmpty {
                resetBlockquoteGroup()
                appendLine("")
                lineIndex += 1
                continue
            }

            if let displayMath = LaTeXPreviewRenderer.parseDisplayMathBlock(lines: lines, startIndex: lineIndex) {
                resetBlockquoteGroup()
                appendLine(LaTeXPreviewRenderer.plainText(for: displayMath.expression))
                lineIndex += displayMath.sourceLineCount
                continue
            }

            if let standaloneMath = LaTeXPreviewRenderer.parseStandaloneMathLine(rawLine) {
                resetBlockquoteGroup()
                appendLine(LaTeXPreviewRenderer.plainText(for: standaloneMath))
                lineIndex += 1
                continue
            }

            if shouldParseTables,
               let table = parseTableBlock(lines: lines, startIndex: lineIndex) {
                resetBlockquoteGroup()
                appendPlainTableFallback(table, to: &output)
                lineIndex += table.sourceLineCount
                continue
            }

            if shouldParseTables, MarkdownLine.isRule(trimmed) {
                resetBlockquoteGroup()
                appendLine(String(repeating: "─", count: 180))
                lineIndex += 1
                continue
            }

            if let heading = MarkdownLine.heading(trimmed) {
                resetBlockquoteGroup()
                appendLine(renderInlinePlainText(heading.text))
                lineIndex += 1
                continue
            }

            if MarkdownLine.isRule(trimmed) {
                resetBlockquoteGroup()
                appendLine(String(repeating: "─", count: 180))
                lineIndex += 1
                continue
            }

            if let quote = MarkdownLine.quote(rawLine)?.trimmingCharacters(in: .whitespaces) {
                isInBlockquoteGroup = true
                appendLine(renderInlinePlainText(quote))
                lineIndex += 1
                continue
            }

            if isInBlockquoteGroup, isLazyBlockquoteContinuation(rawLine) {
                appendLine(renderInlinePlainText(rawLine.trimmingCharacters(in: .whitespaces)))
                lineIndex += 1
                continue
            }

            resetBlockquoteGroup()

            if let item = MarkdownLine.item(rawLine) {
                appendLine(listPrefix(of: item) + renderInlinePlainText(item.text))
                lineIndex += 1
                continue
            }

            appendLine(renderInlinePlainText(rawLine))
            lineIndex += 1
        }

        return output
    }

    private nonisolated static func isLazyBlockquoteContinuation(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              MarkdownLine.quote(line) == nil,
              MarkdownCodeFence(opening: trimmed) == nil,
              !MarkdownLine.isRule(trimmed),
              MarkdownLine.heading(trimmed) == nil,
              MarkdownLine.item(line) == nil else {
            return false
        }
        return true
    }

    private nonisolated static func listPrefix(of item: MarkdownLine.Item) -> String {
        if let number = item.number { return "\(number). " }
        guard let isChecked = item.isChecked else { return "• " }
        return isChecked ? "☑ " : "☐ "
    }

    /// A line as thin as a hair, as wide as the text.
    private nonisolated static func renderRule() -> NSAttributedString {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
        block.setBorderColor(hairline)
        let style = NSMutableParagraphStyle()
        style.textBlocks = [block]
        style.maximumLineHeight = 6
        style.paragraphSpacing = 8
        return NSAttributedString(string: "\u{00A0}\n", attributes: [
            .font: NSFont.systemFont(ofSize: 4), .foregroundColor: NSColor.clear, .paragraphStyle: style,
        ])
    }

    /// An empty line only sets paragraphs apart, and is lower than a line of text.
    private nonisolated static func appendBlankLine(to output: NSMutableAttributedString) {
        output.append(NSAttributedString(string: "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 7),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: blankStyle
        ]))
    }

    nonisolated(unsafe) private static let blankStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 8
        style.maximumLineHeight = 8
        return style
    }()

    // MARK: - Blocks

    nonisolated static let hairline = dynamicGray(0.13, darkOpacity: 0.18)

    nonisolated static func dynamicGray(_ lightOpacity: CGFloat, darkOpacity: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor.white.withAlphaComponent(darkOpacity) : NSColor.black.withAlphaComponent(lightOpacity)
        }
    }

    /// The lines of one block share it, so its background and its line at the side are drawn once.
    private nonisolated static func blockStyle(_ block: NSTextBlock, spacingAfter: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = spacingAfter
        style.textBlocks = [block]
        return style
    }

    private nonisolated static func codeBlock() -> NSTextBlock {
        let block = RoundedTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(10, type: .absoluteValueType, for: .padding)
        block.setWidth(4, type: .absoluteValueType, for: .margin, edge: .minY)
        block.setWidth(6, type: .absoluteValueType, for: .margin, edge: .maxY)
        block.backgroundColor = dynamicGray(0.045, darkOpacity: 0.07)
        return block
    }

    private nonisolated static func quoteBlock() -> NSTextBlock {
        let block = NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        block.setBorderColor(dynamicGray(0.16, darkOpacity: 0.24), for: .minX)
        block.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(4, type: .absoluteValueType, for: .margin, edge: .maxY)
        return block
    }

    // MARK: - Lists

    nonisolated(unsafe) private static let bulletFont = NSFont.systemFont(ofSize: 13, weight: .black)
    nonisolated(unsafe) private static let listNumberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)

    /// The text of an item begins at a tab stop, and every further line of it at the same place.
    private nonisolated static func listStyle(for item: MarkdownLine.Item) -> NSParagraphStyle {
        let indent = CGFloat(item.column) * 7
        // Numbers of one and of two digits leave their text at the same place.
        let digits = max(2, item.number.map { "\($0)".count } ?? 0)
        let text = indent + (item.number == nil ? 16 : CGFloat(digits) * 8.2 + 8)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = 3
        style.firstLineHeadIndent = indent
        style.headIndent = text
        style.tabStops = [NSTextTab(textAlignment: .left, location: text)]
        style.defaultTabInterval = 16
        return style
    }

    private nonisolated static func appendLine(
        _ line: NSAttributedString,
        to output: NSMutableAttributedString,
        paragraphStyle: NSParagraphStyle
    ) {
        let mutable = NSMutableAttributedString(attributedString: line)
        let fullRange = NSRange(location: 0, length: mutable.length)
        if fullRange.length > 0 {
            mutable.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)
        }
        output.append(mutable)
        output.append(NSAttributedString(string: "\n", attributes: [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]))
    }

    nonisolated static func paragraphStyle(
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 0,
        headIndent: CGFloat = 0,
        firstLineHeadIndent: CGFloat? = nil,
        lineBreakMode: NSLineBreakMode = .byWordWrapping,
        alignment: NSTextAlignment = .natural
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = lineBreakMode
        style.lineSpacing = lineSpacing
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        style.headIndent = headIndent
        style.firstLineHeadIndent = firstLineHeadIndent ?? headIndent
        style.alignment = alignment
        return style
    }

    /// Looking a system font up takes longer than rendering a short document, so each is looked up once.
    nonisolated(unsafe) private static let headingFonts: [NSFont] = [
        NSFont.systemFont(ofSize: 20, weight: .bold),
        NSFont.systemFont(ofSize: 17, weight: .semibold),
        NSFont.systemFont(ofSize: 15, weight: .semibold),
        NSFont.systemFont(ofSize: 14, weight: .semibold),
        NSFont.systemFont(ofSize: 13, weight: .semibold),
        NSFont.systemFont(ofSize: 13, weight: .medium),
    ]

    private nonisolated static func headingFont(level: Int) -> NSFont {
        (1...5).contains(level) ? headingFonts[level - 1] : headingFonts[5]
    }

    private nonisolated static func headingSpacing(level: Int) -> CGFloat {
        switch level {
        case 1: return 10
        case 2: return 9
        case 3: return 7
        default: return 5
        }
    }

    nonisolated static func fencedCodeLanguage(from info: some StringProtocol) -> SmartTextService.CodeLanguage? {
        guard let tag = info.split(maxSplits: 1, whereSeparator: \.isWhitespace).first?.lowercased() else {
            return nil
        }
        switch tag {
        case "c", "cc", "cxx": return .cpp
        case "csharp": return .csharp
        case "bash", "zsh", "fish", "shellscript": return .shell
        case "yml": return .yaml
        default:
            return SmartTextService.CodeLanguage.allCases.first {
                $0 != .unknown && ($0.rawValue.lowercased() == tag || $0.fileExtension == tag)
            }
        }
    }

    nonisolated static func italicFont(base: NSFont) -> NSFont {
        NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }
}

/// A block whose background has round corners.
nonisolated final class RoundedTextBlock: NSTextBlock {
    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
        guard let backgroundColor else { return }
        var box = frameRect
        box.origin.y += width(for: .margin, edge: .minY)
        box.size.height -= width(for: .margin, edge: .minY) + width(for: .margin, edge: .maxY)
        backgroundColor.setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
    }
}
