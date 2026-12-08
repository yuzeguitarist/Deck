// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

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
                    Text("无法渲染 Markdown")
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
                return (nil, NSLocalizedString("无法读取文件", comment: "Markdown preview: file unreadable"))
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
                    Text("无法渲染 Markdown")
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
