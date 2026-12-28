// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

extension PreviewWindowContent {
    func formatSize(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024)
        } else {
            return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
        }
    }

    func copyOCRTextToClipboard(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)
    }

    /// Copied from Deck, so it is no new item of the history.
    func copyText(_ text: String) {
        _ = ClipboardService.shared.copyPlainTextFromDeck(text, sourceItem: item)
    }

    func copyMarkdownPlainText() {
        let sourceText: String
        if let shownPath,
           let fileText = MarkdownPreviewRenderer.readMarkdownFileText(
                atPath: shownPath,
                maxBytes: MarkdownPreviewRenderer.copyPlainTextFileReadLimitBytes
           ) {
            sourceText = fileText
        } else {
            sourceText = item.searchText
        }

        let plainText = MarkdownExport.plainText(sourceText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plainText.isEmpty else { return }
        guard ClipboardService.shared.copyPlainTextFromDeck(plainText, sourceItem: item) else { return }

        didCopyMarkdownPlainText = true
        markdownCopyResetTask?.cancel()
        markdownCopyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                didCopyMarkdownPlainText = false
                markdownCopyResetTask = nil
            }
        }
    }
}
