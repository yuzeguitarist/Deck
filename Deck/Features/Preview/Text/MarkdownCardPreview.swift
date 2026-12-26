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

    /// A card has room for this many columns of a table beside each other.
    private nonisolated static let tableColumns = 3

    /// Previews rendered lately, so a card that scrolls back into sight shows its preview at once.
    private static let renderedCache: NSCache<NSString, RenderedPreview> = {
        let cache = NSCache<NSString, RenderedPreview>()
        cache.countLimit = 128
        return cache
    }()

    private nonisolated struct SendableRendered: @unchecked Sendable {
        let attributed: AttributedString?
        let nsAttributed: NSAttributedString
        let fallback: String
    }

    private final class RenderedPreview {
        let attributed: AttributedString?
        let nsAttributed: NSAttributedString?
        let fallback: String

        init(attributed: AttributedString?, nsAttributed: NSAttributedString?, fallback: String) {
            self.attributed = attributed
            self.nsAttributed = nsAttributed
            self.fallback = fallback
        }
    }

    static func clearRenderedCache() {
        renderedCache.removeAllObjects()
    }

    /// The formatted text of a card at once. Nil when it has formulas, which take longer to draw.
    static func cardAttributed(sourceText: String, maxLength: Int, isDark: Bool) -> NSAttributedString? {
        let cacheKey = "\(isDark ? 1 : 0):\(maxLength):\(sourceText)" as NSString
        if let known = renderedCache.object(forKey: cacheKey)?.nsAttributed { return known }
        guard !sourceText.isEmpty, !LaTeXPreviewRenderer.containsLaTeX(sourceText) else { return nil }
        let rendered = MarkdownPreviewRenderer.render(sourceText, maxLength: maxLength, tableColumns: tableColumns).attributedContent
        renderedCache.setObject(
            RenderedPreview(
                attributed: try? AttributedString(rendered, including: \.appKit), nsAttributed: rendered,
                fallback: rendered.string.trimmingCharacters(in: .whitespacesAndNewlines)
            ),
            forKey: cacheKey
        )
        return rendered
    }

    /// Off-main Markdown rendering returning `NSAttributedString` for pure-AppKit `CATextLayer` cards.
    static func renderCardAttributed(
        sourceText: String?,
        markdownPath: String?,
        maxLength: Int,
        isDark: Bool
    ) async -> NSAttributedString? {
        let cacheKey = sourceText.map { "\(isDark ? 1 : 0):\(maxLength):\($0)" as NSString }
        if let cacheKey, let cached = renderedCache.object(forKey: cacheKey)?.nsAttributed {
            return cached
        }
        let task = Task.detached(priority: .userInitiated) { [sourceText, markdownPath, maxLength] () -> SendableRendered? in
            guard !Task.isCancelled else { return nil }
            let source = sourceText ?? markdownPath.flatMap {
                MarkdownPreviewRenderer.readMarkdownFileText(atPath: $0)
            }
            guard let source, !source.isEmpty, !Task.isCancelled else { return nil }
            let result = MarkdownPreviewRenderer.render(source, maxLength: maxLength, tableColumns: Self.tableColumns)
            guard !Task.isCancelled else { return nil }
            let rendered = result.attributedContent
            let attributed = try? AttributedString(rendered, including: \.appKit)
            let fallback = rendered.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return SendableRendered(attributed: attributed, nsAttributed: rendered, fallback: fallback)
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, let result else { return nil }
        if let cacheKey {
            renderedCache.setObject(
                RenderedPreview(attributed: result.attributed, nsAttributed: result.nsAttributed, fallback: result.fallback),
                forKey: cacheKey
            )
        }
        return result.nsAttributed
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
        let task = Task.detached(priority: .userInitiated) { [sourceText, markdownPath, maxLength] () -> SendableRendered? in
            guard !Task.isCancelled else { return nil }
            let source = sourceText ?? markdownPath.flatMap {
                MarkdownPreviewRenderer.readMarkdownFileText(atPath: $0)
            }
            guard let source, !source.isEmpty, !Task.isCancelled else { return nil }
            let result = MarkdownPreviewRenderer.render(source, maxLength: maxLength, tableColumns: Self.tableColumns)
            guard !Task.isCancelled else { return nil }
            let rendered = result.attributedContent
            let attributed = try? AttributedString(rendered, including: \.appKit)
            let fallback = rendered.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return SendableRendered(attributed: attributed, nsAttributed: rendered, fallback: fallback)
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
            Self.renderedCache.setObject(RenderedPreview(attributed: result.attributed, nsAttributed: result.nsAttributed, fallback: result.fallback), forKey: cacheKey)
        }
        renderedPreview = result.attributed
        renderedPreviewID = targetRenderID
        if !result.fallback.isEmpty {
            fallbackText = result.fallback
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
