// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Markdown that arrives piece by piece. Blocks come out once and never change again, except for the
/// last ones, which `tail` gives as they are so far; the work for a piece does not grow with the text
/// before it.
nonisolated struct MarkdownStream: Sendable {
    /// The blocks that are complete.
    private(set) var blocks: [MarkdownBlock] = []
    private var reader = Reader()
    private var line = ""

    static func blocks(in text: String) -> [MarkdownBlock] {
        var stream = MarkdownStream()
        stream.append(text)
        return stream.blocks + stream.tail(isUnfinished: false)
    }

    mutating func append(_ text: String) {
        // "\r\n" is one Character and would not split.
        line += text.utf8.contains(13) ? String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "\r" })) : text
        guard line.utf8.contains(10) else { return }
        var lines = line.split(separator: "\n", omittingEmptySubsequences: false)
        line = String(lines.removeLast())
        for line in lines { reader.read(String(line)) }
        blocks += reader.finished
        reader.finished.removeAll()
    }

    /// The blocks after `blocks`. While the text is unfinished they leave out what is no more than
    /// syntax yet, such as a lone `#` or half a table.
    func tail(isUnfinished: Bool) -> [MarkdownBlock] {
        var reader = reader
        if isUnfinished {
            reader.readUnfinished(line)
        } else if !line.isEmpty {
            reader.read(line)
        }
        reader.close(isUnfinished: isUnfinished)
        return reader.finished
    }

    // MARK: - Reading lines

    private struct Reader: Sendable {
        private enum Open: Sendable {
            case nothing
            case text([String])
            case item(MarkdownBlock.Marker, [String])
            case code(MarkdownCodeFence, column: Int, lines: [String])
            case table(header: [String], alignments: [MarkdownTableAlignment], rows: [[String]])
            case math([String])
        }

        private struct List: Sendable {
            let column: Int
            let isOrdered: Bool
            var number: Int
        }

        var finished: [MarkdownBlock] = []
        private var open = Open.nothing
        /// The depth, quote and spacing of the open block.
        private var listDepth = 0
        private var quoteDepth = 0
        private var isSpaced = false
        /// The lists the last line was in, innermost last.
        private var lists: [List] = []
        private var isAfterBlank = false

        mutating func read(_ line: String) {
            if let line = enter(line, isUnfinished: false) { readContent(line) }
        }

        /// Reads the line that is being written, unless it says nothing yet.
        mutating func readUnfinished(_ line: String) {
            guard let content = enter(line, isUnfinished: true) else { return }
            let trimmed = content.trimmingCharacters(in: .whitespaces)
            switch open {
            case .code:
                // The closing fence is not code.
                guard !trimmed.isEmpty, !(trimmed.count < 3 && trimmed.allSatisfy { $0 == "`" || $0 == "~" }) else { return }
            case .math:
                break
            case .table:
                // A row that has begun, or text after the table.
                let isRow = trimmed.hasPrefix("|") && trimmed.contains { $0 != "|" && $0 != " " }
                guard isRow || !MarkdownLine.isUndecided(trimmed) else { return }
            case .nothing, .text, .item:
                guard !MarkdownLine.isUndecided(trimmed) else { return }
            }
            readContent(content)
        }

        /// Follows the line into the quote it is in and takes the quote's markers off; nil when
        /// nothing is left to read.
        private mutating func enter(_ line: String, isUnfinished: Bool) -> String? {
            var content = line
            var depth = 0
            // In code, what looks like another quote is code.
            let limit = if case .code = open { quoteDepth } else { Int.max }
            while depth < limit, let inner = MarkdownLine.quote(content) {
                content = inner
                depth += 1
            }
            guard depth != quoteDepth else { return content }
            // A line goes on with the paragraph of a quote without its marker.
            if depth < quoteDepth, continuesText(content) { return content }
            if isUnfinished, depth < quoteDepth, MarkdownLine.isUndecided(content.trimmingCharacters(in: .whitespaces)) { return nil }
            close()
            lists = []
            quoteDepth = depth
            return content
        }

        private func continuesText(_ line: String) -> Bool {
            switch open {
            case .text, .item: break
            default: return false
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && !isAfterBlank && !startsBlock(trimmed) && MarkdownLine.item(line) == nil
        }

        private func startsBlock(_ trimmed: String) -> Bool {
            MarkdownCodeFence(opening: trimmed) != nil || MarkdownLine.isRule(trimmed) || MarkdownLine.heading(trimmed) != nil
        }

        private mutating func readContent(_ line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            switch open {
            case .code(let fence, let column, var lines):
                if fence.closes(on: trimmed) {
                    close()
                } else {
                    open = .nothing
                    lines.append(Self.dropping(column, from: line))
                    open = .code(fence, column: column, lines: lines)
                }
                return
            case .math(var lines):
                open = .nothing
                lines.append(line)
                if let math = LaTeXPreviewRenderer.parseDisplayMathBlock(lines: lines, startIndex: 0) {
                    finish(.math(math.expression))
                } else if lines.count > LaTeXPreviewRenderer.maxDisplayMathLines {
                    open = .text(lines)
                } else {
                    open = .math(lines)
                }
                return
            case .table(let header, let alignments, var rows):
                if trimmed.contains("|"), MarkdownCodeFence(opening: trimmed) == nil {
                    open = .nothing
                    rows.append(MarkdownTableRow.fitted(MarkdownTableRow.cells(in: trimmed), to: header.count))
                    open = .table(header: header, alignments: alignments, rows: rows)
                    return
                }
                close()
            case .nothing, .text, .item:
                break
            }

            if trimmed.isEmpty {
                close()
                isAfterBlank = true
                return
            }
            defer { isAfterBlank = false }

            if let fence = MarkdownCodeFence(opening: trimmed) {
                start(at: MarkdownLine.column(of: line))
                open = .code(fence, column: MarkdownLine.column(of: line), lines: [])
                return
            }
            if readTable(trimmed) { return }
            if let heading = MarkdownLine.heading(trimmed) {
                startOutsideLists()
                finish(.heading(level: heading.level, text: heading.text))
                return
            }
            if MarkdownLine.isRule(trimmed) {
                startOutsideLists()
                finish(.rule)
                return
            }
            if let item = MarkdownLine.item(line), canStart(item) {
                startItem(item)
                return
            }
            if let formula = LaTeXPreviewRenderer.parseDisplayMathBlock(lines: [line], startIndex: 0)?.expression
                ?? LaTeXPreviewRenderer.parseStandaloneMathLine(line) {
                start(at: MarkdownLine.column(of: line))
                finish(.math(formula))
                return
            }
            if Self.opensFormula(trimmed) {
                start(at: MarkdownLine.column(of: line))
                open = .math([line])
                return
            }
            switch open {
            case .text(var lines):
                open = .nothing
                lines.append(trimmed)
                open = .text(lines)
            case .item(let marker, var lines):
                open = .nothing
                lines.append(trimmed)
                open = .item(marker, lines)
            default:
                start(at: MarkdownLine.column(of: line))
                open = .text([trimmed])
            }
        }

        // MARK: Blocks

        /// Closes the open block and gets ready for one at `column`, which is in the innermost list
        /// whose text it is indented to.
        private mutating func start(at column: Int) {
            close()
            while let list = lists.last, column < list.column + 2 { lists.removeLast() }
            listDepth = lists.count
            isSpaced = isAfterBlank
        }

        private mutating func startOutsideLists() {
            close()
            lists = []
            listDepth = 0
            isSpaced = isAfterBlank
        }

        /// In the middle of a paragraph only a bullet or a 1 starts a list: "… in\n2024. That …".
        private func canStart(_ item: MarkdownLine.Item) -> Bool {
            guard case .text = open, lists.isEmpty, let number = item.number else { return true }
            return number == 1
        }

        private mutating func startItem(_ item: MarkdownLine.Item) {
            close()
            while let list = lists.last, item.column < list.column { lists.removeLast() }
            let isOrdered = item.number != nil
            if let list = lists.last, item.column < list.column + 2 {
                if list.isOrdered == isOrdered {
                    lists[lists.count - 1].number += 1
                } else {
                    lists[lists.count - 1] = List(column: list.column, isOrdered: isOrdered, number: item.number ?? 0)
                }
            } else {
                lists.append(List(column: item.column, isOrdered: isOrdered, number: item.number ?? 0))
            }
            listDepth = lists.count
            isSpaced = isAfterBlank
            let marker: MarkdownBlock.Marker = if isOrdered {
                .number(lists[lists.count - 1].number)
            } else if let isChecked = item.isChecked {
                .task(isChecked: isChecked)
            } else {
                .bullet
            }
            open = .item(marker, [item.text])
        }

        /// A row of dashes under a line of as many cells makes that line the header of a table.
        private mutating func readTable(_ trimmed: String) -> Bool {
            guard trimmed.contains("-"), trimmed.contains("|"), case .text(var lines) = open, let header = lines.last, header.contains("|"),
                  let alignments = MarkdownTableRow.alignments(in: trimmed) else { return false }
            let cells = MarkdownTableRow.cells(in: header)
            guard cells.count == alignments.count else { return false }
            lines.removeLast()
            open = lines.isEmpty ? .nothing : .text(lines)
            let depth = listDepth
            let wasSpaced = isSpaced
            close()
            listDepth = depth
            isSpaced = lines.isEmpty && wasSpaced
            open = .table(header: cells, alignments: alignments, rows: [])
            return true
        }

        /// Whether the lines after this one belong to a formula that begins here.
        private static func opensFormula(_ trimmed: String) -> Bool {
            if trimmed.hasPrefix("$$") { return !trimmed.dropFirst(2).contains("$$") }
            if trimmed.hasPrefix("\\[") { return !trimmed.contains("\\]") }
            return trimmed.hasPrefix("\\begin{") && !trimmed.contains("\\end{")
        }

        mutating func close(isUnfinished: Bool = false) {
            defer { open = .nothing }
            switch open {
            case .nothing:
                break
            case .text(let lines):
                // A first row of a table whose second one is still to come.
                if isUnfinished, let header = lines.last, header.hasPrefix("|") {
                    if lines.count > 1 { finish(.paragraph(lines.dropLast().joined(separator: "\n"))) }
                    let cells = MarkdownTableRow.cells(in: header)
                    finish(.table(header: cells, alignments: cells.map { _ in .leading }, rows: []))
                    return
                }
                finish(.paragraph(lines.joined(separator: "\n")))
            case .item(let marker, let lines):
                finish(.item(marker, text: lines.joined(separator: "\n")))
            case .code(let fence, _, let lines):
                let language = fence.info.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                finish(.code(language: language, text: lines.joined(separator: "\n")))
            case .table(let header, let alignments, let rows):
                finish(.table(header: header, alignments: alignments, rows: rows))
            case .math(let lines):
                // Half a formula is not worth looking at.
                if !isUnfinished { finish(.paragraph(lines.joined(separator: "\n"))) }
            }
        }

        private mutating func finish(_ content: MarkdownBlock.Content) {
            finished.append(MarkdownBlock(content: content, listDepth: listDepth, quoteDepth: quoteDepth, isSpaced: isSpaced))
        }

        private static func dropping(_ columns: Int, from line: String) -> String {
            var rest = Substring(line)
            var left = columns
            while left > 0, let first = rest.first, first == " " || first == "\t" {
                left -= first == "\t" ? 4 : 1
                rest.removeFirst()
            }
            return String(rest)
        }
    }
}
