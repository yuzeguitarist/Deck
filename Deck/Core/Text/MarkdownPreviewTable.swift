// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

struct MarkdownPreviewRenderResult: @unchecked Sendable {
    nonisolated(unsafe) let attributedContent: NSAttributedString
    nonisolated let isTruncated: Bool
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
