// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

struct MarkdownPreviewRenderResult: @unchecked Sendable {
    nonisolated(unsafe) let attributedContent: NSAttributedString
    nonisolated let isTruncated: Bool
    nonisolated let blocks: [MarkdownPreviewBlock]
    nonisolated let containsLaTeX: Bool

    nonisolated init(
        attributedContent: NSAttributedString,
        isTruncated: Bool,
        blocks: [MarkdownPreviewBlock] = [],
        containsLaTeX: Bool = false
    ) {
        self.attributedContent = attributedContent
        self.isTruncated = isTruncated
        self.blocks = blocks
        self.containsLaTeX = containsLaTeX
    }

    nonisolated var containsTables: Bool {
        blocks.contains { block in
            if case .table = block.content {
                return true
            }
            return false
        }
    }

}

struct MarkdownPreviewBlock: Identifiable, @unchecked Sendable {
    enum Content {
        case text(NSAttributedString)
        case separator
        case table(MarkdownPreviewTable)
    }

    nonisolated let id: Int
    nonisolated let content: Content
    /// True for the second and later pieces of a text block split by `lazyDisplayBlocks`;
    /// these stack with no spacing so the split is invisible.
    nonisolated var isContinuation = false
}

struct MarkdownPreviewTable: Identifiable, Sendable {
    nonisolated let id: Int
    nonisolated let headers: [String]
    nonisolated let alignments: [MarkdownTableAlignment]
    nonisolated let rows: [[String]]
    nonisolated let sourceLineCount: Int
    nonisolated let omittedRowCount: Int

    // The parser normalizes alignments and rows to the header's width.
    nonisolated var columnCount: Int { headers.count }

    nonisolated var bodyRowCount: Int {
        rows.count + omittedRowCount
    }

}

enum MarkdownTableLocalization {
    nonisolated static func additionalColumns(_ count: Int) -> String {
        String.localizedStringWithFormat(
            String(localized: "+%lld 列", comment: "Markdown table hidden columns label"),
            Int64(max(0, count))
        )
    }

    nonisolated static func omittedRows(_ count: Int) -> String {
        String.localizedStringWithFormat(
            String(localized: "已省略 %lld 行", comment: "Markdown table hidden rows label"),
            Int64(max(0, count))
        )
    }
}

enum MarkdownTableAlignment: Sendable {
    case leading
    case center
    case trailing
}

enum MarkdownPreviewRenderer {
    // Rendering is linear (~0.5 ms per 1K characters, off the main thread) and the
    // views lay out lazily, so previews keep up to 1M characters.
    nonisolated static let defaultMaxLength = 1_000_000
    nonisolated static let fileReadLimitBytes = 3 * 1024 * 1024
    nonisolated static let copyPlainTextMaxLength = 2_000_000
    nonisolated static let copyPlainTextFileReadLimitBytes = 2 * 1024 * 1024
    nonisolated private static let inlineLinkLabelScanLimit = 256
    nonisolated private static let inlineLinkTargetScanLimit = 2_048
    nonisolated private static let maxRenderableInlineTextCharacters = 8_192
    nonisolated private static let maxRenderableUnbrokenRunCharacters = 768

    nonisolated(unsafe) private static let baseFont = NSFont.systemFont(ofSize: 13)
    nonisolated(unsafe) private static let secondaryFont = NSFont.systemFont(ofSize: 13)
    nonisolated(unsafe) private static let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    nonisolated private static let inlineTriggerCharacters = CharacterSet(charactersIn: "*_`[]()!<~&$\\")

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

            if shouldCollectBlocks, isHorizontalRule(trimmed) {
                resetBlockquoteGroup()
                flushTextBlock()
                output.append(renderHorizontalRuleFallback())
                blocks.append(MarkdownPreviewBlock(id: nextBlockID, content: .separator))
                nextBlockID += 1
                lineIndex += 1
                continue
            }

            if let heading = parseHeading(from: trimmed) {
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

            if isHorizontalRule(trimmed) {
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

            if let quote = parseBlockquote(from: rawLine) {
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

            if let listItem = parseListItem(from: rawLine) {
                let prefix = listItem.isTask
                    ? (listItem.isChecked ? "☑ " : "☐ ")
                    : listItem.prefix
                let line = renderInline(
                    prefix + listItem.text,
                    baseFont: baseFont,
                    color: NSColor.labelColor
                )
                appendLineToOutputs(
                    line,
                    paragraphStyle: paragraphStyle(
                        spacingAfter: 1,
                        headIndent: listItem.indent + 18,
                        firstLineHeadIndent: listItem.indent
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

            if shouldParseTables, isHorizontalRule(trimmed) {
                resetBlockquoteGroup()
                appendLine(String(repeating: "─", count: 180))
                lineIndex += 1
                continue
            }

            if let heading = parseHeading(from: trimmed) {
                resetBlockquoteGroup()
                appendLine(renderInlinePlainText(heading.text))
                lineIndex += 1
                continue
            }

            if isHorizontalRule(trimmed) {
                resetBlockquoteGroup()
                appendLine(String(repeating: "─", count: 180))
                lineIndex += 1
                continue
            }

            if let quote = parseBlockquote(from: rawLine) {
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

            if let listItem = parseListItem(from: rawLine) {
                let prefix = listItem.isTask
                    ? (listItem.isChecked ? "☑ " : "☐ ")
                    : listItem.prefix
                appendLine(prefix + renderInlinePlainText(listItem.text))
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
              parseBlockquote(from: line) == nil,
              MarkdownCodeFence(opening: trimmed) == nil,
              !isHorizontalRule(trimmed),
              parseHeading(from: trimmed) == nil,
              parseListItem(from: line) == nil else {
            return false
        }
        return true
    }

    private nonisolated static func parseTableBlock(
        lines: [String],
        startIndex: Int
    ) -> MarkdownPreviewTable? {
        guard startIndex + 1 < lines.count else { return nil }

        let headerLine = lines[startIndex]
        let headerCells = splitTableRow(headerLine)
        guard headerCells.count >= 2 else { return nil }

        guard let separatorIndex = nextNonEmptyLineIndex(
            in: lines,
            from: startIndex + 1,
            maxSkippedBlankLines: 2
        ) else { return nil }

        let separatorLine = lines[separatorIndex]
        guard let separatorAlignments = parseTableSeparator(separatorLine),
              separatorAlignments.count == headerCells.count else {
            return nil
        }

        let columnCount = headerCells.count
        let maxVisibleBodyRows = 250
        var rows: [[String]] = []
        var omittedRows = 0
        var cursor = separatorIndex + 1

        while cursor < lines.count {
            if Task.isCancelled { break }

            let line = lines[cursor]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                guard let nextRowIndex = nextNonEmptyLineIndex(
                    in: lines,
                    from: cursor + 1,
                    maxSkippedBlankLines: 2
                ) else {
                    break
                }

                let nextTrimmed = lines[nextRowIndex].trimmingCharacters(in: .whitespaces)
                guard MarkdownCodeFence(opening: nextTrimmed) == nil,
                      nextTrimmed.contains("|"),
                      splitTableRow(lines[nextRowIndex]).count >= 2 else {
                    break
                }

                cursor = nextRowIndex
                continue
            }

            guard MarkdownCodeFence(opening: trimmed) == nil,
                  trimmed.contains("|") else {
                break
            }

            let cells = splitTableRow(line)
            guard cells.count >= 2 else { break }

            if rows.count < maxVisibleBodyRows {
                rows.append(normalizeTableCells(cells, targetCount: columnCount))
            } else {
                omittedRows += 1
            }
            cursor += 1
        }

        return MarkdownPreviewTable(
            id: startIndex,
            headers: normalizeTableCells(headerCells, targetCount: columnCount),
            alignments: normalizeTableAlignments(separatorAlignments, targetCount: columnCount),
            rows: rows,
            sourceLineCount: max(2, cursor - startIndex),
            omittedRowCount: omittedRows
        )
    }


    private nonisolated static func nextNonEmptyLineIndex(
        in lines: [String],
        from startIndex: Int,
        maxSkippedBlankLines: Int
    ) -> Int? {
        var index = startIndex
        var skippedBlankLines = 0

        while index < lines.count {
            if !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                return index
            }

            skippedBlankLines += 1
            guard skippedBlankLines <= maxSkippedBlankLines else { return nil }
            index += 1
        }

        return nil
    }

    private nonisolated static func parseTableSeparator(_ line: String) -> [MarkdownTableAlignment]? {
        let cells = splitTableRow(line)
        guard cells.count >= 2 else { return nil }

        var alignments: [MarkdownTableAlignment] = []
        alignments.reserveCapacity(cells.count)

        for cell in cells {
            var marker = String(cell.filter { !$0.isWhitespace })
            guard marker.count >= 3 else { return nil }

            let leadingColon = marker.first == ":"
            if leadingColon {
                marker.removeFirst()
            }

            let trailingColon = marker.last == ":"
            if trailingColon {
                marker.removeLast()
            }

            guard marker.count >= 3,
                  marker.allSatisfy({ $0 == "-" }) else {
                return nil
            }

            if leadingColon && trailingColon {
                alignments.append(.center)
            } else if trailingColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }

        return alignments
    }

    private nonisolated static func splitTableRow(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }

        var cells: [String] = []
        var current = ""
        var index = trimmed.startIndex
        var activeBacktickRunLength: Int?

        while index < trimmed.endIndex {
            let character = trimmed[index]

            if character == "\\" {
                let nextIndex = trimmed.index(after: index)
                if nextIndex < trimmed.endIndex, trimmed[nextIndex] == "|" {
                    current.append("|")
                    index = trimmed.index(after: nextIndex)
                    continue
                }
                current.append(character)
                index = nextIndex
                continue
            }

            if character == "`" {
                let runStart = index
                var runEnd = index
                while runEnd < trimmed.endIndex, trimmed[runEnd] == "`" {
                    runEnd = trimmed.index(after: runEnd)
                }

                let runLength = trimmed.distance(from: runStart, to: runEnd)
                if let delimiter = activeBacktickRunLength {
                    if delimiter == runLength {
                        activeBacktickRunLength = nil
                    }
                } else {
                    activeBacktickRunLength = runLength
                }

                current.append(String(trimmed[runStart..<runEnd]))
                index = runEnd
                continue
            }

            if character == "|", activeBacktickRunLength == nil {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index = trimmed.index(after: index)
                continue
            }

            current.append(character)
            index = trimmed.index(after: index)
        }

        cells.append(current.trimmingCharacters(in: .whitespaces))

        if trimmed.hasPrefix("|"), cells.first == "" {
            cells.removeFirst()
        }
        if trimmed.hasSuffix("|"), cells.last == "" {
            cells.removeLast()
        }

        return cells
    }

    private nonisolated static func normalizeTableCells(_ cells: [String], targetCount: Int) -> [String] {
        guard targetCount > 0 else { return [] }
        if cells.count == targetCount { return cells }
        if cells.count < targetCount {
            return cells + Array(repeating: "", count: targetCount - cells.count)
        }
        guard targetCount > 1 else { return [cells.joined(separator: " | ")] }
        return Array(cells.prefix(targetCount - 1)) + [cells.dropFirst(targetCount - 1).joined(separator: " | ")]
    }

    private nonisolated static func normalizeTableAlignments(
        _ alignments: [MarkdownTableAlignment],
        targetCount: Int
    ) -> [MarkdownTableAlignment] {
        guard targetCount > 0 else { return [] }
        if alignments.count == targetCount { return alignments }
        if alignments.count < targetCount {
            return alignments + Array(repeating: .leading, count: targetCount - alignments.count)
        }
        return Array(alignments.prefix(targetCount))
    }

    private nonisolated static func renderTableFallback(_ table: MarkdownPreviewTable) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let renderedColumnCount = min(table.columnCount, 8)
        guard renderedColumnCount > 0 else { return output }

        let headers = table.headers
        var visibleRows = table.rows
        if table.columnCount > renderedColumnCount {
            let hiddenColumnsText = MarkdownTableLocalization.additionalColumns(table.columnCount - renderedColumnCount + 1)
            visibleRows = visibleRows.map { Array($0.prefix(renderedColumnCount - 1)) + [hiddenColumnsText] }
        }

        let visibleHeaders: [String]
        if table.columnCount > renderedColumnCount {
            visibleHeaders = Array(headers.prefix(renderedColumnCount - 1)) + ["…"]
        } else {
            visibleHeaders = Array(headers.prefix(renderedColumnCount))
        }

        var columnWidths: [Int] = visibleHeaders.map { min(28, max(4, displayWidth(of: cleanedTableText($0)))) }
        for row in visibleRows.prefix(80) {
            for index in 0..<min(renderedColumnCount, row.count) {
                columnWidths[index] = min(28, max(columnWidths[index], displayWidth(of: cleanedTableText(row[index]))))
            }
        }

        let top = tableBorder(left: "┌", separator: "┬", right: "┐", widths: columnWidths)
        let middle = tableBorder(left: "├", separator: "┼", right: "┤", widths: columnWidths)
        let bottom = tableBorder(left: "└", separator: "┴", right: "┘", widths: columnWidths)

        appendTableFallbackLine(top, to: output, isHeader: false)
        appendTableFallbackRow(visibleHeaders, widths: columnWidths, alignments: table.alignments, to: output, isHeader: true)
        appendTableFallbackLine(middle, to: output, isHeader: false)

        for row in visibleRows {
            appendTableFallbackRow(row, widths: columnWidths, alignments: table.alignments, to: output, isHeader: false)
        }

        if table.omittedRowCount > 0 {
            let omitted = ["…", MarkdownTableLocalization.omittedRows(table.omittedRowCount)] + Array(repeating: "", count: max(0, renderedColumnCount - 2))
            appendTableFallbackRow(omitted, widths: columnWidths, alignments: table.alignments, to: output, isHeader: false)
        }

        appendTableFallbackLine(bottom, to: output, isHeader: false)
        output.append(NSAttributedString(string: "\n", attributes: [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle(spacingAfter: 4)
        ]))
        return output
    }

    private nonisolated static func appendPlainTableFallback(
        _ table: MarkdownPreviewTable,
        to output: inout String
    ) {
        let renderedColumnCount = min(table.columnCount, 8)
        guard renderedColumnCount > 0 else { return }

        let headers = table.headers
        var visibleRows = table.rows
        if table.columnCount > renderedColumnCount {
            let hiddenColumnsText = MarkdownTableLocalization.additionalColumns(table.columnCount - renderedColumnCount + 1)
            visibleRows = visibleRows.map { Array($0.prefix(renderedColumnCount - 1)) + [hiddenColumnsText] }
        }

        let visibleHeaders: [String]
        if table.columnCount > renderedColumnCount {
            visibleHeaders = Array(headers.prefix(renderedColumnCount - 1)) + ["…"]
        } else {
            visibleHeaders = Array(headers.prefix(renderedColumnCount))
        }

        var columnWidths: [Int] = visibleHeaders.map { min(28, max(4, displayWidth(of: cleanedTableText($0)))) }
        for row in visibleRows.prefix(80) {
            for index in 0..<min(renderedColumnCount, row.count) {
                columnWidths[index] = min(28, max(columnWidths[index], displayWidth(of: cleanedTableText(row[index]))))
            }
        }

        appendPlainTableFallbackLine(tableBorder(left: "┌", separator: "┬", right: "┐", widths: columnWidths), to: &output)
        appendPlainTableFallbackRow(visibleHeaders, widths: columnWidths, alignments: table.alignments, to: &output)
        appendPlainTableFallbackLine(tableBorder(left: "├", separator: "┼", right: "┤", widths: columnWidths), to: &output)

        for row in visibleRows {
            appendPlainTableFallbackRow(row, widths: columnWidths, alignments: table.alignments, to: &output)
        }

        if table.omittedRowCount > 0 {
            let omitted = ["…", MarkdownTableLocalization.omittedRows(table.omittedRowCount)] + Array(repeating: "", count: max(0, renderedColumnCount - 2))
            appendPlainTableFallbackRow(omitted, widths: columnWidths, alignments: table.alignments, to: &output)
        }

        appendPlainTableFallbackLine(tableBorder(left: "└", separator: "┴", right: "┘", widths: columnWidths), to: &output)
        output.append("\n")
    }

    private nonisolated static func appendPlainTableFallbackRow(
        _ cells: [String],
        widths: [Int],
        alignments: [MarkdownTableAlignment],
        to output: inout String
    ) {
        let parts = widths.indices.map { index in
            let text = cleanedTableText(index < cells.count ? cells[index] : "")
            let truncated = truncateDisplayText(text, maxWidth: widths[index])
            let alignment = index < alignments.count ? alignments[index] : .leading
            return padTableText(truncated, width: widths[index], alignment: alignment)
        }
        appendPlainTableFallbackLine("│ " + parts.joined(separator: " │ ") + " │", to: &output)
    }

    private nonisolated static func appendPlainTableFallbackLine(
        _ line: String,
        to output: inout String
    ) {
        output.append(line)
        output.append("\n")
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

    private nonisolated static func appendTableFallbackRow(
        _ cells: [String],
        widths: [Int],
        alignments: [MarkdownTableAlignment],
        to output: NSMutableAttributedString,
        isHeader: Bool
    ) {
        let parts = widths.indices.map { index in
            let text = cleanedTableText(index < cells.count ? cells[index] : "")
            let truncated = truncateDisplayText(text, maxWidth: widths[index])
            let alignment = index < alignments.count ? alignments[index] : .leading
            return padTableText(truncated, width: widths[index], alignment: alignment)
        }
        appendTableFallbackLine("│ " + parts.joined(separator: " │ ") + " │", to: output, isHeader: isHeader)
    }

    private nonisolated static func appendTableFallbackLine(
        _ line: String,
        to output: NSMutableAttributedString,
        isHeader: Bool
    ) {
        output.append(NSAttributedString(string: line + "\n", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: isHeader ? .semibold : .regular),
            .foregroundColor: isHeader ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: paragraphStyle(spacingAfter: 0, lineBreakMode: .byClipping)
        ]))
    }

    private nonisolated static func tableBorder(
        left: String,
        separator: String,
        right: String,
        widths: [Int]
    ) -> String {
        let segments = widths.map { String(repeating: "─", count: $0 + 2) }
        return left + segments.joined(separator: separator) + right
    }

    private nonisolated static func cleanedTableText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func truncateDisplayText(_ text: String, maxWidth: Int) -> String {
        guard displayWidth(of: text) > maxWidth else { return text }
        let targetWidth = max(1, maxWidth - 1)
        var width = 0
        var result = ""
        for character in text {
            let nextWidth = width + displayWidth(of: character)
            if nextWidth > targetWidth { break }
            result.append(character)
            width = nextWidth
        }
        return result + "…"
    }

    private nonisolated static func padTableText(
        _ text: String,
        width: Int,
        alignment: MarkdownTableAlignment
    ) -> String {
        let currentWidth = displayWidth(of: text)
        let padding = max(0, width - currentWidth)
        switch alignment {
        case .leading:
            return text + String(repeating: " ", count: padding)
        case .center:
            let left = padding / 2
            let right = padding - left
            return String(repeating: " ", count: left) + text + String(repeating: " ", count: right)
        case .trailing:
            return String(repeating: " ", count: padding) + text
        }
    }

    private nonisolated static func displayWidth(of text: String) -> Int {
        text.reduce(0) { result, character in
            result + displayWidth(of: character)
        }
    }

    private nonisolated static func displayWidth(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        switch scalar.value {
        case 0x1100...0x115F,
             0x2E80...0xA4CF,
             0xAC00...0xD7A3,
             0xF900...0xFAFF,
             0xFE10...0xFE19,
             0xFE30...0xFE6F,
             0xFF00...0xFF60,
             0xFFE0...0xFFE6:
            return 2
        default:
            return 1
        }
    }

    nonisolated static func renderTableCellInline(_ text: String, isHeader: Bool = false) -> NSAttributedString {
        renderInline(
            cleanedTableText(text),
            baseFont: NSFont.systemFont(ofSize: isHeader ? 12 : 11.5, weight: isHeader ? .semibold : .regular),
            color: NSColor.labelColor
        )
    }

    private nonisolated static func renderInlinePlainText(_ text: String) -> String {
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

    private nonisolated static func renderInline(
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

    private nonisolated static func attributedString(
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

    private nonisolated static func paragraphStyle(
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

    private nonisolated static func parseHeading(from line: String) -> (level: Int, text: String)? {
        guard line.hasPrefix("#") else { return nil }
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let markerEnd = line.index(line.startIndex, offsetBy: level)
        guard markerEnd < line.endIndex, line[markerEnd].isWhitespace else { return nil }

        var text = String(line[markerEnd...]).trimmingCharacters(in: .whitespaces)
        if text.count > 1, text.last == "#" {
            var closingCount = 0
            for character in text.reversed() {
                if character == "#" {
                    closingCount += 1
                } else {
                    break
                }
            }
            if closingCount > 0 {
                let closingStart = text.index(text.endIndex, offsetBy: -closingCount)
                if closingStart > text.startIndex,
                   text[text.index(before: closingStart)].isWhitespace {
                    text = String(text[..<closingStart]).trimmingCharacters(in: .whitespaces)
                }
            }
        }

        return (level, text.isEmpty ? line : text)
    }

    private nonisolated static func headingFont(level: Int) -> NSFont {
        switch level {
        case 1: return NSFont.systemFont(ofSize: 20, weight: .bold)
        case 2: return NSFont.systemFont(ofSize: 17, weight: .semibold)
        case 3: return NSFont.systemFont(ofSize: 15, weight: .semibold)
        case 4: return NSFont.systemFont(ofSize: 14, weight: .semibold)
        case 5: return NSFont.systemFont(ofSize: 13, weight: .semibold)
        default: return NSFont.systemFont(ofSize: 13, weight: .medium)
        }
    }

    private nonisolated static func headingSpacing(level: Int) -> CGFloat {
        switch level {
        case 1: return 8
        case 2: return 6
        case 3: return 4
        default: return 3
        }
    }

    private nonisolated static func isHorizontalRule(_ line: String) -> Bool {
        let stripped = line.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    private nonisolated static func parseBlockquote(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(">") else { return nil }
        var content = trimmed
        content.removeFirst()
        if content.first?.isWhitespace == true {
            content.removeFirst()
        }
        return content.trimmingCharacters(in: .whitespaces)
    }

    private nonisolated static func parseListItem(from line: String) -> (prefix: String, text: String, indent: CGFloat, isTask: Bool, isChecked: Bool)? {
        let leadingWhitespace = line.prefix { $0 == " " || $0 == "\t" }
        let indent = CGFloat(leadingWhitespace.reduce(into: 0) { result, character in
            result += character == "\t" ? 4 : 1
        }) * 5

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        if let first = trimmed.first,
           ["-", "*", "+"].contains(first),
           trimmed.dropFirst().first?.isWhitespace == true {
            var content = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            if let task = parseTaskMarker(from: content) {
                content = task.remaining
                return ("• ", content, indent, true, task.isChecked)
            }
            return ("• ", content, indent, false, false)
        }

        let digits = trimmed.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 4 else { return nil }
        let markerIndex = trimmed.index(trimmed.startIndex, offsetBy: digits.count)
        guard markerIndex < trimmed.endIndex else { return nil }
        let marker = trimmed[markerIndex]
        guard marker == "." || marker == ")" else { return nil }
        let afterMarkerIndex = trimmed.index(after: markerIndex)
        guard afterMarkerIndex < trimmed.endIndex,
              trimmed[afterMarkerIndex].isWhitespace else { return nil }
        let content = String(trimmed[afterMarkerIndex...]).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return ("\(digits). ", content, indent, false, false)
    }

    private nonisolated static func parseTaskMarker(from content: String) -> (isChecked: Bool, remaining: String)? {
        guard content.count >= 4, content.first == "[" else { return nil }
        let markerIndex = content.index(after: content.startIndex)
        let marker = content[markerIndex]
        let closingIndex = content.index(after: markerIndex)
        guard closingIndex < content.endIndex, content[closingIndex] == "]" else { return nil }
        let afterClosingIndex = content.index(after: closingIndex)
        guard afterClosingIndex < content.endIndex,
              content[afterClosingIndex].isWhitespace else { return nil }

        let isChecked: Bool
        if marker == " " {
            isChecked = false
        } else if marker == "x" || marker == "X" {
            isChecked = true
        } else {
            return nil
        }

        let remaining = String(content[afterClosingIndex...]).trimmingCharacters(in: .whitespaces)
        guard !remaining.isEmpty else { return nil }
        return (isChecked, remaining)
    }

    private nonisolated static func fencedCodeLanguage(from info: Substring) -> SmartTextService.CodeLanguage? {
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

    private nonisolated static func italicFont(base: NSFont) -> NSFont {
        NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }
}
