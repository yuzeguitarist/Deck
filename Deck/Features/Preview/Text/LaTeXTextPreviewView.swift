// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

private struct LaTeXPreviewRenderResult: @unchecked Sendable {
    nonisolated(unsafe) let attributedText: NSAttributedString
}

/// Plain-text LaTeX preview; used only in the preview panel (lists keep lightweight plain text).
struct LaTeXTextPreviewView: View {
    let text: String
    var maxLength: Int = LaTeXPreviewRenderer.defaultMaxLength
    var textHorizontalInset: CGFloat = 18
    var textVerticalInset: CGFloat = 16
    var scrollContentInsets: NSEdgeInsets = NSEdgeInsets()

    @State private var attributedText: NSAttributedString?
    @State private var isLoading = true
    @State private var renderTask: Task<LaTeXPreviewRenderResult, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isLoading {
                HStack {
                    ProgressView()
                        .controlSize(.mini)
                    Text("加载中...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let attributedText {
                MarkdownTextKitPreviewView(
                    attributedText: attributedText,
                    textInset: NSSize(width: textHorizontalInset, height: textVerticalInset),
                    scrollContentInsets: scrollContentInsets
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(verbatim: text)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .task(id: text) {
            await renderLaTeX()
        }
        .onDisappear {
            renderTask?.cancel()
            renderTask = nil
            attributedText = nil
            isLoading = false
        }
    }

    private func renderLaTeX() async {
        isLoading = true
        attributedText = nil
        renderTask?.cancel()

        let snapshot = text
        let task = Task.detached(priority: .userInitiated) { [snapshot, maxLength] () -> LaTeXPreviewRenderResult in
            LaTeXPreviewRenderResult(
                attributedText: LaTeXPreviewRenderer.renderPlainText(snapshot, maxLength: maxLength)
            )
        }

        renderTask = task
        let rendered = await task.value
        guard !Task.isCancelled else { return }

        attributedText = rendered.attributedText
        isLoading = false
    }
}
