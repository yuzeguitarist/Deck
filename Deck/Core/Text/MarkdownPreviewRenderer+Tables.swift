// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension MarkdownPreviewRenderer {
    nonisolated static func parseTableBlock(
        lines: [String],
        startIndex: Int
    ) -> MarkdownPreviewTable? {
        guard startIndex + 1 < lines.count else { return nil }

        let headerLine = lines[startIndex]
        let headerCells = MarkdownTableRow.cells(in: headerLine)
        guard headerCells.count >= 2 else { return nil }

        guard let separatorIndex = nextNonEmptyLineIndex(
            in: lines,
            from: startIndex + 1,
            maxSkippedBlankLines: 2
        ) else { return nil }

        let separatorLine = lines[separatorIndex]
        guard let separatorAlignments = MarkdownTableRow.alignments(in: separatorLine),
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
                      MarkdownTableRow.cells(in: lines[nextRowIndex]).count >= 2 else {
                    break
                }

                cursor = nextRowIndex
                continue
            }

            guard MarkdownCodeFence(opening: trimmed) == nil,
                  trimmed.contains("|") else {
                break
            }

            let cells = MarkdownTableRow.cells(in: line)
            guard cells.count >= 2 else { break }

            if rows.count < maxVisibleBodyRows {
                rows.append(MarkdownTableRow.fitted(cells, to: columnCount))
            } else {
                omittedRows += 1
            }
            cursor += 1
        }

        return MarkdownPreviewTable(
            id: startIndex,
            headers: MarkdownTableRow.fitted(headerCells, to: columnCount),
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

    /// A table that is as wide as the text and breaks the lines in its cells. One with more columns than have
    /// room beside each other goes on below, where its first column is repeated.
    nonisolated static func renderTable(_ table: MarkdownPreviewTable, room: Int) -> NSAttributedString {
        let limit = 24
        let isCut = table.columnCount > limit
        let columnCount = min(table.columnCount, limit)
        guard columnCount > 0 else { return NSAttributedString() }
        func cells(_ row: [String], last: String) -> [String] {
            isCut ? Array(row.prefix(columnCount - 1)) + [last] : row
        }

        var rows = [cells(table.headers, last: MarkdownTableLocalization.additionalColumns(table.columnCount - columnCount + 1))]
        rows += table.rows.map { cells($0, last: "…") }
        if table.omittedRowCount > 0 {
            rows.append(columnCount == 1 ? [MarkdownTableLocalization.omittedRows(table.omittedRowCount)]
                : ["…", MarkdownTableLocalization.omittedRows(table.omittedRowCount)])
        }

        let output = NSMutableAttributedString()
        let parts = columnCount <= room ? [Array(0..<columnCount)] : stride(from: 1, to: columnCount, by: room - 1).map { start in
            [0] + Array(start..<min(start + room - 1, columnCount))
        }
        for columns in parts {
            append(columns, of: rows, alignments: table.alignments, to: output)
            // The text after a table would otherwise stand directly below it.
            output.append(NSAttributedString(string: "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 7), .paragraphStyle: paragraphStyle(),
            ]))
        }
        return output
    }

    private nonisolated static func append(
        _ columns: [Int], of rows: [[String]], alignments: [MarkdownTableAlignment], to output: NSMutableAttributedString
    ) {
        let layout = NSTextTable()
        layout.numberOfColumns = columns.count
        layout.setContentWidth(100, type: .percentageValueType)
        layout.collapsesBorders = true
        layout.hidesEmptyCells = false

        for (rowIndex, row) in rows.enumerated() {
            for (place, column) in columns.enumerated() {
                let isHeader = rowIndex == 0
                let block = NSTextTableBlock(table: layout, startingRow: rowIndex, rowSpan: 1, startingColumn: place, columnSpan: 1)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .maxY)
                // The first column begins where the text around the table begins.
                block.setWidth(place == 0 ? 0 : 10, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(place == columns.count - 1 ? 0 : 10, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(isHeader ? dynamicGray(0.24, darkOpacity: 0.32) : hairline)
                block.verticalAlignment = .topAlignment
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.lineSpacing = 1
                switch column < alignments.count ? alignments[column] : .leading {
                case .leading: style.alignment = .left
                case .center: style.alignment = .center
                case .trailing: style.alignment = .right
                }
                let cell = NSMutableAttributedString(
                    attributedString: renderTableCellInline(column < row.count ? row[column] : "", isHeader: isHeader)
                )
                cell.append(NSAttributedString(string: "\n", attributes: [.font: tableFont(isHeader: isHeader), .foregroundColor: NSColor.labelColor]))
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                output.append(cell)
            }
        }
    }

    private nonisolated static func cleanedTableText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func renderTableCellInline(_ text: String, isHeader: Bool = false) -> NSAttributedString {
        renderInline(
            cleanedTableText(text),
            baseFont: tableFont(isHeader: isHeader),
            color: NSColor.labelColor
        )
    }

    private nonisolated static func tableFont(isHeader: Bool) -> NSFont {
        NSFont.systemFont(ofSize: 12, weight: isHeader ? .semibold : .regular)
    }
}
