// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Markdown file preview for the card UI.
struct MarkdownCardPreview: View {
    let item: ClipboardItem
    var sourceText: String?
    var showsFileHeader: Bool = true
    var lineLimit: Int = 6
    var maxLength: Int = 1_200

    @State private var renderedPreview: AttributedString?
    @State private var renderedPreviewID: String?
    @State private var fallbackText: String = ""
    @State private var isLoading = false

    private var renderID: String {
        sourceText ?? item.firstMarkdownPath ?? item.uniqueId
    }

    private var initialFallbackText: String {
        if let sourceText {
            let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let path = item.firstMarkdownPath {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return item.displayDescription()
    }

    var body: some View {
        let activeRenderedPreview = renderedPreviewID == renderID ? renderedPreview : nil
        let visibleFallbackText = fallbackText.isEmpty ? initialFallbackText : fallbackText

        VStack(alignment: .leading, spacing: Const.space6) {
            if showsFileHeader {
                fileHeader
            }

            if let activeRenderedPreview {
                Text(activeRenderedPreview)
                    .foregroundStyle(.primary)
                    .lineLimit(lineLimit)
                    .multilineTextAlignment(.leading)
            } else if !visibleFallbackText.isEmpty {
                Text(visibleFallbackText)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(lineLimit)
                    .multilineTextAlignment(.leading)
            } else if isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyView()
            }

            Spacer(minLength: Const.space4)

            Text(item.displayDescription())
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(Const.space12)
        .transaction { transaction in
            transaction.animation = nil
        }
        .task(id: renderID, priority: .utility) {
            await loadPreview()
        }
    }

    private var fileHeader: some View {
        HStack(spacing: Const.space4) {
            Image(systemName: "doc.text")
                .font(.system(size: 10))
                .foregroundStyle(.blue)

            if let path = item.firstMarkdownPath {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.bottom, 2)
    }

    private func loadPreview() async {
        let targetRenderID = renderID
        isLoading = true
        if fallbackText.isEmpty {
            fallbackText = initialFallbackText
        }

        let markdownPath = sourceText == nil ? item.firstMarkdownPath : nil
        let task = Task.detached(priority: .utility) { [sourceText, markdownPath, maxLength] () -> (AttributedString?, String)? in
            guard !Task.isCancelled else { return nil }
            let source = sourceText ?? markdownPath.flatMap {
                MarkdownPreviewRenderer.readMarkdownFileText(atPath: $0)
            }
            guard let source, !source.isEmpty, !Task.isCancelled else { return nil }
            let result = MarkdownPreviewRenderer.render(source, maxLength: maxLength)
            guard !Task.isCancelled else { return nil }
            let rendered = result.attributedContent
            let attributed = try? AttributedString(rendered, including: \.appKit)
            let fallback = rendered.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return (attributed, fallback)
        }

        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, targetRenderID == renderID else { return }
        isLoading = false
        guard let result else { return }
        renderedPreview = result.0
        renderedPreviewID = targetRenderID
        if !result.1.isEmpty {
            fallbackText = result.1
        }
    }
}

#Preview {
    LargeTextPreviewView(
        text: String(repeating: "这是一段测试文本。", count: 10000),
        totalLength: 100000
    )
    .frame(width: 400, height: 300)
    .padding()
}
