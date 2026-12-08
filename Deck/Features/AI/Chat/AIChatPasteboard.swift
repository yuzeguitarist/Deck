// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Takes answers out of the chat.
enum AIChatPasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Formatted for apps that take that, Markdown for the others.
    static func copyFormatted(_ markdown: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MarkdownExport.html(markdown), forType: .html)
        NSPasteboard.general.setString(markdown, forType: .string)
    }

    /// An answer as a clip of Deck's history.
    static func clip(_ markdown: String) -> ClipboardItem {
        let text = MarkdownExport.plainText(markdown)
        return ClipboardItem(
            pasteboardType: .string,
            data: Data(text.utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "Deck AI",
            searchText: text,
            contentLength: text.count
        )
    }
}
