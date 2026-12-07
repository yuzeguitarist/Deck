// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

/// Text preview: not truncated by default; extremely large text keeps a hard cap to protect performance and memory.
struct LargeTextPreviewView: View {
    let text: String
    let totalLength: Int
    var edgeToEdge: Bool = false
    var textHorizontalInset: CGFloat = 12
    var textVerticalInset: CGFloat = 10
    var scrollContentInsets: NSEdgeInsets = NSEdgeInsets()
    var truncationNoticeBottomPadding: CGFloat = 0

    @State private var vm = DeckViewModel.shared
    @Environment(\.colorScheme) private var colorScheme

    /// Hard cap on displayed characters. Previews show as much as possible, but an upper bound is still
    /// needed so huge text cannot make NSTextStorage and layout memory unbounded.
    private let maxDisplayChars = 2_000_000

    private var displayPayload: (text: String, isTruncated: Bool) {
        makeDisplayText(for: regexPattern)
    }

    private var regexPattern: String? {
        let trimmed = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let isExplicitRegex = trimmed.hasPrefix("/") && trimmed.hasSuffix("/") && trimmed.count > 2
        if isExplicitRegex {
            return String(trimmed.dropFirst().dropLast())
        }

        return DeckUserDefaults.searchMode == .regex ? trimmed : nil
    }

    private var highlightColor: NSColor {
        switch colorScheme {
        case .dark:
            return NSColor(red: 1.0, green: 0.88, blue: 0.3, alpha: 0.6)
        default:
            return NSColor(red: 1.0, green: 0.95, blue: 0.6, alpha: 0.75)
        }
    }

    var body: some View {
        let payload = displayPayload

        VStack(alignment: .leading, spacing: edgeToEdge ? Const.space6 : Const.space8) {
            HighlightableScrollTextView(
                text: payload.text,
                highlightPattern: regexPattern,
                highlightColor: highlightColor,
                font: NSFont.systemFont(ofSize: 13),
                textInset: NSSize(width: textHorizontalInset, height: textVerticalInset),
                scrollContentInsets: scrollContentInsets
            )
            .frame(minHeight: 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .layoutPriority(1)

            if payload.isTruncated {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle")
                    Text("内容过长，已截断（共 \(formatCount(totalLength)) 字符）")
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.horizontal, edgeToEdge ? textHorizontalInset : 0)
                .padding(.bottom, truncationNoticeBottomPadding)
            }
        }
    }

    private func makeDisplayText(for pattern: String?) -> (text: String, isTruncated: Bool) {
        // Use totalLength to avoid calling String.count on huge text (can be O(n)).
        guard totalLength > maxDisplayChars else {
            return (text, false)
        }

        guard let pattern,
              let regex = RegexCache.shared.regex(for: pattern) else {
            return (String(text.prefix(maxDisplayChars)), true)
        }

        let fullRange = NSRange(text.startIndex..., in: text)
        if let match = regex.firstMatch(in: text, options: [], range: fullRange),
           let matchRange = Range(match.range, in: text) {
            let matchOffset = text.distance(from: text.startIndex, to: matchRange.lowerBound)
            if matchOffset < maxDisplayChars {
                return (String(text.prefix(maxDisplayChars)), true)
            }

            let context = maxDisplayChars / 4
            let startIndex = text.index(matchRange.lowerBound, offsetBy: -context, limitedBy: text.startIndex) ?? text.startIndex
            let endIndex = text.index(startIndex, offsetBy: maxDisplayChars, limitedBy: text.endIndex) ?? text.endIndex
            return (String(text[startIndex..<endIndex]), true)
        }

        return (String(text.prefix(maxDisplayChars)), true)
    }

    private func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }
}

// MARK: - Regex Highlight Text

private struct HighlightableScrollTextView: NSViewRepresentable {
    let text: String
    let highlightPattern: String?
    let highlightColor: NSColor
    let font: NSFont
    let textInset: NSSize
    let scrollContentInsets: NSEdgeInsets

    private static let maxEagerLayoutCharacterCount = 120_000
    private static let maxLazyDocumentHeight: CGFloat = 200_000

    final class TrackingClipView: NSClipView {
        var onGeometryChange: (() -> Void)?

        override func setFrameSize(_ newSize: NSSize) {
            let oldSize = frame.size
            super.setFrameSize(newSize)
            if abs(oldSize.width - newSize.width) > 0.5 || abs(oldSize.height - newSize.height) > 0.5 {
                onGeometryChange?()
            }
        }

        override func setBoundsSize(_ newSize: NSSize) {
            let oldSize = bounds.size
            super.setBoundsSize(newSize)
            if abs(oldSize.width - newSize.width) > 0.5 || abs(oldSize.height - newSize.height) > 0.5 {
                onGeometryChange?()
            }
        }
    }

    final class Coordinator {
        var textView: NSTextView?
        var lastText: String = ""
        var lastPattern: String?
        var lastColorKey: String = ""
        var version: UInt64 = 0
        var highlightWorkItem: DispatchWorkItem?
        var lastViewportWidth: CGFloat = 0
        var lastViewportHeight: CGFloat = 0
        var lastTextInset: NSSize = .zero
        var lastScrollContentInsets: NSEdgeInsets = NSEdgeInsets()
        var desiredScrollContentInsets: NSEdgeInsets = NSEdgeInsets()
        var isApplyingScrollableLayout = false
        var hasPendingGeometryLayout = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = TrackingClipView()
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.contentInsets = scrollContentInsets
        scrollView.wantsLayer = true
        scrollView.layer?.backgroundColor = NSColor.clear.cgColor
        clipView.wantsLayer = true
        clipView.layer?.backgroundColor = NSColor.clear.cgColor

        let textView = NSTextView()
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.textContainerInset = textInset
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.font = font
        textView.textColor = NSColor.textColor
        textView.layoutManager?.allowsNonContiguousLayout = true
        // Allow Cmd+F; important because long text is not truncated.
        textView.usesFindBar = true
        Self.disableAutomaticTextChecking(for: textView)

        scrollView.documentView = textView
        scrollView.verticalScroller?.controlSize = .small
        context.coordinator.textView = textView
        context.coordinator.desiredScrollContentInsets = scrollContentInsets
        let coordinator = context.coordinator
        clipView.onGeometryChange = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            guard !coordinator.isApplyingScrollableLayout, !coordinator.hasPendingGeometryLayout else { return }
            coordinator.hasPendingGeometryLayout = true
            DispatchQueue.main.async {
                coordinator.hasPendingGeometryLayout = false
                guard coordinator.textView === textView else { return }
                if let scrollView = textView.enclosingScrollView {
                    Self.applyScrollContentInsetsIfNeeded(coordinator.desiredScrollContentInsets, to: scrollView)
                }
                Self.prewarmScrollableLayout(for: textView, coordinator: coordinator)
            }
        }

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }

        context.coordinator.desiredScrollContentInsets = scrollContentInsets

        textView.textContainerInset = textInset
        Self.applyScrollContentInsetsIfNeeded(scrollContentInsets, to: nsView)

        let viewportWidth = max(nsView.contentView.bounds.width, 1)
        let viewportHeight = max(nsView.contentView.bounds.height, 1)
        let viewportChanged = abs(context.coordinator.lastViewportWidth - viewportWidth) > 0.5
        let viewportHeightChanged = abs(context.coordinator.lastViewportHeight - viewportHeight) > 0.5
        let insetChanged = context.coordinator.lastTextInset != textInset
        let scrollInsetChanged = !Self.edgeInsetsEqual(context.coordinator.lastScrollContentInsets, scrollContentInsets)

        let colorKey = highlightColorKey(highlightColor)
        let textChanged = context.coordinator.lastText != text
        let patternChanged = context.coordinator.lastPattern != highlightPattern
        let colorChanged = context.coordinator.lastColorKey != colorKey
        let needsUpdate = textChanged || patternChanged || colorChanged

        guard needsUpdate || viewportChanged || viewportHeightChanged || insetChanged || scrollInsetChanged else { return }

        context.coordinator.lastViewportWidth = viewportWidth
        context.coordinator.lastViewportHeight = viewportHeight
        context.coordinator.lastTextInset = textInset
        context.coordinator.lastScrollContentInsets = scrollContentInsets

        if !needsUpdate {
            Self.prewarmScrollableLayout(for: textView, coordinator: context.coordinator)
            return
        }

        context.coordinator.highlightWorkItem?.cancel()
        context.coordinator.highlightWorkItem = nil
        context.coordinator.version &+= 1
        let version = context.coordinator.version

        // Always set base string first (fast path, no heavy regex on main).
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.textColor
        ]
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: baseAttrs))
        Self.prewarmScrollableLayout(for: textView, coordinator: context.coordinator)

        context.coordinator.lastText = text
        context.coordinator.lastPattern = highlightPattern
        context.coordinator.lastColorKey = colorKey

        guard let pattern = highlightPattern, !pattern.isEmpty,
              let regex = RegexCache.shared.regex(for: pattern) else {
            return
        }

        // Highlight work off-main (cap scan + match count for performance).
        let maxScanUTF16 = 400_000
        let maxMatches = 800
        let fullLength = textView.textStorage?.length ?? 0
        let searchRange = NSRange(location: 0, length: min(fullLength, maxScanUTF16))
        let highlight = highlightColor

        let workItem = Self.makeHighlightWorkItem(
            text: text,
            regex: regex,
            searchRange: searchRange,
            maxMatches: maxMatches,
            highlight: highlight,
            coordinator: context.coordinator,
            textView: textView,
            version: version
        )
        context.coordinator.highlightWorkItem = workItem
        DispatchQueue.global(qos: .userInitiated).async(execute: workItem)
    }

    private nonisolated static func makeHighlightWorkItem(
        text: String,
        regex: NSRegularExpression,
        searchRange: NSRange,
        maxMatches: Int,
        highlight: NSColor,
        coordinator: Coordinator,
        textView: NSTextView,
        version: UInt64
    ) -> DispatchWorkItem {
        DispatchWorkItem {
            var ranges: [NSRange] = []
            ranges.reserveCapacity(64)
            var first: NSRange?

            regex.enumerateMatches(in: text, options: [], range: searchRange) { match, _, stop in
                guard let match else { return }
                ranges.append(match.range)
                if first == nil { first = match.range }
                if ranges.count >= maxMatches {
                    stop.pointee = true
                }
            }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard coordinator.textView === textView else { return }
                    guard coordinator.version == version else { return }
                    guard let storage = textView.textStorage, !ranges.isEmpty else { return }

                    storage.beginEditing()
                    for range in ranges {
                        storage.addAttribute(.backgroundColor, value: highlight, range: range)
                    }
                    storage.endEditing()

                    if let first {
                        textView.scrollRangeToVisible(first)
                    }
                }
            }
        }
    }

    private static func prewarmScrollableLayout(for textView: NSTextView, coordinator: Coordinator? = nil) {
        guard coordinator?.isApplyingScrollableLayout != true else { return }
        guard let scrollView = textView.enclosingScrollView,
              let container = textView.textContainer,
              let layoutManager = textView.layoutManager else { return }

        coordinator?.isApplyingScrollableLayout = true
        defer {
            coordinator?.isApplyingScrollableLayout = false
        }

        let viewportSize = scrollView.contentView.bounds.size
        let contentInsets = scrollView.contentInsets
        let targetWidth = max(viewportSize.width, 1)
        let provisionalHeight = max(textView.frame.height, viewportSize.height, 1)
        if abs(textView.frame.width - targetWidth) > 0.5 || abs(textView.frame.height - provisionalHeight) > 0.5 {
            textView.setFrameSize(NSSize(width: targetWidth, height: provisionalHeight))
        }

        let textLength = textView.textStorage?.length ?? 0
        guard textLength <= Self.maxEagerLayoutCharacterCount else {
            let lazyHeight = min(max(textView.frame.height, viewportSize.height, 1), Self.maxLazyDocumentHeight)
            let lazySize = NSSize(width: targetWidth, height: lazyHeight)
            if abs(textView.frame.width - lazySize.width) > 0.5 || abs(textView.frame.height - lazySize.height) > 0.5 {
                textView.setFrameSize(lazySize)
            }
            return
        }

        layoutManager.ensureLayout(for: container)
        let usedRect = layoutManager.usedRect(for: container)
        let inset = textView.textContainerInset
        let targetHeight = max(
            viewportSize.height,
            ceil(usedRect.height + inset.height * 2 + contentInsets.top + contentInsets.bottom)
        )
        let targetSize = NSSize(width: targetWidth, height: targetHeight)

        if abs(textView.frame.width - targetSize.width) > 0.5 || abs(textView.frame.height - targetSize.height) > 0.5 {
            textView.setFrameSize(targetSize)
        }
    }

    private static func disableAutomaticTextChecking(for textView: NSTextView) {
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
    }

    private static func applyScrollContentInsetsIfNeeded(_ desiredInsets: NSEdgeInsets, to scrollView: NSScrollView) {
        guard !edgeInsetsEqual(scrollView.contentInsets, desiredInsets) else { return }
        scrollView.contentInsets = desiredInsets
    }

    private static func edgeInsetsEqual(_ lhs: NSEdgeInsets, _ rhs: NSEdgeInsets) -> Bool {
        abs(lhs.top - rhs.top) < 0.5 &&
        abs(lhs.left - rhs.left) < 0.5 &&
        abs(lhs.bottom - rhs.bottom) < 0.5 &&
        abs(lhs.right - rhs.right) < 0.5
    }

    private func highlightColorKey(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        return String(
            format: "%.3f-%.3f-%.3f-%.3f",
            rgb.redComponent,
            rgb.greenComponent,
            rgb.blueComponent,
            rgb.alphaComponent
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.highlightWorkItem?.cancel()
        coordinator.highlightWorkItem = nil
        coordinator.hasPendingGeometryLayout = false
        coordinator.isApplyingScrollableLayout = false
        // Clear textStorage eagerly so large text is released as soon as the view is torn down (NSTextStorage can otherwise retain a lot of memory).
        if let clipView = nsView.contentView as? TrackingClipView {
            clipView.onGeometryChange = nil
        }
        if let textView = coordinator.textView {
            textView.delegate = nil
            textView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        }
        nsView.documentView = nil
        coordinator.textView = nil
    }
}

// MARK: - Markdown File Preview

/// Markdown file preview; pre-parsed and cached.
struct MarkdownFilePreviewView: View {
    let filePath: String
    var maxLength: Int = MarkdownPreviewRenderer.defaultMaxLength
    var textHorizontalInset: CGFloat = 18
    var textVerticalInset: CGFloat = 16
    var scrollContentInsets: NSEdgeInsets = NSEdgeInsets()

    @State private var renderResult: MarkdownPreviewRenderResult?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var renderTask: Task<(MarkdownPreviewRenderResult?, String?), Never>?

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
            } else if let error = loadError {
                VStack(spacing: Const.space8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 24))
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let renderResult {
                    if renderResult.containsTables && !renderResult.containsLaTeX {
                        MarkdownPreviewBlocksScrollView(
                            blocks: renderResult.blocks,
                            textHorizontalInset: textHorizontalInset,
                            textVerticalInset: textVerticalInset,
                            scrollContentInsets: scrollContentInsets
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        MarkdownTextKitPreviewView(
                            attributedText: renderResult.attributedContent,
                            textInset: NSSize(width: textHorizontalInset, height: textVerticalInset),
                            scrollContentInsets: scrollContentInsets
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    Text(verbatim: "无法渲染 Markdown")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: filePath) {
            await loadAndRenderMarkdown()
        }
        .onDisappear {
            // Release large objects on disappear so memory does not stay high after the preview closes.
            renderTask?.cancel()
            renderTask = nil
            renderResult = nil
            loadError = nil
            isLoading = false
        }
    }

    private func loadAndRenderMarkdown() async {
        isLoading = true
        loadError = nil
        renderResult = nil

        // Cancel the parse task when the view disappears or the file changes, so a finished background parse does not write large objects back into State.
        renderTask?.cancel()

        let task = Task.detached(priority: .userInitiated) { [filePath, maxLength] () -> (MarkdownPreviewRenderResult?, String?) in
            do {
                if Task.isCancelled { return (nil, nil) }
                let url = URL(fileURLWithPath: filePath)
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let maxBytes = MarkdownPreviewRenderer.fileReadLimitBytes
                let data = try handle.read(upToCount: maxBytes) ?? Data()

                if Task.isCancelled { return (nil, nil) }
                let text = String(decoding: data, as: UTF8.self)
                let didTruncate = data.count >= maxBytes

                let rendered = MarkdownPreviewRenderer.render(
                    text,
                    maxLength: maxLength,
                    forceTruncated: didTruncate,
                    preferInteractiveTables: true
                )
                return (rendered, nil)
            } catch {
                return (nil, "无法读取文件")
            }
        }
        renderTask = task
        let result = await task.value
        guard !Task.isCancelled else { return }

        renderResult = result.0
        loadError = result.1
        isLoading = false
    }
}

// MARK: - Markdown Text Preview

struct MarkdownTextPreviewView: View {
    let text: String
    var maxLength: Int = MarkdownPreviewRenderer.defaultMaxLength
    var textHorizontalInset: CGFloat = 18
    var textVerticalInset: CGFloat = 16
    var scrollContentInsets: NSEdgeInsets = NSEdgeInsets()

    @State private var renderResult: MarkdownPreviewRenderResult?
    @State private var isLoading = true
    @State private var renderTask: Task<MarkdownPreviewRenderResult, Never>?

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
            } else {
                if let renderResult {
                    if renderResult.containsTables && !renderResult.containsLaTeX {
                        MarkdownPreviewBlocksScrollView(
                            blocks: renderResult.blocks,
                            textHorizontalInset: textHorizontalInset,
                            textVerticalInset: textVerticalInset,
                            scrollContentInsets: scrollContentInsets
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        MarkdownTextKitPreviewView(
                            attributedText: renderResult.attributedContent,
                            textInset: NSSize(width: textHorizontalInset, height: textVerticalInset),
                            scrollContentInsets: scrollContentInsets
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    Text(verbatim: "无法渲染 Markdown")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: text) {
            await renderMarkdown()
        }
        .onDisappear {
            // Release large objects on disappear.
            renderTask?.cancel()
            renderTask = nil
            renderResult = nil
            isLoading = false
        }
    }

    private func renderMarkdown() async {
        isLoading = true
        renderResult = nil

        renderTask?.cancel()

        // Copy a snapshot so the detached task doesn't retain a huge shared buffer longer than needed.
        let snapshot = text
        let task = Task.detached(priority: .userInitiated) { [snapshot, maxLength] () -> MarkdownPreviewRenderResult in
            MarkdownPreviewRenderer.render(snapshot, maxLength: maxLength, preferInteractiveTables: true)
        }

        renderTask = task
        let result = await task.value
        guard !Task.isCancelled else { return }

        renderResult = result
        isLoading = false
    }
}

// MARK: - LaTeX Text Preview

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


private struct MarkdownPreviewBlocksScrollView: View {
    let blocks: [MarkdownPreviewBlock]
    let textHorizontalInset: CGFloat
    let textVerticalInset: CGFloat
    let scrollContentInsets: NSEdgeInsets

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(blocks) { block in
                    Group {
                        switch block.content {
                        case .text(let attributedText):
                            MarkdownAttributedTextBlock(attributedText: attributedText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        case .separator:
                            MarkdownSeparatorBlock()
                        case .table(let table):
                            MarkdownTablePreviewView(table: table)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 4)
                        }
                    }
                    .padding(.top, block.id == 0 || block.isContinuation ? 0 : Const.space6)
                }
            }
            .padding(.leading, textHorizontalInset + scrollContentInsets.left)
            .padding(.trailing, textHorizontalInset + scrollContentInsets.right)
            .padding(.top, textVerticalInset + scrollContentInsets.top)
            .padding(.bottom, textVerticalInset + scrollContentInsets.bottom)
        }
        .background(Color.clear)
    }
}

private struct MarkdownSeparatorBlock: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.12))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
    }
}

private struct MarkdownAttributedTextBlock: View {
    let attributedText: NSAttributedString

    private var swiftAttributedText: AttributedString {
        (try? AttributedString(attributedText, including: \.appKit)) ?? AttributedString(attributedText.string)
    }

    var body: some View {
        Text(swiftAttributedText)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownTablePreviewView: View {
    let table: MarkdownPreviewTable
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let layout = makeLayout()

        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(layout.headers.indices, id: \.self) { column in
                            tableCell(
                                layout.headers[column],
                                column: column,
                                columnCount: layout.headers.count,
                                columnWidth: layout.columnWidths[column],
                                alignment: layout.alignments[column],
                                isHeader: true,
                                rowIndex: 0,
                                rowHeight: layout.headerRowHeight
                            )
                        }
                    }

                    ForEach(layout.rows.indices, id: \.self) { rowIndex in
                        HStack(alignment: .top, spacing: 0) {
                            let row = layout.rows[rowIndex]
                            let rowHeight = layout.bodyRowHeights[rowIndex]
                            ForEach(layout.headers.indices, id: \.self) { column in
                                tableCell(
                                    column < row.count ? row[column] : "",
                                    column: column,
                                    columnCount: layout.headers.count,
                                    columnWidth: layout.columnWidths[column],
                                    alignment: layout.alignments[column],
                                    isHeader: false,
                                    rowIndex: rowIndex,
                                    rowHeight: rowHeight
                                )
                            }
                        }
                    }

                    if table.omittedRowCount > 0 {
                        let omittedRowsText = MarkdownTableLocalization.omittedRows(table.omittedRowCount)
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(layout.headers.indices, id: \.self) { column in
                                tableCell(
                                    column == 0 ? "…" : (column == 1 ? omittedRowsText : ""),
                                    column: column,
                                    columnCount: layout.headers.count,
                                    columnWidth: layout.columnWidths[column],
                                    alignment: layout.alignments[column],
                                    isHeader: false,
                                    rowIndex: layout.rows.count,
                                    rowHeight: layout.omittedRowHeight
                                )
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 1)
                }
                .padding(.bottom, 20)
            }
        }
    }

    private func tableCell(
        _ text: String,
        column: Int,
        columnCount: Int,
        columnWidth: CGFloat,
        alignment: MarkdownTableAlignment,
        isHeader: Bool,
        rowIndex: Int,
        rowHeight: CGFloat
    ) -> some View {
        let attributed = inlineAttributedText(text, isHeader: isHeader)
        return Text(attributed)
            .textSelection(.enabled)
            .lineLimit(lineLimit(for: rowHeight, isHeader: isHeader))
            .multilineTextAlignment(textAlignment(for: alignment))
            .padding(.horizontal, 10)
            .padding(.vertical, isHeader ? 8 : 7)
            .frame(
                width: columnWidth,
                height: rowHeight,
                alignment: frameAlignment(for: alignment)
            )
            .background(cellBackground(isHeader: isHeader, rowIndex: rowIndex))
            .overlay(alignment: .trailing) {
                if column < columnCount - 1 {
                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                        .frame(width: 1)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
                    .frame(height: 1)
            }
    }

    private struct TableLayout {
        let headers: [String]
        let rows: [[String]]
        let alignments: [MarkdownTableAlignment]
        let columnWidths: [CGFloat]
        let headerRowHeight: CGFloat
        let bodyRowHeights: [CGFloat]
        let omittedRowHeight: CGFloat
    }

    private func makeLayout() -> TableLayout {
        let columnCount = table.columnCount

        guard columnCount > 0 else {
            return TableLayout(
                headers: [],
                rows: [],
                alignments: [],
                columnWidths: [],
                headerRowHeight: defaultRowHeight(isHeader: true),
                bodyRowHeights: [],
                omittedRowHeight: defaultRowHeight(isHeader: false)
            )
        }

        let renderedColumnCount = min(columnCount, 24)
        let renderedHeaders: [String]
        let renderedRows: [[String]]
        let renderedAlignments: [MarkdownTableAlignment]

        if columnCount > renderedColumnCount {
            renderedHeaders = Array(table.headers.prefix(renderedColumnCount - 1)) + [MarkdownTableLocalization.additionalColumns(columnCount - renderedColumnCount + 1)]
            renderedRows = table.rows.map { Array($0.prefix(renderedColumnCount - 1)) + ["…"] }
            renderedAlignments = Array(table.alignments.prefix(renderedColumnCount - 1)) + [.leading]
        } else {
            renderedHeaders = table.headers
            renderedRows = table.rows
            renderedAlignments = table.alignments
        }

        let sampleRows = renderedRows.prefix(24)
        let columnWidths = renderedHeaders.indices.map { index in
            let headerWidth = tableDisplayWidth(renderedHeaders[index])
            let bodyWidth = sampleRows.map { tableDisplayWidth(index < $0.count ? $0[index] : "") }.max() ?? 0
            let displayWidth = max(headerWidth, bodyWidth)
            return min(260, max(96, CGFloat(displayWidth) * 6.4 + 34))
        }
        let headerRowHeight = rowHeight(
            for: renderedHeaders,
            isHeader: true,
            columnWidths: columnWidths
        )
        let bodyRowHeights = renderedRows.map {
            rowHeight(for: $0, isHeader: false, columnWidths: columnWidths)
        }
        let omittedRowHeight = rowHeight(
            for: ["…", MarkdownTableLocalization.omittedRows(table.omittedRowCount)] + Array(repeating: "", count: max(0, renderedHeaders.count - 2)),
            isHeader: false,
            columnWidths: columnWidths
        )

        return TableLayout(
            headers: renderedHeaders,
            rows: renderedRows,
            alignments: renderedAlignments,
            columnWidths: columnWidths,
            headerRowHeight: headerRowHeight,
            bodyRowHeights: bodyRowHeights,
            omittedRowHeight: omittedRowHeight
        )
    }

    private func rowHeight(for cells: [String], isHeader: Bool, columnWidths: [CGFloat]) -> CGFloat {
        let maxLines = cells.indices.map { column in
            estimatedLineCount(
                for: column < cells.count ? cells[column] : "",
                column: column,
                columnWidths: columnWidths
            )
        }.max() ?? 1

        let lineHeight: CGFloat = isHeader ? 18 : 17
        let verticalPadding: CGFloat = isHeader ? 16 : 14
        let minimumHeight = defaultRowHeight(isHeader: isHeader)
        let maximumLines = isHeader ? 2 : 4
        let clampedLines = min(max(1, maxLines), maximumLines)
        return max(minimumHeight, CGFloat(clampedLines) * lineHeight + verticalPadding)
    }

    private func estimatedLineCount(for text: String, column: Int, columnWidths: [CGFloat]) -> Int {
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return 1 }

        let width = column < columnWidths.count ? columnWidths[column] : 120
        let usableWidth = max(32, width - 20)
        let approximateCharactersPerLine = max(6, Int(usableWidth / 7.2))
        let displayWidth = tableDisplayWidth(cleaned)
        return Int(ceil(Double(displayWidth) / Double(approximateCharactersPerLine)))
    }

    private func lineLimit(for rowHeight: CGFloat, isHeader: Bool) -> Int {
        let lineHeight: CGFloat = isHeader ? 18 : 17
        let verticalPadding: CGFloat = isHeader ? 16 : 14
        return max(1, Int(floor(Double((rowHeight - verticalPadding) / lineHeight))))
    }

    private func defaultRowHeight(isHeader: Bool) -> CGFloat {
        isHeader ? 34 : 32
    }

    private func cellBackground(isHeader: Bool, rowIndex: Int) -> Color {
        if isHeader {
            return Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.06)
        }
        return rowIndex.isMultiple(of: 2)
            ? Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.025)
            : Color.clear
    }

    private func inlineAttributedText(_ text: String, isHeader: Bool) -> AttributedString {
        let rendered = MarkdownPreviewRenderer.renderTableCellInline(text, isHeader: isHeader)
        return (try? AttributedString(rendered, including: \.appKit)) ?? AttributedString(text)
    }

    private func frameAlignment(for alignment: MarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(for alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func tableDisplayWidth(_ text: String) -> Int {
        text.reduce(0) { result, character in
            guard let scalar = character.unicodeScalars.first else { return result + 1 }
            switch scalar.value {
            case 0x1100...0x115F,
                 0x2E80...0xA4CF,
                 0xAC00...0xD7A3,
                 0xF900...0xFAFF,
                 0xFE10...0xFE19,
                 0xFE30...0xFE6F,
                 0xFF00...0xFF60,
                 0xFFE0...0xFFE6:
                return result + 2
            default:
                return result + 1
            }
        }
    }
}

private struct MarkdownTextKitPreviewView: NSViewRepresentable {
    let attributedText: NSAttributedString
    let textInset: NSSize
    let scrollContentInsets: NSEdgeInsets

    final class TrackingClipView: NSClipView {
        var onGeometryChange: (() -> Void)?

        override func setFrameSize(_ newSize: NSSize) {
            let oldSize = frame.size
            super.setFrameSize(newSize)
            if abs(oldSize.width - newSize.width) > 0.5 || abs(oldSize.height - newSize.height) > 0.5 {
                onGeometryChange?()
            }
        }

        override func setBoundsSize(_ newSize: NSSize) {
            let oldSize = bounds.size
            super.setBoundsSize(newSize)
            if abs(oldSize.width - newSize.width) > 0.5 || abs(oldSize.height - newSize.height) > 0.5 {
                onGeometryChange?()
            }
        }
    }

    final class Coordinator {
        weak var textView: NSTextView?
        var lastAttributedText: NSAttributedString?
        var hardLineCount: Int?
        var lastViewportWidth: CGFloat = 0
        var lastViewportHeight: CGFloat = 0
        var lastTextInset: NSSize = .zero
        var lastScrollContentInsets: NSEdgeInsets = NSEdgeInsets()
        var desiredScrollContentInsets: NSEdgeInsets = NSEdgeInsets()
        var isApplyingScrollableLayout = false
        var hasPendingGeometryLayout = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = TrackingClipView()
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.contentInsets = scrollContentInsets
        scrollView.wantsLayer = true
        scrollView.layer?.backgroundColor = NSColor.clear.cgColor
        clipView.wantsLayer = true
        clipView.layer?.backgroundColor = NSColor.clear.cgColor

        let textView = NSTextView()
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.textContainerInset = textInset
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.layoutManager?.allowsNonContiguousLayout = true

        scrollView.documentView = textView
        scrollView.verticalScroller?.controlSize = .small
        context.coordinator.textView = textView
        context.coordinator.desiredScrollContentInsets = scrollContentInsets

        let coordinator = context.coordinator
        clipView.onGeometryChange = { [weak coordinator, weak textView] in
            guard let coordinator, textView != nil else { return }
            guard !coordinator.isApplyingScrollableLayout, !coordinator.hasPendingGeometryLayout else { return }
            coordinator.hasPendingGeometryLayout = true
            DispatchQueue.main.async { [weak coordinator, weak textView] in
                guard let coordinator else { return }
                defer { coordinator.hasPendingGeometryLayout = false }
                guard let textView, coordinator.textView === textView else { return }
                if let scrollView = textView.enclosingScrollView {
                    Self.applyScrollContentInsetsIfNeeded(coordinator.desiredScrollContentInsets, to: scrollView)
                }
                Self.prewarmScrollableLayout(for: textView, coordinator: coordinator)
            }
        }

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }

        context.coordinator.desiredScrollContentInsets = scrollContentInsets

        if textView.textContainerInset != textInset {
            textView.textContainerInset = textInset
        }
        Self.applyScrollContentInsetsIfNeeded(scrollContentInsets, to: nsView)

        let viewportWidth = max(nsView.contentView.bounds.width, 1)
        let viewportHeight = max(nsView.contentView.bounds.height, 1)
        let viewportChanged = abs(context.coordinator.lastViewportWidth - viewportWidth) > 0.5
        let viewportHeightChanged = abs(context.coordinator.lastViewportHeight - viewportHeight) > 0.5
        let insetChanged = context.coordinator.lastTextInset != textInset
        let scrollInsetChanged = !Self.edgeInsetsEqual(context.coordinator.lastScrollContentInsets, scrollContentInsets)
        let contentChanged: Bool
        if let lastAttributedText = context.coordinator.lastAttributedText {
            contentChanged = lastAttributedText !== attributedText
        } else {
            contentChanged = true
        }

        guard contentChanged || viewportChanged || viewportHeightChanged || insetChanged || scrollInsetChanged else {
            return
        }

        context.coordinator.lastViewportWidth = viewportWidth
        context.coordinator.lastViewportHeight = viewportHeight
        context.coordinator.lastTextInset = textInset
        context.coordinator.lastScrollContentInsets = scrollContentInsets

        if contentChanged {
            textView.textStorage?.setAttributedString(attributedText)
            context.coordinator.lastAttributedText = attributedText
            context.coordinator.hardLineCount = nil
        }

        Self.prewarmScrollableLayout(for: textView, coordinator: context.coordinator)
    }

    private static func prewarmScrollableLayout(for textView: NSTextView, coordinator: Coordinator) {
        guard !coordinator.isApplyingScrollableLayout else { return }
        guard let scrollView = textView.enclosingScrollView,
              let container = textView.textContainer,
              let layoutManager = textView.layoutManager else { return }

        let viewportSize = scrollView.contentView.bounds.size
        // A provisional viewport must not lay out the document at one-point width.
        guard viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > max(textView.textContainerInset.width * 2, 1),
              viewportSize.height > 0 else { return }

        // Resizing the document tiles NSScrollView and changes the clip geometry.
        // Those changes belong to this layout pass and must not enqueue another.
        coordinator.isApplyingScrollableLayout = true
        defer { coordinator.isApplyingScrollableLayout = false }

        let contentInsets = scrollView.contentInsets
        let targetWidth = viewportSize.width
        let provisionalHeight = max(textView.frame.height, viewportSize.height, 1)
        if abs(textView.frame.width - targetWidth) > 0.5 || abs(textView.frame.height - provisionalHeight) > 0.5 {
            textView.setFrameSize(NSSize(width: targetWidth, height: provisionalHeight))
        }

        let textLength = textView.textStorage?.length ?? 0
        let didWarmFullLayout = textLength <= 50_000
        if didWarmFullLayout {
            layoutManager.ensureLayout(for: container)
        } else {
            // Asking for the total glyph count can generate glyphs for the entire document.
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 4_096))
        }
        let usedRect = layoutManager.usedRect(for: container)
        let inset = textView.textContainerInset
        let contentHeight: CGFloat
        if didWarmFullLayout {
            contentHeight = usedRect.height
        } else {
            // The hard-line count changes with text, not with the viewport.
            let hardLineCount = coordinator.hardLineCount ?? countHardLines(in: textView.string)
            coordinator.hardLineCount = hardLineCount
            let estimatedColumns = max(Int(targetWidth / 7.0), 24)
            let wrappedLineCount = Int(ceil(Double(textLength) / Double(estimatedColumns)))
            let estimatedHeight = CGFloat(max(wrappedLineCount, hardLineCount)) * 18
            contentHeight = max(usedRect.height, estimatedHeight)
        }
        let targetHeight = max(
            viewportSize.height,
            ceil(contentHeight + inset.height * 2 + contentInsets.top + contentInsets.bottom)
        )
        let targetSize = NSSize(width: targetWidth, height: targetHeight)

        if abs(textView.frame.width - targetSize.width) > 0.5 || abs(textView.frame.height - targetSize.height) > 0.5 {
            textView.setFrameSize(targetSize)
        }

    }

    private static func countHardLines(in text: String) -> Int {
        var lineCount = 1
        var precedingCR = false
        for unit in text.utf16 {
            switch unit {
            case 0x000A where !precedingCR, 0x000D, 0x0085, 0x2028, 0x2029:
                lineCount += 1
            default:
                break
            }
            precedingCR = unit == 0x000D
        }
        return lineCount
    }

    private static func applyScrollContentInsetsIfNeeded(_ desiredInsets: NSEdgeInsets, to scrollView: NSScrollView) {
        guard !edgeInsetsEqual(scrollView.contentInsets, desiredInsets) else { return }
        scrollView.contentInsets = desiredInsets
    }

    private static func edgeInsetsEqual(_ lhs: NSEdgeInsets, _ rhs: NSEdgeInsets) -> Bool {
        abs(lhs.top - rhs.top) < 0.5 &&
        abs(lhs.left - rhs.left) < 0.5 &&
        abs(lhs.bottom - rhs.bottom) < 0.5 &&
        abs(lhs.right - rhs.right) < 0.5
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        if let clipView = nsView.contentView as? TrackingClipView {
            clipView.onGeometryChange = nil
        }
        coordinator.hasPendingGeometryLayout = false
        coordinator.isApplyingScrollableLayout = false
        if let textView = coordinator.textView {
            textView.delegate = nil
            textView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        }
        nsView.documentView = nil
        coordinator.textView = nil
        coordinator.lastAttributedText = nil
        coordinator.hardLineCount = nil
    }
}

// MARK: - Markdown Card Preview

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
