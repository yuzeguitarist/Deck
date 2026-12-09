// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum MarkdownPreviewRenderer {
    // Rendering is linear (~0.5 ms per 1K characters, off the main thread) and the
    // views lay out lazily, so previews keep up to 1M characters.
    nonisolated static let defaultMaxLength = 1_000_000
    nonisolated static let fileReadLimitBytes = 3 * 1024 * 1024
    nonisolated static let copyPlainTextMaxLength = 2_000_000
    nonisolated static let copyPlainTextFileReadLimitBytes = 2 * 1024 * 1024
    nonisolated static let maxRenderableInlineTextCharacters = 8_192
    nonisolated static let maxRenderableUnbrokenRunCharacters = 768

    nonisolated(unsafe) static let baseFont = NSFont.systemFont(ofSize: 13)
    nonisolated(unsafe) private static let secondaryFont = NSFont.systemFont(ofSize: 13)
    nonisolated(unsafe) private static let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    nonisolated static func render(
        _ text: String,
        maxLength: Int = defaultMaxLength,
        forceTruncated: Bool = false,
        preferInteractiveTables: Bool = false
    ) -> MarkdownPreviewRenderResult {
        let prepared = preparedContent(text, maxLength: maxLength, forceTruncated: forceTruncated)
        let content = prepared.content
        let isTruncated = prepared.isTruncated
        let containsLaTeX = LaTeXPreviewRenderer.containsLaTeX(content)

        let document = renderDocument(content, includeTableFallback: !preferInteractiveTables || containsLaTeX)
        return MarkdownPreviewRenderResult(
            attributedContent: document.attributedContent,
            isTruncated: isTruncated,
            blocks: lazyDisplayBlocks(document.blocks),
            containsLaTeX: containsLaTeX
        )
    }

    /// Target size of one text piece in the block list. Each piece is laid out only
    /// when it scrolls into view, instead of one Text holding the whole document.
    nonisolated static let lazyTextPieceLength = 3_000

    /// Drops whitespace-only text blocks and splits long text blocks at line breaks.
    /// Stacking two Texts split at a newline with zero spacing has the same height
    /// as the single Text, so the visible result is unchanged.
    nonisolated static func lazyDisplayBlocks(_ blocks: [MarkdownPreviewBlock]) -> [MarkdownPreviewBlock] {
        var result: [MarkdownPreviewBlock] = []
        result.reserveCapacity(blocks.count)
        var nextID = 0
        for block in blocks {
            guard case .text(let text) = block.content else {
                result.append(MarkdownPreviewBlock(id: nextID, content: block.content))
                nextID += 1
                continue
            }
            let string = text.string as NSString
            guard string.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted).location != NSNotFound else {
                continue
            }
            var start = 0
            var isContinuation = false
            while start < string.length {
                var end = string.length
                if string.length - start > lazyTextPieceLength * 2 {
                    let searchStart = start + lazyTextPieceLength
                    let newline = string.range(of: "\n", options: [], range: NSRange(location: searchStart, length: string.length - searchStart))
                    if newline.location != NSNotFound { end = newline.location }
                }
                var piece = MarkdownPreviewBlock(
                    id: nextID,
                    content: .text(text.attributedSubstring(from: NSRange(location: start, length: end - start)))
                )
                piece.isContinuation = isContinuation
                result.append(piece)
                nextID += 1
                isContinuation = true
                start = end + 1
            }
        }
        return result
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

    private struct RenderedDocument: @unchecked Sendable {
        nonisolated(unsafe) let attributedContent: NSAttributedString
        nonisolated let blocks: [MarkdownPreviewBlock]
    }

    private nonisolated static func renderDocument(
        _ text: String,
        includeTableFallback: Bool
    ) -> RenderedDocument {
        let output = NSMutableAttributedString()
        let shouldCollectBlocks = text.contains("|") && text.contains("---")
        let currentTextBlock = shouldCollectBlocks ? NSMutableAttributedString() : nil
        var blocks: [MarkdownPreviewBlock] = []
        var nextBlockID = 0
        let lines = text.components(separatedBy: "\n")
        var codeFence: MarkdownCodeFence?
        var styledFence: (language: SmartTextService.CodeLanguage, documentStart: Int, blockStart: Int?, text: String)?
        let codeParagraphStyle = paragraphStyle(spacingAfter: 0, headIndent: 10, firstLineHeadIndent: 10)
        var lineIndex = 0
        var activeBlockquoteGroupID: Int?
        var nextBlockquoteGroupID = 0

        func resetBlockquoteGroup() {
            activeBlockquoteGroupID = nil
        }

        func currentBlockquoteGroupID() -> Int {
            if let activeBlockquoteGroupID {
                return activeBlockquoteGroupID
            }
            let groupID = nextBlockquoteGroupID
            nextBlockquoteGroupID += 1
            activeBlockquoteGroupID = groupID
            return groupID
        }

        func appendLineToOutputs(_ line: NSAttributedString, paragraphStyle: NSParagraphStyle) {
            appendLine(line, to: output, paragraphStyle: paragraphStyle)
            if let currentTextBlock {
                appendLine(line, to: currentTextBlock, paragraphStyle: paragraphStyle)
            }
        }

        func appendBlankToOutputs() {
            appendBlankLine(to: output)
            if let currentTextBlock {
                appendBlankLine(to: currentTextBlock)
            }
        }

        func appendCodeLineToOutputs(_ rawLine: String) {
            let line = attributedString(
                rawLine.isEmpty ? " " : rawLine,
                font: codeFont,
                color: NSColor.labelColor,
                backgroundColor: NSColor.textBackgroundColor.withAlphaComponent(0.45)
            )
            appendLineToOutputs(line, paragraphStyle: codeParagraphStyle)
            styledFence?.text.append(line.string)
            styledFence?.text.append("\n")
        }

        func finishCodeFence() {
            guard let fence = styledFence else { return }
            styledFence = nil
            guard !Task.isCancelled else { return }
            // Scan the visible fence as a whole so comments and strings may span lines.
            SmartTextService.shared.enumerateSyntaxColors(in: fence.text, language: fence.language) { range, color in
                output.addAttribute(.foregroundColor, value: color, range: NSRange(
                    location: fence.documentStart + range.location, length: range.length
                ))
                if let blockStart = fence.blockStart, let currentTextBlock {
                    currentTextBlock.addAttribute(.foregroundColor, value: color, range: NSRange(
                        location: blockStart + range.location, length: range.length
                    ))
                }
            }
        }

        func flushTextBlock() {
            guard let currentTextBlock, currentTextBlock.length > 0 else { return }
            trimBlockEdges(currentTextBlock)
            guard currentTextBlock.length > 0 else {
                currentTextBlock.setAttributedString(NSAttributedString(string: ""))
                return
            }
            let snapshot = NSAttributedString(attributedString: currentTextBlock)
            blocks.append(MarkdownPreviewBlock(id: nextBlockID, content: .text(snapshot)))
            nextBlockID += 1
            currentTextBlock.setAttributedString(NSAttributedString(string: ""))
        }

        func trimBlockEdges(_ attributedText: NSMutableAttributedString) {
            let whitespace = CharacterSet.whitespacesAndNewlines

            while attributedText.length > 0 {
                let firstCharacter = (attributedText.string as NSString).substring(with: NSRange(location: 0, length: 1))
                guard firstCharacter.rangeOfCharacter(from: whitespace.inverted) == nil else { break }
                attributedText.deleteCharacters(in: NSRange(location: 0, length: 1))
            }

            while attributedText.length > 0 {
                let lastCharacter = (attributedText.string as NSString).substring(with: NSRange(location: attributedText.length - 1, length: 1))
                guard lastCharacter.rangeOfCharacter(from: whitespace.inverted) == nil else { break }
                attributedText.deleteCharacters(in: NSRange(location: attributedText.length - 1, length: 1))
            }
        }

        while lineIndex < lines.count {
            if Task.isCancelled { break }

            let rawLine = lines[lineIndex]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let fence = codeFence {
                resetBlockquoteGroup()
                if fence.closes(on: trimmed) {
                    finishCodeFence()
                    codeFence = nil
                } else {
                    appendCodeLineToOutputs(rawLine)
                }
                lineIndex += 1
                continue
            }

            if let fence = MarkdownCodeFence(opening: trimmed) {
                resetBlockquoteGroup()
                codeFence = fence
                if let language = fencedCodeLanguage(from: fence.info) {
                    styledFence = (language, output.length, currentTextBlock?.length, "")
                }
                lineIndex += 1
                continue
            }

            if trimmed.isEmpty {
                resetBlockquoteGroup()
                appendBlankToOutputs()
                lineIndex += 1
                continue
            }

            if let displayMath = LaTeXPreviewRenderer.parseDisplayMathBlock(lines: lines, startIndex: lineIndex) {
                resetBlockquoteGroup()
                let line = LaTeXPreviewRenderer.renderDisplayMath(
                    displayMath.expression,
                    baseFont: baseFont,
                    color: NSColor.labelColor
                )
                appendLineToOutputs(
                    line,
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
                resetBlockquoteGroup()
                let line = LaTeXPreviewRenderer.renderDisplayMath(
                    standaloneMath,
                    baseFont: baseFont,
                    color: NSColor.labelColor
                )
                appendLineToOutputs(
                    line,
                    paragraphStyle: paragraphStyle(
                        spacingBefore: 4,
                        spacingAfter: 6,
                        alignment: .center
                    )
                )
                lineIndex += 1
                continue
            }

            if shouldCollectBlocks,
               let table = parseTableBlock(lines: lines, startIndex: lineIndex) {
                resetBlockquoteGroup()
                flushTextBlock()
                if includeTableFallback {
                    output.append(renderTableFallback(table))
                }
                blocks.append(MarkdownPreviewBlock(id: nextBlockID, content: .table(table)))
                nextBlockID += 1
                lineIndex += table.sourceLineCount
                continue
            }

            if shouldCollectBlocks, MarkdownLine.isRule(trimmed) {
                resetBlockquoteGroup()
                flushTextBlock()
                output.append(renderHorizontalRuleFallback())
                blocks.append(MarkdownPreviewBlock(id: nextBlockID, content: .separator))
                nextBlockID += 1
                lineIndex += 1
                continue
            }

            if let heading = MarkdownLine.heading(trimmed) {
                resetBlockquoteGroup()
                let font = headingFont(level: heading.level)
                let line = renderInline(
                    heading.text,
                    baseFont: font,
                    color: NSColor.labelColor
                )
                appendLineToOutputs(
                    line,
                    paragraphStyle: paragraphStyle(spacingAfter: headingSpacing(level: heading.level))
                )
                lineIndex += 1
                continue
            }

            if MarkdownLine.isRule(trimmed) {
                resetBlockquoteGroup()
                let rule = NSAttributedString(
                    string: String(repeating: "─", count: 180),
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                        .foregroundColor: NSColor.separatorColor
                    ]
                )
                appendLineToOutputs(
                    rule,
                    paragraphStyle: paragraphStyle(
                        spacingBefore: 2,
                        spacingAfter: 6,
                        lineBreakMode: .byClipping
                    )
                )
                lineIndex += 1
                continue
            }

            if let quote = MarkdownLine.quote(rawLine)?.trimmingCharacters(in: .whitespaces) {
                _ = currentBlockquoteGroupID()
                let line = renderInline(
                    quote,
                    baseFont: italicFont(base: secondaryFont),
                    color: NSColor.secondaryLabelColor
                )
                appendLineToOutputs(
                    line,
                    paragraphStyle: paragraphStyle(spacingAfter: 2)
                )
                lineIndex += 1
                continue
            }

            if activeBlockquoteGroupID != nil,
               isLazyBlockquoteContinuation(rawLine) {
                let line = renderInline(
                    rawLine.trimmingCharacters(in: .whitespaces),
                    baseFont: italicFont(base: secondaryFont),
                    color: NSColor.secondaryLabelColor
                )
                appendLineToOutputs(
                    line,
                    paragraphStyle: paragraphStyle(spacingAfter: 2)
                )
                lineIndex += 1
                continue
            }

            resetBlockquoteGroup()

            if let item = MarkdownLine.item(rawLine) {
                let indent = CGFloat(item.column) * 5
                let line = renderInline(
                    listPrefix(of: item) + item.text,
                    baseFont: baseFont,
                    color: NSColor.labelColor
                )
                appendLineToOutputs(
                    line,
                    paragraphStyle: paragraphStyle(
                        spacingAfter: 1,
                        headIndent: indent + 18,
                        firstLineHeadIndent: indent
                    )
                )
                lineIndex += 1
                continue
            }

            let line = renderInline(rawLine, baseFont: baseFont, color: NSColor.labelColor)
            appendLineToOutputs(line, paragraphStyle: paragraphStyle(spacingAfter: 2))
            lineIndex += 1
        }

        finishCodeFence()
        flushTextBlock()
        return RenderedDocument(attributedContent: output, blocks: blocks)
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

    private nonisolated static func renderHorizontalRuleFallback() -> NSAttributedString {
        let rule = NSAttributedString(
            string: String(repeating: "─", count: 180),
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.separatorColor
            ]
        )
        let output = NSMutableAttributedString()
        appendLine(
            rule,
            to: output,
            paragraphStyle: paragraphStyle(
                spacingBefore: 2,
                spacingAfter: 6,
                lineBreakMode: .byClipping
            )
        )
        return output
    }

    private nonisolated static func appendBlankLine(to output: NSMutableAttributedString) {
        output.append(NSAttributedString(string: "\n", attributes: [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle()
        ]))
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
        style.lineSpacing = 1.5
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
        case 1: return 8
        case 2: return 6
        case 3: return 4
        default: return 3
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
