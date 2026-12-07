// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Markdown for other apps: as HTML for those that take formatted text, and as text without syntax.
nonisolated enum MarkdownExport {
    static func html(_ text: String) -> String {
        var html = ""
        var quoteDepth = 0
        var lists: [String] = []

        func closeLists(to depth: Int) {
            while lists.count > depth { html += "</li></\(lists.removeLast())>" }
        }

        for block in MarkdownStream.blocks(in: text) {
            if block.quoteDepth != quoteDepth {
                closeLists(to: 0)
                html += quoteDepth < block.quoteDepth
                    ? String(repeating: "<blockquote>", count: block.quoteDepth - quoteDepth)
                    : String(repeating: "</blockquote>", count: quoteDepth - block.quoteDepth)
                quoteDepth = block.quoteDepth
            }
            closeLists(to: block.listDepth)
            switch block.content {
            case .item(let marker, let text):
                let (tag, opening, prefix): (String, String, String) = switch marker {
                case .bullet: ("ul", "<ul>", "")
                case .number(let number): ("ol", number == 1 ? "<ol>" : "<ol start=\"\(number)\">", "")
                case .task(let isChecked): ("ul", "<ul>", isChecked ? "☑ " : "☐ ")
                }
                if lists.count == block.listDepth, lists.last == tag {
                    html += "</li><li>"
                } else {
                    closeLists(to: block.listDepth - 1)
                    html += opening + "<li>"
                    lists.append(tag)
                }
                html += prefix + inline(text)
            case .paragraph(let text):
                html += "<p>\(inline(text))</p>"
            case .heading(let level, let text):
                html += "<h\(level)>\(inline(text))</h\(level)>"
            case .code(_, let text):
                html += "<pre style=\"font-family: ui-monospace, Menlo, monospace\"><code>\(escaped(text))</code></pre>"
            case .math(let formula):
                html += "<p>\(escaped(LaTeXPreviewRenderer.plainText(for: formula)))</p>"
            case .rule:
                html += "<hr>"
            case .table(let header, let alignments, let rows):
                func row(_ cells: [String], _ tag: String) -> String {
                    "<tr>" + cells.enumerated().map { index, cell in
                        let alignment = index < alignments.count && alignments[index] != .leading ? " align=\"\(alignments[index] == .center ? "center" : "right")\"" : ""
                        return "<\(tag)\(alignment)>\(inline(cell))</\(tag)>"
                    }.joined() + "</tr>"
                }
                html += "<table border=\"1\" cellspacing=\"0\" cellpadding=\"4\">" + row(header, "th") + rows.map { row($0, "td") }.joined() + "</table>"
            }
        }
        closeLists(to: 0)
        return html + String(repeating: "</blockquote>", count: quoteDepth)
    }

    static func plainText(_ text: String) -> String {
        var output = ""
        var previous: MarkdownBlock?
        for block in MarkdownStream.blocks(in: text) {
            if let previous {
                // Items of a list stand under each other.
                if case .item = previous.content, case .item = block.content, !block.isSpaced {
                    output += "\n"
                } else {
                    output += "\n\n"
                }
            }
            let indent = String(repeating: "  ", count: max(0, block.listDepth - 1))
            switch block.content {
            case .item(let marker, let text):
                let prefix = switch marker {
                case .bullet: "- "
                case .number(let number): "\(number). "
                case .task(let isChecked): isChecked ? "☑ " : "☐ "
                }
                output += indent + prefix + MarkdownPreviewRenderer.renderInlinePlainText(text)
            case .paragraph(let text), .heading(_, let text):
                output += MarkdownPreviewRenderer.renderInlinePlainText(text)
            case .code(_, let text):
                output += text
            case .math(let formula):
                output += LaTeXPreviewRenderer.plainText(for: formula)
            case .rule:
                output += "---"
            case .table(let header, _, let rows):
                output += ([header] + rows)
                    .map { $0.map { MarkdownPreviewRenderer.renderInlinePlainText($0).replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t") }
                    .joined(separator: "\n")
            }
            previous = block
        }
        return output
    }

    private static func inline(_ text: String) -> String {
        MarkdownInline.runs(in: text, linksAddresses: true).map { run in
            guard !run.isMath else { return escaped(LaTeXPreviewRenderer.plainText(for: run.text)) }
            var html = escaped(run.text).replacingOccurrences(of: "\n", with: "<br>")
            if run.traits.contains(.code) { html = "<code>\(html)</code>" }
            if run.traits.contains(.strikethrough) { html = "<del>\(html)</del>" }
            if run.traits.contains(.emphasis) { html = "<em>\(html)</em>" }
            if run.traits.contains(.strong) { html = "<strong>\(html)</strong>" }
            if let link = run.link, MarkdownInline.address(of: link) != nil { html = "<a href=\"\(escaped(link))\">\(html)</a>" }
            return html
        }.joined()
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
