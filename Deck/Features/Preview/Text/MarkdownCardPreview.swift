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

    /// Previews rendered lately, so a card that scrolls back into sight shows its preview at once.
    private static let renderedCache: NSCache<NSString, RenderedPreview> = {
        let cache = NSCache<NSString, RenderedPreview>()
        cache.countLimit = 64
        return cache
    }()

    private final class RenderedPreview {
        let attributed: AttributedString?
        let fallback: String

        init(attributed: AttributedString?, fallback: String) {
            self.attributed = attributed
            self.fallback = fallback
        }
    }

    static func clearRenderedCache() {
        renderedCache.removeAllObjects()
    }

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
        // A file can change on disk, so only text given to the card is kept. Formulas are drawn in the
        // colors of the appearance they were rendered in.
        let cacheKey = sourceText.map { text -> NSString in
            let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return "\(isDark ? 1 : 0):\(maxLength):\(text)" as NSString
        }
        if let cacheKey, let cached = Self.renderedCache.object(forKey: cacheKey) {
            isLoading = false
            renderedPreview = cached.attributed
            renderedPreviewID = targetRenderID
            if !cached.fallback.isEmpty {
                fallbackText = cached.fallback
            } else if fallbackText.isEmpty {
                fallbackText = initialFallbackText
            }
            return
        }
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
        if let cacheKey {
            Self.renderedCache.setObject(RenderedPreview(attributed: result.0, fallback: result.1), forKey: cacheKey)
        }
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
