// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A copied file, alone or one of several. It fills the preview: a document scrolls below the bars, and
/// anything else has its place between them.
struct FilePreview: View {
    let path: String
    /// The height of what lies over the upper end.
    let topInset: CGFloat
    @Binding var pdfScale: CGFloat
    @Binding var barLook: PreviewBarLook

    var body: some View {
        if FilePreviewRules.isPDF(path) {
            PDFPreviewView(pdfPath: path, scaleMultiplier: $pdfScale, topInset: topInset, bottomInset: PreviewChromeMetrics.infoBarHeight) {
                barLook = $0
            }
            .onDisappear { barLook = PreviewBarLook() }
        } else if FilePreviewRules.isMarkdown(path) {
            MarkdownFilePreviewView(
                filePath: path,
                scrollContentInsets: NSEdgeInsets(top: topInset, left: 0, bottom: PreviewChromeMetrics.footerHeight, right: 0)
            )
        } else {
            Group {
                if !FileManager.default.fileExists(atPath: path) {
                    FileFallbackPreviewView(path: path, message: "文件不存在")
                } else if FilePreviewRules.isImage(path) {
                    ClipboardImagePreviewView(picture: .file(path))
                } else if FilePreviewRules.isMovie(path) {
                    MoviePreviewView(path: path)
                } else {
                    QuickLookPreviewView(filePath: path)
                }
            }
            .padding(.top, topInset)
            .padding(.bottom, PreviewChromeMetrics.infoBarHeight)
        }
    }
}
