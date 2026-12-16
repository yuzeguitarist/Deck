// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct PreviewOverlayView: View {
    let item: ClipboardItem
    @State private var smartState = SmartContentState()
    @AppStorage(PrefKey.instantCalculation.rawValue, store: DeckUserDefaults.storage) private var instantCalculationEnabled = DeckUserDefaults.instantCalculation

    private var smartTaskID: SmartAnalysisTaskKey {
        item.smartAnalysisTaskKey(instantCalculationEnabled: instantCalculationEnabled)
    }

    private var canUseSmartAnalysis: Bool {
        switch item.itemType {
        case .text, .richText, .code:
            return true
        default:
            return false
        }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            previewBody
            
            HStack(spacing: Const.space8) {
                if let sourceIconPath = item.sourceIconFilePath {
                    Image(nsImage: IconCache.shared.icon(forFile: sourceIconPath))
                        .resizable()
                        .frame(width: 16, height: 16)
                }
                
                Text(item.displayTitle ?? (item.appName.isEmpty ? NSLocalizedString("未知", comment: "Unknown source app") : item.appName))
                    .font(.system(size: 11, weight: .medium))
                
                Spacer()
                
                Text((item.isMarkdownFile || isMarkdownText) ? "Markdown" : item.itemType.displayName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                
                Text("·")
                    .foregroundStyle(.secondary)
                
                Text(item.displayDescription())
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Const.space12)
            .padding(.vertical, Const.space8)
            .background(.ultraThinMaterial)
        }
        .background {
            RoundedRectangle(cornerRadius: Const.radius)
                .fill(.background)
                .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
        }
        .clipShape(RoundedRectangle(cornerRadius: Const.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Const.radius)
                .strokeBorder(.quaternary, lineWidth: 1)
        }
        .frame(maxWidth: 500)
        .padding(.horizontal, Const.space16)
        .padding(.top, Const.space8)
        .task(id: item.uniqueId) {
            if !item.isMissingFile, item.isFileMissingOnDisk() {
                await MainActor.run {
                    DeckDataStore.shared.markMissingFileItem(item)
                }
            }
        }
        .task(id: smartTaskID) {
            await loadSmartStateIfNeeded()
        }
        .onChange(of: item.uniqueId) { _, _ in
            smartState = SmartContentState()
        }
    }

    @ViewBuilder
    private var previewBody: some View {
        if item.isMissingFile {
            missingFilePreviewContent
                .padding(Const.space16)
                .frame(height: 280)
        } else if isPlainTextPreview {
            LargeTextPreviewView(text: item.searchText, totalLength: item.contentLength)
                .frame(height: 280)
        } else if isMarkdownText {
            MarkdownTextPreviewView(text: item.searchText)
                .frame(height: 280, alignment: .top)
        } else if prefersStandaloneScrollablePreview {
            previewContent
                .frame(height: 280, alignment: .top)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                previewContent
                    .padding(Const.space16)
            }
            .frame(maxHeight: 280)
        }
    }

    private var isPlainTextPreview: Bool {
        switch item.itemType {
        case .text, .richText, .code:
            if item.base64Image() != nil {
                return false
            }
            // Use plain text until smart analysis finishes, to avoid synchronous computation on the main thread.
            guard smartState.analysis != nil else { return true }
            return !smartState.hasSmartContent
        default:
            return false
        }
    }

    private var isMarkdownText: Bool {
        switch item.itemType {
        case .text, .richText, .code:
            return smartState.isMarkdown
        default:
            return false
        }
    }

    private var prefersStandaloneScrollablePreview: Bool {
        if isStandaloneCodePreview {
            return true
        }

        switch item.itemType {
        case .image:
            if item.pasteboardType == .fileURL,
               let paths = item.filePaths,
               paths.count > 1 {
                return false
            }
            return true
        default:
            return false
        }
    }

    private var isStandaloneCodePreview: Bool {
        guard let analysis = smartState.analysis,
              analysis.codeLanguage != nil,
              item.base64Image() == nil else {
            return false
        }
        return !hasSupplementarySmartDetails(analysis)
    }

    private func hasSupplementarySmartDetails(_ analysis: SmartTextService.DetectionResult) -> Bool {
        analysis.jwt != nil ||
        !analysis.emails.isEmpty ||
        !analysis.phones.isEmpty ||
        !analysis.ipAddresses.isEmpty ||
        (!analysis.urls.isEmpty && analysis.codeLanguage == nil)
    }

    @ViewBuilder
    private var previewContent: some View {
        if item.isFigmaClipboard {
            FigmaClipboardPreviewView(item: item)
        } else {
            switch item.itemType {
            case .image:
                if item.pasteboardType == .fileURL,
                   let paths = item.filePaths,
                   paths.count > 1 {
                    MultiImagePreviewGrid(paths: paths)
                } else {
                    ClipboardImagePreviewView(item: item)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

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
                let paths = item.filePaths ?? []
                VStack(alignment: .leading, spacing: Const.space8) {
                    ForEach(Array(paths.prefix(5)), id: \.self) { path in
                        FileRowView(path: path)
                    }

                    if paths.count > 5 {
                        Text("还有 \(paths.count - 5) 个文件...")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                }

            case .url:
                URLPreviewContent(item: item)

            default:
                let analysis = smartState.analysis
                let isCode = analysis?.codeLanguage != nil

                VStack(alignment: .leading, spacing: Const.space12) {
                    if let image = item.base64Image() {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                        Text("Base64 图片")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        if isCode, let analysis {
                            SmartContentDetailView(
                                analysis: analysis,
                                text: item.searchText,
                                edgeToEdgeCode: isStandaloneCodePreview
                            )
                        } else {
                            if let analysis, let phoneLine = phoneSummaryLine(from: analysis) {
                                Text(phoneLine)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }

                            LargeTextPreviewView(text: item.searchText, totalLength: item.contentLength)

                            let showSmartDetails = analysis.map {
                                !$0.emails.isEmpty ||
                                !$0.phones.isEmpty ||
                                $0.codeLanguage != nil ||
                                $0.jwt != nil ||
                                !$0.urls.isEmpty ||
                                !$0.ipAddresses.isEmpty
                            } ?? false

                            if showSmartDetails, let analysis {
                                Divider()
                                SmartContentDetailView(analysis: analysis, text: item.searchText)
                            }
                        }
                    }
                }
            }
        }
    }

    private var missingFileMessage: String {
        if item.itemType == .image || item.isFileURLImage {
            return String(localized: "图片已被移动或删除", comment: "Missing image file message")
        }
        return String(localized: "文件已被移动或删除", comment: "Missing file message")
    }

    private var missingFilePreviewContent: some View {
        VStack(spacing: Const.space8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 26))
                .foregroundStyle(.orange)
            Text(missingFileMessage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private func colorToRGB(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.deviceRGB) else { return nil }
        let r = Int(rgb.redComponent * 255)
        let g = Int(rgb.greenComponent * 255)
        let b = Int(rgb.blueComponent * 255)
        return "RGB(\(r), \(g), \(b))"
    }

    private func phoneSummaryLine(from analysis: SmartTextService.DetectionResult) -> String? {
        let phones = analysis.phones
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !phones.isEmpty else { return nil }
        return NSLocalizedString("电话: ", comment: "Phone number prefix in preview") + phones.joined(separator: ", ")
    }

    private func loadSmartStateIfNeeded() async {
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
}

private struct FileRowView: View {
    let path: String
    
    var body: some View {
        let url = URL(fileURLWithPath: path)
        HStack(spacing: Const.space8) {
            Image(nsImage: IconCache.shared.icon(forFile: path))
                .resizable()
                .frame(width: 24, height: 24)
            
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                
                Text(url.deletingLastPathComponent().path)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct MultiImagePreviewGrid: View {
    let paths: [String]

    private let columns = [
        GridItem(.adaptive(minimum: 90), spacing: 8, alignment: .top)
    ]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(paths, id: \.self) { path in
                ImageThumbnailCell(path: path)
            }
        }
    }
}

private struct ImageThumbnailCell: View {
    let path: String

    @State private var cgImage: CGImage?
    @State private var isLoading = false

    private var maxPixelSize: Int {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        return Int(120 * scale)
    }

    var body: some View {
        ZStack {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Image(nsImage: IconCache.shared.icon(forFile: resolvedPath()))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
        }
        .frame(width: 100, height: 100)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: path) {
            await loadThumbnail()
        }
    }

    @MainActor
    private func loadThumbnail() async {
        guard cgImage == nil else { return }
        let url = resolvedURL()
        let maxPixel = maxPixelSize
        isLoading = true
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.downsampledCGImage(from: url, maxPixelSize: maxPixel)
        }.value
        isLoading = false
        cgImage = decoded
    }

    private func resolvedPath() -> String {
        if path.hasPrefix("file://"), let url = URL(string: path) {
            return url.path
        }
        return path
    }

    private func resolvedURL() -> URL {
        if path.hasPrefix("file://"), let url = URL(string: path) {
            return url
        }
        return URL(fileURLWithPath: path)
    }

    nonisolated private static func downsampledCGImage(from url: URL, maxPixelSize: Int) -> CGImage? {
        if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            return nil
        }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary

        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }
}

extension PreviewOverlayView {
    static func clearPanelVisualCaches() {
        ClipboardImagePreviewCache.removeAll()
        TransparencyCheckerboardBackground.clearCache()
    }
}
