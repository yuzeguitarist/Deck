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
        source = new
        view?.show(self)
    }

    fileprivate func show(in view: AIChatTableTextView) {
        self.view = view
        view.show(self)
    }

    /// The table for a width: the columns as wide as their text where there is room. Long text wraps,
    /// but no column gets narrower than what reads well; a table that needs more scrolls.
    fileprivate func text(in available: CGFloat) -> (text: NSAttributedString, width: CGFloat) {
        let widths = widths(in: available)
        let table = NSTextTable()
        table.numberOfColumns = widths.count
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.hidesEmptyCells = false
        let output = NSMutableAttributedString()
        for (row, cells) in rows.enumerated() {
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
                text.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 13)]))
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
        }
        return (output, widths.reduce(0) { $0 + $1 + Self.cellPadding.width * 2 })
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

    fileprivate func show(_ table: AIChatTable) {
        self.table = table
        guard shown.available > 0 else { return }
        set(for: shown.available)
        invalidateIntrinsicContentSize()
    }

    private func set(for available: CGFloat) {
        guard let table else { return }
        let (text, width) = table.text(in: available)
        shown = (available, width)
        textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        textStorage?.setAttributedString(text)
    }

    func size(in width: CGFloat) -> CGSize {
        if width != shown.available { set(for: width) }
        guard let layoutManager, let textContainer else { return .zero }
        layoutManager.ensureLayout(for: textContainer)
        // The empty line after the last cell is not part of the table.
        let end = max(0, layoutManager.numberOfGlyphs - 1)
        let last = layoutManager.numberOfGlyphs == 0 ? 0 : layoutManager.lineFragmentRect(forGlyphAt: end, effectiveRange: nil).maxY
        return CGSize(width: shown.width, height: ceil(max(last, rowBottom(of: end)) + AIChatTable.cellPadding.height))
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
