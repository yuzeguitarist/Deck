// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

extension PreviewWindowContent {
    func shouldUseAppleStreamingLayout(for url: URL) -> Bool {
        if url.host?.lowercased() == "apple.co" {
            return linkResolvedAppleStreamingStyle
        }
        return AppleStreamingMetadataResolver.isCandidateURL(url)
    }

    @ViewBuilder
    var content: some View {
        if item.isMissingFile {
            missingFilePreviewContent
                .frame(height: heightMode.contentHeight)
        } else if let path = shownPath {
            FilePreview(
                path: path, topInset: files.count > 1 ? FileSwitcher.height : 0, copy: copyText, pdfScale: $pdfScaleMultiplier, barLook: $barLook
            )
                .id(path)
        } else if item.isFigmaClipboard {
            scrolling(FigmaClipboardPreviewView(item: item))
        } else {
            switch item.itemType {
            case .image:
                ClipboardImagePreviewView(picture: .clip(item))
                    .frame(maxWidth: .infinity)
                    .frame(height: heightMode.contentHeight)
            case .color:
                if let color = item.colorValue.flatMap(ColorNotation.init) {
                    ColorPreview(color: color, copy: copyText)
                        .frame(height: heightMode.contentHeight)
                }
            case .url:
                if let url = item.url {
                    linkContent(url)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .bottom) {
                            ProgressiveBlur(edge: .bottom)
                                .frame(height: PreviewChromeMetrics.footerHeight)
                        }
                }
            case .file:
                FileFallbackPreviewView(path: "", message: "无法读取文件")
                    .frame(height: heightMode.contentHeight)
            case .text, .richText, .code:
                if let soleValue {
                    RecognizedValuePreview(value: soleValue, source: item.searchText, copy: copyText)
                        .frame(height: heightMode.contentHeight)
                } else {
                    textContent
                }
            }
        }
    }

    /// Every text reaches to the edges of the preview and scrolls below the bar.
    @ViewBuilder
    private var textContent: some View {
        let ends = PreviewChromeMetrics.scrollEnds(top: 0)
        if smartState.isMarkdown {
            MarkdownTextPreviewView(text: item.searchText, ends: ends)
        } else if isLaTeXText {
            LaTeXTextPreviewView(text: item.searchText, ends: ends)
        } else if let language = smartState.analysis?.codeLanguage {
            CodePreview(text: item.searchText, language: language, copy: copyText)
        } else {
            LargeTextPreviewView(text: item.searchText, totalLength: item.contentLength, ends: ends)
        }
    }

    private var isLaTeXText: Bool {
        guard smartState.containsLaTeX else { return false }
        guard item.itemType == .code, let language = smartState.analysis?.codeLanguage else { return true }
        return language == .unknown && LaTeXPreviewRenderer.shouldPreferLaTeXPreview(overCodeDetectionFor: item.searchText)
    }

    @ViewBuilder
    private func linkContent(_ url: URL) -> some View {
        let detail = LinkPreviewDetailView(
            url: url, sourceURLForFooter: $linkSourceURLForFooter, resolvedAppleStreamingStyle: $linkResolvedAppleStreamingStyle
        )
        .id(url.absoluteString)
        if shouldUseAppleStreamingLayout(for: url) {
            detail
                .frame(maxWidth: .infinity)
                .frame(height: heightMode.contentHeight, alignment: .top)
        } else {
            scrolling(detail)
        }
    }

    private func scrolling(_ view: some View) -> some View {
        ScrollView {
            view.padding(Const.space16)
        }
        .frame(maxHeight: heightMode.contentHeight)
    }

    var missingFileMessage: String {
        if item.itemType == .image || item.isFileURLImage {
            return String(localized: "图片已被移动或删除", comment: "Missing image file message")
        }
        return String(localized: "文件已被移动或删除", comment: "Missing file message")
    }

    var missingFilePreviewContent: some View {
        VStack(spacing: Const.space8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
            Text(missingFileMessage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
