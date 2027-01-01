// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Formatted Markdown of the last previews. A text of ordinary length is formatted while the preview is
/// drawn for the first time, so neither its source nor an empty window shows before it.
enum MarkdownPreviewCache {
    /// Up to this length formatting takes a few milliseconds.
    private static let immediateLength = 24_000

    private final class Box {
        let result: MarkdownPreviewRenderResult
        init(_ result: MarkdownPreviewRenderResult) { self.result = result }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 6
        cache.totalCostLimit = 400_000
        return cache
    }()

    /// Formulas are pictures in the color of the appearance they were drawn in.
    private static func key(_ text: String) -> NSString {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return ((isDark ? "1" : "0") + text) as NSString
    }

    static func immediate(_ text: String) -> MarkdownPreviewRenderResult? {
        if let known = cache.object(forKey: key(text)) { return known.result }
        guard text.utf16.count <= immediateLength, !LaTeXPreviewRenderer.containsLaTeX(text) else { return nil }
        let result = MarkdownPreviewRenderer.render(text)
        store(result, for: text)
        return result
    }

    /// Formats a text of ordinary length off the main thread, before its preview asks for it.
    static func prepare(_ text: String) async {
        guard cache.object(forKey: key(text)) == nil, text.utf16.count <= immediateLength, !LaTeXPreviewRenderer.containsLaTeX(text) else { return }
        let result = await Task.detached(priority: .userInitiated) { MarkdownPreviewRenderer.render(text) }.value
        if !Task.isCancelled { store(result, for: text) }
    }

    static func store(_ result: MarkdownPreviewRenderResult, for text: String) {
        cache.setObject(Box(result), forKey: key(text), cost: text.utf16.count)
    }

    static func removeAll() {
        cache.removeAllObjects()
    }
}

/// Shows only when formatting takes long enough to notice, so an ordinary text appears without a flash of it.
private struct MarkdownLoadingIndicator: View {
    @State private var isShown = false

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .opacity(isShown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { isShown = true }
            }
    }
}

struct MarkdownTextPreviewView: View {
    let text: String
    var textHorizontalInset: CGFloat = 18
    var textVerticalInset: CGFloat = 16
    var ends = ScrollEnds()
    /// Gets the distance from the first line whenever the text scrolls.
    var onScroll: ((CGFloat) -> Void)?

    @State private var rendered: (text: String, result: MarkdownPreviewRenderResult)?

    var body: some View {
        let result = rendered.flatMap { $0.text == text ? $0.result : nil } ?? MarkdownPreviewCache.immediate(text)
        ZStack {
            if let result {
                MarkdownTextKitPreviewView(
                    attributedText: result.attributedContent,
                    textInset: NSSize(width: textHorizontalInset, height: textVerticalInset),
                    ends: ends,
                    onScroll: onScroll
                )
            } else {
                MarkdownLoadingIndicator()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: text) {
            if let result {
                // The cache may let go of it while it still shows.
                rendered = (text, result)
                return
            }
            let task = Task.detached(priority: .userInitiated) { [text] in MarkdownPreviewRenderer.render(text) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            MarkdownPreviewCache.store(result, for: text)
            rendered = (text, result)
        }
    }
}

struct MarkdownFilePreviewView: View {
    let filePath: String
    var textHorizontalInset: CGFloat = 18
    var textVerticalInset: CGFloat = 16
    var ends = ScrollEnds()

    private enum Content {
        case formatted(MarkdownPreviewRenderResult)
        case unreadable
    }

    @State private var loaded: (path: String, content: Content)?

    var body: some View {
        ZStack {
            switch loaded.flatMap({ $0.path == filePath ? $0.content : nil }) {
            case .formatted(let result):
                MarkdownTextKitPreviewView(
                    attributedText: result.attributedContent,
                    textInset: NSSize(width: textHorizontalInset, height: textVerticalInset),
                    ends: ends
                )
            case .unreadable:
                VStack(spacing: Const.space8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 24))
                        .foregroundStyle(.orange)
                    Text(NSLocalizedString("无法读取文件", comment: "Markdown preview: file unreadable"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            case nil:
                MarkdownLoadingIndicator()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: filePath) { await load() }
    }

    private func load() async {
        let task = Task.detached(priority: .userInitiated) { [filePath] () -> MarkdownPreviewRenderResult? in
            guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: filePath)) else { return nil }
            defer { try? handle.close() }
            let limit = MarkdownPreviewRenderer.fileReadLimitBytes
            guard let data = try? handle.read(upToCount: limit) ?? Data() else { return nil }
            return MarkdownPreviewRenderer.render(String(decoding: data, as: UTF8.self), forceTruncated: data.count >= limit)
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled else { return }
        loaded = (filePath, result.map(Content.formatted) ?? .unreadable)
    }
}
