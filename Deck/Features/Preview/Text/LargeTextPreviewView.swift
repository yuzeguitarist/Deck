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

    final class Coordinator {
        weak var documentView: ZeroAGXTextDocumentView?
        var observers: [NSObjectProtocol] = []
        var lastText: String = ""
        var lastPattern: String?
        var lastColorKey: String = ""
        var version: UInt64 = 0
        var highlightWorkItem: DispatchWorkItem?
        var lastTextInset: NSSize = .zero
        var lastScrollContentInsets: NSEdgeInsets = NSEdgeInsets()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ZeroAGXTextScrollView {
        let scrollView = ZeroAGXTextScrollView()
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
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.backgroundColor = NSColor.clear.cgColor

        let docView = ZeroAGXTextDocumentView(frame: .zero)
        docView.wrapsLines = true
        docView.textInset = textInset
        scrollView.documentView = docView
        scrollView.verticalScroller?.controlSize = .small

        let coordinator = context.coordinator
        coordinator.documentView = docView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            coordinator.observers.append(NotificationCenter.default.addObserver(
                forName: name,
                object: scrollView.contentView,
                queue: .main
            ) { [weak docView] _ in
                MainActor.assumeIsolated {
                    docView?.viewportDidChange()
                }
            })
        }
        return scrollView
    }

    func updateNSView(_ nsView: ZeroAGXTextScrollView, context: Context) {
        guard let docView = context.coordinator.documentView else { return }

        if context.coordinator.lastTextInset != textInset {
            context.coordinator.lastTextInset = textInset
            docView.textInset = textInset
        }
        if !Self.edgeInsetsEqual(context.coordinator.lastScrollContentInsets, scrollContentInsets) {
            context.coordinator.lastScrollContentInsets = scrollContentInsets
            nsView.contentInsets = scrollContentInsets
            docView.updateDocumentGeometry()
        }

        let colorKey = highlightColorKey(highlightColor)
        let textChanged = context.coordinator.lastText != text
        let patternChanged = context.coordinator.lastPattern != highlightPattern
        let colorChanged = context.coordinator.lastColorKey != colorKey
        guard textChanged || patternChanged || colorChanged else {
            docView.viewportDidChange()
            return
        }

        context.coordinator.highlightWorkItem?.cancel()
        context.coordinator.highlightWorkItem = nil
        context.coordinator.version &+= 1
        let version = context.coordinator.version

        if textChanged {
            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.textColor,
            ]
            docView.setAttributedText(NSAttributedString(string: text, attributes: baseAttrs))
        } else {
            docView.setBackgroundHighlights([], color: highlightColor)
        }

        context.coordinator.lastText = text
        context.coordinator.lastPattern = highlightPattern
        context.coordinator.lastColorKey = colorKey

        guard let pattern = highlightPattern, !pattern.isEmpty,
              let regex = RegexCache.shared.regex(for: pattern) else {
            return
        }

        let maxScanUTF16 = 400_000
        let maxMatches = 800
        let fullLength = docView.textContentStorage.textStorage?.length ?? 0
        let searchRange = NSRange(location: 0, length: min(fullLength, maxScanUTF16))
        let highlight = highlightColor

        let workItem = Self.makeHighlightWorkItem(
            text: text,
            regex: regex,
            searchRange: searchRange,
            maxMatches: maxMatches,
            highlight: highlight,
            coordinator: context.coordinator,
            docView: docView,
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
        docView: ZeroAGXTextDocumentView,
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
                    guard coordinator.documentView === docView,
                          coordinator.version == version,
                          !ranges.isEmpty else { return }
                    docView.setBackgroundHighlights(ranges, color: highlight)
                    if let first {
                        docView.scrollToUTF16Range(first)
                    }
                }
            }
        }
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

    static func dismantleNSView(_ nsView: ZeroAGXTextScrollView, coordinator: Coordinator) {
        coordinator.highlightWorkItem?.cancel()
        coordinator.highlightWorkItem = nil
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers = []
        if let docView = coordinator.documentView {
            docView.releaseTiles()
            docView.setAttributedText(NSAttributedString(string: ""))
        }
        nsView.documentView = nil
        coordinator.documentView = nil
    }
}
