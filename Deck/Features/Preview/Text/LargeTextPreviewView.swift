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
        // Stay in TextKit 2 (never access `.layoutManager`) to avoid TextKit 1 Whippet AGX GPU promotion.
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
              let textLayoutManager = textView.textLayoutManager,
              let contentManager = textLayoutManager.textContentManager else { return }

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

        textLayoutManager.ensureLayout(for: contentManager.documentRange)
        let usedRect = textLayoutManager.usageBoundsForTextContainer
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
