// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A copied file, alone or one of several. It fills the preview: what Deck scrolls itself goes on below the
/// bars, and anything else has its place between them.
struct FilePreview: View {
    let path: String
    /// The height of what lies over the upper end.
    let topInset: CGFloat
    let copy: (String) -> Void
    @Binding var pdfScale: CGFloat
    @Binding var barLook: PreviewBarLook

    /// The text in the file, or nil when it has none to read. Outer nil until that is known.
    @State private var text: TextFile??

    var body: some View {
        if FilePreviewRules.isPDF(path) {
            PDFPreviewView(
                pdfPath: path, scaleMultiplier: $pdfScale,
                ends: PreviewChromeMetrics.scrollEnds(top: topInset, rest: PreviewChromeMetrics.infoBarHeight)
            ) {
                barLook = $0
            }
            .onDisappear { barLook = PreviewBarLook() }
        } else if FilePreviewRules.isMarkdown(path) {
            MarkdownFilePreviewView(filePath: path, ends: PreviewChromeMetrics.scrollEnds(top: topInset))
        } else if !FileManager.default.fileExists(atPath: path) {
            betweenBars(FileFallbackPreviewView(path: path, message: "文件不存在"))
        } else if FilePreviewRules.isImage(path) {
            betweenBars(ClipboardImagePreviewView(picture: .file(path)))
        } else if FilePreviewRules.isDrawnFromText(path) {
            betweenBars(QuickLookPreviewView(filePath: path))
        } else {
            switch text {
            case nil:
                Color.clear
                    .task { text = .some(await Task.detached(priority: .userInitiated) { [path] in TextFile(path: path) }.value) }
            case .some(let file?):
                textPreview(file)
            case .some(nil) where FilePreviewRules.isMovie(path):
                betweenBars(MoviePreviewView(path: path))
            case .some(nil):
                betweenBars(QuickLookPreviewView(filePath: path))
            }
        }
    }

    @ViewBuilder
    private func textPreview(_ file: TextFile) -> some View {
        let text = file.isCut ? file.text + "\n…" : file.text
        if let language = TextFile.language(ofFileNamed: path) {
            // The switcher says what the file is, so there is one bar at the top.
            if topInset > 0 {
                CodeTextView(text: text, language: language, ends: PreviewChromeMetrics.scrollEnds(top: topInset))
            } else {
                CodePreview(text: text, language: language, copy: copy)
            }
        } else {
            LargeTextPreviewView(text: text, totalLength: text.utf16.count, ends: PreviewChromeMetrics.scrollEnds(top: topInset))
        }
    }

    private func betweenBars(_ content: some View) -> some View {
        content
            .padding(.top, topInset)
            .padding(.bottom, PreviewChromeMetrics.infoBarHeight)
    }
}
