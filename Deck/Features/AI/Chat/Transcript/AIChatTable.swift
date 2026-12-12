// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A table in an answer, set as one text, so its cells can be selected together.
final class AIChatTable {
    private struct Cell {
        let text: NSAttributedString
        /// The width of its text on one line.
        let width: CGFloat
    }

    private var rows: [[Cell]] = []
    private var alignments: [MarkdownTableAlignment] = []
    private var source: [[String]] = []
    private var lastKeptRows: Int = 0
    private weak var view: AIChatTableTextView?

    static let cellPadding = CGSize(width: 12, height: 8)

    init(header: [String], alignments: [MarkdownTableAlignment], rows: [[String]], isUnfinished: Bool) {
        set(header: header, alignments: alignments, rows: rows, isUnfinished: isUnfinished)
    }

    func set(header: [String], alignments: [MarkdownTableAlignment], rows: [[String]], isUnfinished: Bool) {
        let new = [header] + rows
        // Rows above the last one are complete and stay as they are.
        let kept = zip(new.dropLast(), source.dropLast()).prefix { $0 == $1 }.count
        self.rows.replaceSubrange(min(kept, self.rows.count)..., with: new[kept...].enumerated().map { index, row in
            row.map { text in
                let set = AIChatTypesetter.cell(text, isHeader: kept + index == 0, isUnfinished: isUnfinished && kept + index == new.count - 1)
                return Cell(text: set, width: ceil(set.size().width) + 1)
            }
        })
        self.alignments = alignments
        self.lastKeptRows = kept
        source = new
        view?.show(self)
    }

    fileprivate func show(in view: AIChatTableTextView) {
        self.view = view
        view.show(self)
    }

    fileprivate var rowCount: Int { rows.count }
    fileprivate var unchangedPrefixRows: Int { lastKeptRows }

    fileprivate func columnWidths(in available: CGFloat) -> [CGFloat] {
        widths(in: available)
    }

    fileprivate func totalWidth(for widths: [CGFloat]) -> CGFloat {
        widths.reduce(0) { $0 + $1 + Self.cellPadding.width * 2 }
    }

    /// Builds attributed text for a range of rows belonging to `table` using `widths`.
    fileprivate func buildRows(
        _ range: Range<Int>,
        table: NSTextTable,
        widths: [CGFloat],
        rowLengths: inout [Int]
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let newline = NSAttributedString(string: "\n", attributes: [.font: AIChatTypesetter.internFont(.systemFont(ofSize: 13))])
        for row in range {
            let cells = rows[row]
            let rowStart = output.length
            for (column, width) in widths.enumerated() {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setContentWidth(width, type: .absoluteValueType)
                for edge in [NSRectEdge.minX, .maxX] { block.setWidth(Self.cellPadding.width, type: .absoluteValueType, for: .padding, edge: edge) }
                for edge in [NSRectEdge.minY, .maxY] { block.setWidth(Self.cellPadding.height, type: .absoluteValueType, for: .padding, edge: edge) }
                if row > 0 {
                    block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                    block.setBorderColor(AIChatColors.line, for: .minY)
                }
                let text = NSMutableAttributedString(attributedString: column < cells.count ? cells[column].text : NSAttributedString())
                text.append(newline)
                let style = AIChatTypesetter.cellStyle
                style.textBlocks = [block]
                style.alignment = switch column < alignments.count ? alignments[column] : .leading {
                case .leading: .natural
                case .center: .center
                case .trailing: .right
                }
                text.addAttributes([.paragraphStyle: style, .aiChatBaseline: AIChatTypesetter.cellBaseline], range: NSRange(location: 0, length: text.length))
                output.append(text)
            }
            let rowLen = output.length - rowStart
            if row < rowLengths.count {
                rowLengths[row] = rowLen
            } else {
                rowLengths.append(rowLen)
            }
        }
        return output
    }

    private func widths(in available: CGFloat) -> [CGFloat] {
        let columns = rows.map(\.count).max() ?? 0
        var widths = (0..<columns).map { column in min(420, max(8, rows.lazy.map { column < $0.count ? $0[column].width : 0 }.max() ?? 0)) }
        var excess = widths.reduce(0) { $0 + $1 + Self.cellPadding.width * 2 } - available
        // Takes from the widest columns first.
        while excess > 0.5 {
            let widest = widths.max() ?? 0
            let floor = max(126, widths.filter { $0 < widest - 0.5 }.max() ?? 0)
            let sharing = widths.indices.filter { widths[$0] >= widest - 0.5 }
            guard widest > floor + 0.5 else { break }
            let cut = min(widest - floor, excess / CGFloat(sharing.count))
            for index in sharing { widths[index] -= cut }
            excess -= cut * CGFloat(sharing.count)
        }
        return widths.map { $0.rounded(.down) }
    }
}

final class AIChatTableTextView: AIChatTextView, AIChatWideText {
    fileprivate var table: AIChatTable?
    private var shown: (available: CGFloat, width: CGFloat) = (0, 0)
    private var activeTextTable: NSTextTable?
    private var activeColumnWidths: [CGFloat] = []
    private var rowUTF16Lengths: [Int] = []
    private var cachedFitWidth: CGFloat = -1
    private var cachedFitVersion: UInt64 = .max
    private var cachedFitSize: CGSize = .zero

    fileprivate func show(_ table: AIChatTable) {
        let changedTable = self.table !== table
        self.table = table
        if changedTable {
            activeTextTable = nil
            activeColumnWidths = []
            rowUTF16Lengths = []
        }
        guard shown.available > 0 else { return }
        let hadFit = cachedFitWidth == shown.available && cachedFitVersion != .max
        let previousSize = cachedFitSize
        set(for: shown.available)
        if hadFit {
            let nextSize = size(in: shown.available)
            if nextSize != previousSize {
                invalidateIntrinsicContentSize()
            }
        } else {
            invalidateIntrinsicContentSize()
        }
    }

    private func set(for available: CGFloat) {
        guard let table, let textStorage else { return }
        let widths = table.columnWidths(in: available)
        let width = table.totalWidth(for: widths)
        shown = (available, width)
        textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)

        // Incremental tail-row replacement when column widths and table instance are unchanged.
        let kept = min(table.unchangedPrefixRows, rowUTF16Lengths.count)
        if let existingTable = activeTextTable,
           widths == activeColumnWidths,
           kept > 0,
           kept <= table.rowCount {
            var prefixUTF16 = 0
            for idx in 0..<kept { prefixUTF16 += rowUTF16Lengths[idx] }
            if prefixUTF16 <= textStorage.length {
                if kept < rowUTF16Lengths.count {
                    rowUTF16Lengths.removeSubrange(kept...)
                }
                let tail = table.buildRows(kept..<table.rowCount, table: existingTable, widths: widths, rowLengths: &rowUTF16Lengths)
                let replaceRange = NSRange(location: prefixUTF16, length: textStorage.length - prefixUTF16)
                performTextStorageMutation {
                    textStorage.beginEditing()
                    textStorage.replaceCharacters(in: replaceRange, with: tail)
                    textStorage.endEditing()
                }
                textMutationVersion &+= 1
                markTilesDirty(fromCharacterIndex: max(0, prefixUTF16 - 1))
                return
            }
        }

        let newTextTable = NSTextTable()
        newTextTable.numberOfColumns = widths.count
        newTextTable.layoutAlgorithm = .fixedLayoutAlgorithm
        newTextTable.hidesEmptyCells = false

        rowUTF16Lengths.removeAll(keepingCapacity: true)
        let full = table.buildRows(0..<table.rowCount, table: newTextTable, widths: widths, rowLengths: &rowUTF16Lengths)
        activeTextTable = newTextTable
        activeColumnWidths = widths
        performTextStorageMutation {
            textStorage.setAttributedString(full)
        }
        textMutationVersion &+= 1
        markAllTilesDirty()
    }

    func size(in width: CGFloat) -> CGSize {
        if width != shown.available { set(for: width) }
        if cachedFitWidth == width && cachedFitVersion == textMutationVersion {
            return cachedFitSize
        }
        guard let layoutManager, let textContainer else { return .zero }
        layoutManager.ensureLayout(for: textContainer)
        // The empty line after the last cell is not part of the table.
        let end = max(0, layoutManager.numberOfGlyphs - 1)
        let last = layoutManager.numberOfGlyphs == 0 ? 0 : layoutManager.lineFragmentRect(forGlyphAt: end, effectiveRange: nil).maxY
        let result = CGSize(width: shown.width, height: ceil(max(last, rowBottom(of: end)) + AIChatTable.cellPadding.height))
        cachedFitWidth = width
        cachedFitVersion = textMutationVersion
        cachedFitSize = result
        return result
    }

    /// The bottom of the highest cell in the last row.
    private func rowBottom(of glyph: Int) -> CGFloat {
        guard let layoutManager, let textStorage, textStorage.length > 0 else { return 0 }
        func row(at position: Int) -> Int? {
            let style = textStorage.attribute(.paragraphStyle, at: position, effectiveRange: nil) as? NSParagraphStyle
            return (style?.textBlocks.first as? NSTextTableBlock)?.startingRow
        }
        var position = textStorage.length - 1
        let last = row(at: position)
        var bottom: CGFloat = 0
        while position >= 0, row(at: position) == last {
            let paragraph = textStorage.mutableString.paragraphRange(for: NSRange(location: position, length: 0))
            bottom = max(bottom, layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: NSMaxRange(paragraph) - 1), effectiveRange: nil).maxY)
            position = paragraph.location - 1
        }
        return bottom
    }

    /// Cells of a row are copied with tabs between them, as spreadsheets read them.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let textStorage else { return super.writeSelection(to: pboard, type: type) }
        var output = ""
        var lastRow: Int?
        for value in selectedRanges {
            textStorage.mutableString.enumerateSubstrings(in: value.rangeValue, options: .byParagraphs) { text, range, _, _ in
                let style = textStorage.attribute(.paragraphStyle, at: min(range.location, textStorage.length - 1), effectiveRange: nil) as? NSParagraphStyle
                let row = (style?.textBlocks.first as? NSTextTableBlock)?.startingRow
                if let lastRow { output += lastRow == row ? "\t" : "\n" }
                output += (text ?? "").replacingOccurrences(of: "\u{2028}", with: " ")
                lastRow = row
            }
        }
        return pboard.setString(output, forType: .string)
    }
}

struct AIChatTableView: View {
    let table: AIChatTable

    var body: some View {
        AIChatTableRepresentable(table: table)
            .background(AIChatColors.block)
            .clipShape(RoundedRectangle(cornerRadius: AIChatMetrics.blockRadius, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AIChatTableRepresentable: NSViewRepresentable {
    let table: AIChatTable

    func makeNSView(context: Context) -> AIChatSidewaysView<AIChatTableTextView> {
        let view = AIChatSidewaysView(AIChatTableTextView(layoutManager: AIChatProseLayoutManager()))
        table.show(in: view.textView)
        return view
    }

    func updateNSView(_ view: AIChatSidewaysView<AIChatTableTextView>, context: Context) {
        if view.textView.table !== table { table.show(in: view.textView) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AIChatSidewaysView<AIChatTableTextView>, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let content = nsView.size(in: width)
        return CGSize(width: min(content.width, width), height: content.height)
    }
}
