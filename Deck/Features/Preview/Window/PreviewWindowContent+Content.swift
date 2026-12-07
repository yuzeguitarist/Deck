// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

extension PreviewWindowContent {
    func shouldUseAppleStreamingLayout(for url: URL) -> Bool {
        if url.host?.lowercased() == "apple.co" {
            return linkResolvedAppleStreamingStyle
        }
        return AppleStreamingMetadataResolver.isCandidateURL(url)
    }

    func contentBodyView() -> AnyView {
        if item.isMissingFile {
            return AnyView(
                missingFilePreviewContent
                    .frame(maxHeight: heightMode.contentHeight)
            )
        }

        if item.itemType == .file,
           let paths = item.filePaths,
           paths.count > 1 {
            return AnyView(
                MultiFilePreviewView(paths: paths)
                    .id(item.uniqueId)
                    .frame(maxHeight: heightMode.contentHeight)
            )
        }

        if item.itemType == .image,
           item.pasteboardType == .fileURL,
           let paths = item.filePaths,
           paths.count > 1 {
            return AnyView(
                MultiFilePreviewView(paths: paths)
                    .id(item.uniqueId)
                    .frame(maxHeight: heightMode.contentHeight)
            )
        }

        if item.isPDF {
            return AnyView(
                pdfContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            )
        }

        if let officePath = item.officePreviewPath {
            return AnyView(
                QuickLookPreviewView(filePath: officePath)
                    .padding(.top, Const.space8)
                    .frame(maxHeight: heightMode.contentHeight)
            )
        }

        if item.isMarkdownFile {
            return AnyView(
                markdownContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .frame(height: edgeToEdgeMarkdownViewportHeight, alignment: .top)
            )
        }

        if isMarkdownText {
            return AnyView(
                markdownTextContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .frame(height: edgeToEdgeMarkdownViewportHeight, alignment: .top)
            )
        }

        if isLaTeXTextPreview {
            if isEdgeToEdgeTextPreview {
                return AnyView(
                    LaTeXTextPreviewView(
                        text: item.searchText,
                        textHorizontalInset: 18,
                        textVerticalInset: 16,
                        scrollContentInsets: NSEdgeInsets(top: 0, left: 0, bottom: edgeToEdgeTextFooterOverlayHeight, right: 0)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                )
            }

            return AnyView(
                VStack(alignment: .leading, spacing: Const.space8) {
                    LaTeXTextPreviewView(
                        text: item.searchText,
                        textHorizontalInset: 18,
                        textVerticalInset: 16
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .layoutPriority(1)

                    if let calc = smartState.calculationResult {
                        calculationResultView(calc)
                    }
                }
                .padding(Const.space16)
                .frame(height: heightMode.contentHeight)
            )
        }

        if isPlainTextPreview {
            if isEdgeToEdgeTextPreview {
                return AnyView(
                    LargeTextPreviewView(
                        text: item.searchText,
                        totalLength: item.contentLength,
                        edgeToEdge: true,
                        textHorizontalInset: 18,
                        textVerticalInset: 16,
                        scrollContentInsets: NSEdgeInsets(top: 0, left: 0, bottom: edgeToEdgeTextFooterOverlayHeight, right: 0),
                        truncationNoticeBottomPadding: edgeToEdgeTextFooterOverlayHeight
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                )
            }

            return AnyView(
                VStack(alignment: .leading, spacing: Const.space8) {
                    LargeTextPreviewView(
                        text: item.searchText,
                        totalLength: item.contentLength
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .layoutPriority(1)

                    if let calc = smartState.calculationResult {
                        calculationResultView(calc)
                    }
                }
                .padding(Const.space16)
                .frame(height: heightMode.contentHeight)
            )
        }

        if isStandaloneCodePreview {
            return AnyView(
                previewContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .frame(height: standaloneCodeViewportHeight, alignment: .top)
            )
        }

        if item.itemType == .image {
            return AnyView(
                previewContent
                    .frame(maxWidth: .infinity)
                    .frame(height: heightMode.contentHeight)
            )
        }

        if item.itemType == .url,
           let url = item.url,
           shouldUseAppleStreamingLayout(for: url) {
            return AnyView(
                previewContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .frame(height: heightMode.contentHeight, alignment: .top)
            )
        }

        return AnyView(
            ScrollView {
                previewContent
                    .padding(Const.space16)
            }
            .frame(maxHeight: heightMode.contentHeight)
        )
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
