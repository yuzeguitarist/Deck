// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct SingleFilePreviewView: View {
    let path: String
    @State private var pdfScaleMultiplier: CGFloat = 1.0

    var body: some View {
        if path.isEmpty {
            FileFallbackPreviewView(path: "", message: "无法读取文件")
        } else if !FileManager.default.fileExists(atPath: path) {
            FileFallbackPreviewView(path: path, message: "文件不存在")
        } else if FilePreviewRules.isPDF(path) {
            PDFPreviewView(pdfPath: path, scaleMultiplier: $pdfScaleMultiplier)
                .padding(.top, Const.space8)
        } else if FilePreviewRules.isMarkdown(path) {
            MarkdownFilePreviewView(filePath: path)
                .padding(Const.space16)
        } else if FilePreviewRules.isOffice(path) {
            QuickLookPreviewView(filePath: path)
                .padding(.top, Const.space8)
        } else if FilePreviewRules.isImage(path) {
            ImageFilePreviewView(path: path)
                .padding(.top, Const.space8)
        } else {
            FileFallbackPreviewView(path: path, message: "无法预览该文件")
        }
    }
}
