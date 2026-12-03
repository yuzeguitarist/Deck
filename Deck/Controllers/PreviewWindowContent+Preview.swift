// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

extension PreviewWindowContent {
    @ViewBuilder
    var pdfContent: some View {
        if let pdfPath = item.firstPDFPath {
            PDFPreviewView(pdfPath: pdfPath, scaleMultiplier: $pdfScaleMultiplier)
                .padding(.top, Const.space8)
        }
    }

    @ViewBuilder
    var markdownContent: some View {
        if let mdPath = item.firstMarkdownPath {
            MarkdownFilePreviewView(
                filePath: mdPath,
                textHorizontalInset: 18,
                textVerticalInset: 16,
                scrollContentInsets: NSEdgeInsets(top: 0, left: 0, bottom: edgeToEdgeMarkdownFooterOverlayHeight, right: 0)
            )
        }
    }

    @ViewBuilder
    var markdownTextContent: some View {
        MarkdownTextPreviewView(
            text: item.searchText,
            textHorizontalInset: 18,
            textVerticalInset: 16,
            scrollContentInsets: NSEdgeInsets(top: 0, left: 0, bottom: edgeToEdgeMarkdownFooterOverlayHeight, right: 0)
        )
    }

    var isPlainTextPreview: Bool {
        if item.isFigmaClipboard {
            return false
        }
        switch item.itemType {
        case .text, .richText, .code:
            guard let analysis = smartState.analysis else { return true }
            return analysis.emails.isEmpty &&
                analysis.phones.isEmpty &&
                analysis.codeLanguage == nil &&
                !smartState.isMarkdown
        default:
            return false
        }
    }

    var isMarkdownText: Bool {
        switch item.itemType {
        case .text, .richText, .code:
            return smartState.isMarkdown
        default:
            return false
        }
    }

    var isLaTeXTextPreview: Bool {
        switch item.itemType {
        case .text, .richText, .code:
            guard smartState.containsLaTeX,
                  !smartState.isMarkdown else {
                return false
            }
            if item.itemType == .code, let language = smartState.analysis?.codeLanguage {
                guard language == .unknown,
                      LaTeXPreviewRenderer.shouldPreferLaTeXPreview(overCodeDetectionFor: item.searchText) else {
                    return false
                }
            }
            return true
        default:
            return false
        }
    }

    var isStandaloneCodePreview: Bool {
        guard let analysis = smartState.analysis,
              analysis.codeLanguage != nil,
              smartState.calculationResult == nil else {
            return false
        }
        return !hasSupplementarySmartDetails(analysis)
    }

    func hasSupplementarySmartDetails(_ analysis: SmartTextService.DetectionResult) -> Bool {
        analysis.jwt != nil ||
            !analysis.emails.isEmpty ||
            !analysis.phones.isEmpty ||
            !analysis.ipAddresses.isEmpty
    }

    @ViewBuilder
    var previewContent: some View {
        if item.isFigmaClipboard {
            FigmaClipboardPreviewView(item: item)
        } else {
            switch item.itemType {
            case .image:
                ClipboardImagePreviewView(item: item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

            case .color:
                if let color = item.colorValue {
                    HStack(spacing: Const.space16) {
                        RoundedRectangle(cornerRadius: Const.radius)
                            .fill(Color(nsColor: color))
                            .frame(width: 80, height: 80)
                            .overlay {
                                RoundedRectangle(cornerRadius: Const.radius)
                                    .strokeBorder(.quaternary, lineWidth: 1)
                            }

                        VStack(alignment: .leading, spacing: Const.space4) {
                            Text(item.searchText)
                                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                                .textSelection(.enabled)

                            if let rgb = colorToRGB(color) {
                                Text(rgb)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }

            case .file:
                if item.isMarkdownFile, let mdPath = item.firstMarkdownPath {
                    MarkdownFilePreviewView(filePath: mdPath)
                } else {
                    let paths = item.filePaths ?? []
                    VStack(alignment: .leading, spacing: Const.space8) {
                        ForEach(Array(paths.prefix(5)), id: \.self) { path in
                            FilePreviewRow(path: path)
                        }

                        if paths.count > 5 {
                            Text("还有 \(paths.count - 5) 个文件...")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

            case .url:
                if let url = item.url {
                    LinkPreviewDetailView(
                        url: url,
                        sourceURLForFooter: $linkSourceURLForFooter,
                        resolvedAppleStreamingStyle: $linkResolvedAppleStreamingStyle
                    )
                    .id(url.absoluteString)
                }

            default:
                let analysis = smartState.analysis
                let calcResult = smartState.calculationResult
                let isCode = analysis?.codeLanguage != nil
                let showSmartDetails = analysis.map {
                    !$0.emails.isEmpty ||
                    !$0.phones.isEmpty ||
                    $0.codeLanguage != nil ||
                    $0.jwt != nil ||
                    !$0.urls.isEmpty ||
                    !$0.ipAddresses.isEmpty
                } ?? false
                VStack(alignment: .leading, spacing: Const.space8) {
                    if isCode, let analysis {
                        SmartContentDetailView(
                            analysis: analysis,
                            text: item.searchText,
                            edgeToEdgeCode: isStandaloneCodePreview,
                            floatingCodeHeader: isStandaloneCodePreview,
                            standaloneCodeHeight: isStandaloneCodePreview ? max(160, standaloneCodeViewportHeight) : nil
                        )
                    } else {
                        if let analysis, let phoneLine = phoneSummaryLine(from: analysis) {
                            Text(phoneLine)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        }

                        LargeTextPreviewView(
                            text: item.searchText,
                            totalLength: item.contentLength
                        )

                        if showSmartDetails, let analysis {
                            Divider()
                                .padding(.vertical, 4)
                            SmartContentDetailView(analysis: analysis, text: item.searchText)
                        }
                    }

                    if let calc = calcResult {
                        calculationResultView(calc)
                    }
                }
            }
        }
    }

    func phoneSummaryLine(from analysis: SmartTextService.DetectionResult) -> String? {
        let phones = analysis.phones
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !phones.isEmpty else { return nil }
        return "电话: " + phones.joined(separator: ", ")
    }

    func calculationResultView(_ calc: SmartTextService.CalculationResult) -> some View {
        HStack(spacing: 4) {
            Text("=")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(.cyan)
            Text(calc.formattedResult)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(.cyan)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.cyan.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    func formatSize(_ bytes: Int) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024)
        } else {
            return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
        }
    }

    func colorToRGB(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return nil }
        let r = Int(rgb.redComponent * 255)
        let g = Int(rgb.greenComponent * 255)
        let b = Int(rgb.blueComponent * 255)
        return "RGB(\(r), \(g), \(b))"
    }

    func loadSmartStateIfNeeded() async {
        guard canUseSmartAnalysis else {
            smartState = SmartContentState()
            return
        }
        smartState.isLoading = true
        let cached = await SmartContentCache.shared.analysis(for: item)
        if Task.isCancelled { return }
        smartState.analysis = cached.analysis
        smartState.isMarkdown = cached.isMarkdown
        smartState.containsLaTeX = cached.containsLaTeX
        smartState.calculationResult = cached.calculationResult
        smartState.isLoading = false
    }

    func copyOCRTextToClipboard(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)
    }

    func copyMarkdownPlainText() {
        let sourceText: String
        if item.isMarkdownFile,
           let mdPath = item.firstMarkdownPath,
           let fileText = MarkdownPreviewRenderer.readMarkdownFileText(
                atPath: mdPath,
                maxBytes: MarkdownPreviewRenderer.copyPlainTextFileReadLimitBytes
           ) {
            sourceText = fileText
        } else {
            sourceText = item.searchText
        }

        let plainText = MarkdownPreviewRenderer
            .plainText(sourceText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plainText.isEmpty else { return }
        guard ClipboardService.shared.copyPlainTextFromDeck(plainText, sourceItem: item) else { return }

        didCopyMarkdownPlainText = true
        markdownCopyResetTask?.cancel()
        markdownCopyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                didCopyMarkdownPlainText = false
                markdownCopyResetTask = nil
            }
        }
    }
}
