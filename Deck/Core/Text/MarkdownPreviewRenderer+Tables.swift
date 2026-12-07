// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension MarkdownPreviewRenderer {
    nonisolated static func parseTableBlock(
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

    nonisolated static func renderTableFallback(_ table: MarkdownPreviewTable) -> NSAttributedString {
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

    nonisolated static func appendPlainTableFallback(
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
}
