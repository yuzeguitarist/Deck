// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct MarkdownTablePreviewView: View {
    let table: MarkdownPreviewTable
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let layout = makeLayout()

        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(layout.headers.indices, id: \.self) { column in
                            tableCell(
                                layout.headers[column],
                                column: column,
                                columnCount: layout.headers.count,
                                columnWidth: layout.columnWidths[column],
                                alignment: layout.alignments[column],
                                isHeader: true,
                                rowIndex: 0,
                                rowHeight: layout.headerRowHeight
                            )
                        }
                    }

                    ForEach(layout.rows.indices, id: \.self) { rowIndex in
                        HStack(alignment: .top, spacing: 0) {
                            let row = layout.rows[rowIndex]
                            let rowHeight = layout.bodyRowHeights[rowIndex]
                            ForEach(layout.headers.indices, id: \.self) { column in
                                tableCell(
                                    column < row.count ? row[column] : "",
                                    column: column,
                                    columnCount: layout.headers.count,
                                    columnWidth: layout.columnWidths[column],
                                    alignment: layout.alignments[column],
                                    isHeader: false,
                                    rowIndex: rowIndex,
                                    rowHeight: rowHeight
                                )
                            }
                        }
                    }

                    if table.omittedRowCount > 0 {
                        let omittedRowsText = MarkdownTableLocalization.omittedRows(table.omittedRowCount)
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(layout.headers.indices, id: \.self) { column in
                                tableCell(
                                    column == 0 ? "…" : (column == 1 ? omittedRowsText : ""),
                                    column: column,
                                    columnCount: layout.headers.count,
                                    columnWidth: layout.columnWidths[column],
                                    alignment: layout.alignments[column],
                                    isHeader: false,
                                    rowIndex: layout.rows.count,
                                    rowHeight: layout.omittedRowHeight
                                )
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 1)
                }
                .padding(.bottom, 20)
            }
        }
    }

    private func tableCell(
        _ text: String,
        column: Int,
        columnCount: Int,
        columnWidth: CGFloat,
        alignment: MarkdownTableAlignment,
        isHeader: Bool,
        rowIndex: Int,
        rowHeight: CGFloat
    ) -> some View {
        let attributed = inlineAttributedText(text, isHeader: isHeader)
        return Text(attributed)
            .textSelection(.enabled)
            .lineLimit(lineLimit(for: rowHeight, isHeader: isHeader))
            .multilineTextAlignment(textAlignment(for: alignment))
            .padding(.horizontal, 10)
            .padding(.vertical, isHeader ? 8 : 7)
            .frame(
                width: columnWidth,
                height: rowHeight,
                alignment: frameAlignment(for: alignment)
            )
            .background(cellBackground(isHeader: isHeader, rowIndex: rowIndex))
            .overlay(alignment: .trailing) {
                if column < columnCount - 1 {
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                        .frame(width: 1)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                    .frame(height: 1)
            }
    }

    private struct TableLayout {
        let headers: [String]
        let rows: [[String]]
        let alignments: [MarkdownTableAlignment]
        let columnWidths: [CGFloat]
        let headerRowHeight: CGFloat
        let bodyRowHeights: [CGFloat]
        let omittedRowHeight: CGFloat
    }

    private func makeLayout() -> TableLayout {
        let columnCount = table.columnCount

        guard columnCount > 0 else {
            return TableLayout(
                headers: [],
                rows: [],
                alignments: [],
                columnWidths: [],
                headerRowHeight: defaultRowHeight(isHeader: true),
                bodyRowHeights: [],
                omittedRowHeight: defaultRowHeight(isHeader: false)
            )
        }

        let renderedColumnCount = min(columnCount, 24)
        let renderedHeaders: [String]
        let renderedRows: [[String]]
        let renderedAlignments: [MarkdownTableAlignment]

        if columnCount > renderedColumnCount {
            renderedHeaders = Array(table.headers.prefix(renderedColumnCount - 1)) + [MarkdownTableLocalization.additionalColumns(columnCount - renderedColumnCount + 1)]
            renderedRows = table.rows.map { Array($0.prefix(renderedColumnCount - 1)) + ["…"] }
            renderedAlignments = Array(table.alignments.prefix(renderedColumnCount - 1)) + [.leading]
        } else {
            renderedHeaders = table.headers
            renderedRows = table.rows
            renderedAlignments = table.alignments
        }

        let sampleRows = renderedRows.prefix(24)
        let columnWidths = renderedHeaders.indices.map { index in
            let headerWidth = tableDisplayWidth(renderedHeaders[index])
            let bodyWidth = sampleRows.map { tableDisplayWidth(index < $0.count ? $0[index] : "") }.max() ?? 0
            let displayWidth = max(headerWidth, bodyWidth)
            return min(260, max(96, CGFloat(displayWidth) * 6.4 + 34))
        }
        let headerRowHeight = rowHeight(
            for: renderedHeaders,
            isHeader: true,
            columnWidths: columnWidths
        )
        let bodyRowHeights = renderedRows.map {
            rowHeight(for: $0, isHeader: false, columnWidths: columnWidths)
        }
        let omittedRowHeight = rowHeight(
            for: ["…", MarkdownTableLocalization.omittedRows(table.omittedRowCount)] + Array(repeating: "", count: max(0, renderedHeaders.count - 2)),
            isHeader: false,
            columnWidths: columnWidths
        )

        return TableLayout(
            headers: renderedHeaders,
            rows: renderedRows,
            alignments: renderedAlignments,
            columnWidths: columnWidths,
            headerRowHeight: headerRowHeight,
            bodyRowHeights: bodyRowHeights,
            omittedRowHeight: omittedRowHeight
        )
    }

    private func rowHeight(for cells: [String], isHeader: Bool, columnWidths: [CGFloat]) -> CGFloat {
        let maxLines = cells.indices.map { column in
            estimatedLineCount(
                for: column < cells.count ? cells[column] : "",
                column: column,
                columnWidths: columnWidths
            )
        }.max() ?? 1

        let lineHeight: CGFloat = isHeader ? 18 : 17
        let verticalPadding: CGFloat = isHeader ? 16 : 14
        let minimumHeight = defaultRowHeight(isHeader: isHeader)
        let maximumLines = isHeader ? 2 : 4
        let clampedLines = min(max(1, maxLines), maximumLines)
        return max(minimumHeight, CGFloat(clampedLines) * lineHeight + verticalPadding)
    }

    private func estimatedLineCount(for text: String, column: Int, columnWidths: [CGFloat]) -> Int {
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return 1 }

        let width = column < columnWidths.count ? columnWidths[column] : 120
        let usableWidth = max(32, width - 20)
        let approximateCharactersPerLine = max(6, Int(usableWidth / 7.2))
        let displayWidth = tableDisplayWidth(cleaned)
        return Int(ceil(Double(displayWidth) / Double(approximateCharactersPerLine)))
    }

    private func lineLimit(for rowHeight: CGFloat, isHeader: Bool) -> Int {
        let lineHeight: CGFloat = isHeader ? 18 : 17
        let verticalPadding: CGFloat = isHeader ? 16 : 14
        return max(1, Int(floor(Double((rowHeight - verticalPadding) / lineHeight))))
    }

    private func defaultRowHeight(isHeader: Bool) -> CGFloat {
        isHeader ? 34 : 32
    }

    private func cellBackground(isHeader: Bool, rowIndex: Int) -> Color {
        if isHeader {
            return Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.06)
        }
        return rowIndex.isMultiple(of: 2)
            ? Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.025)
            : Color.clear
    }

    private func inlineAttributedText(_ text: String, isHeader: Bool) -> AttributedString {
        let rendered = MarkdownPreviewRenderer.renderTableCellInline(text, isHeader: isHeader)
        return (try? AttributedString(rendered, including: \.appKit)) ?? AttributedString(text)
    }

    private func frameAlignment(for alignment: MarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(for alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func tableDisplayWidth(_ text: String) -> Int {
        text.reduce(0) { result, character in
            guard let scalar = character.unicodeScalars.first else { return result + 1 }
            switch scalar.value {
            case 0x1100...0x115F,
                 0x2E80...0xA4CF,
                 0xAC00...0xD7A3,
                 0xF900...0xFAFF,
                 0xFE10...0xFE19,
                 0xFE30...0xFE6F,
                 0xFF00...0xFF60,
                 0xFFE0...0xFFE6:
                return result + 2
            default:
                return result + 1
            }
        }
    }
}
