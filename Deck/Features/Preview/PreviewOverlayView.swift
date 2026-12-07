// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO

struct PreviewOverlayView: View {
    let item: ClipboardItem
    @State private var smartState = SmartContentState()
    @AppStorage(PrefKey.instantCalculation.rawValue) private var instantCalculationEnabled = DeckUserDefaults.instantCalculation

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
                
                Text(item.displayTitle ?? (item.appName.isEmpty ? "未知" : item.appName))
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
        return "电话: " + phones.joined(separator: ", ")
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
        ClipboardImagePreviewCache.cgImage.removeAllObjects()
    }
}

// MARK: - High-resolution image preview (clipboard images)

struct ClipboardImagePreviewView: View {
    let item: ClipboardItem

    @Environment(\.displayScale) private var displayScale

    @State private var loadedImage: (itemID: String, image: CGImage, pixelBounds: CGSize?)?
    @State private var unavailableRequest: String?
    @State private var zoomScale: CGFloat = 1
    @GestureState private var gestureMagnification: CGFloat = 1

    private let minZoomScale: CGFloat = 1
    private let maxZoomScale: CGFloat = 6
    private let zoomStep: CGFloat = 0.25
    private static let maximumDecodePixelSize = 4096

    private var cgImage: CGImage? {
        guard let loadedImage, loadedImage.itemID == item.uniqueId else { return nil }
        return loadedImage.image
    }

    var body: some View {
        GeometryReader { geo in
            let decodeBounds = pixelBounds(for: geo.size)
            let taskKey = "\(item.uniqueId)|\(Int(decodeBounds.width))x\(Int(decodeBounds.height))"

            ZStack(alignment: .topTrailing) {
                TransparencyCheckerboardBackground()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                ScrollView([.horizontal, .vertical]) {
                    ZStack {
                        Color.clear
                            .frame(
                                width: max(geo.size.width, displayedImageSize(in: geo.size).width),
                                height: max(geo.size.height, displayedImageSize(in: geo.size).height)
                            )

                        if let cgImage {
                            Image(decorative: cgImage, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .frame(
                                    width: displayedImageSize(in: geo.size).width,
                                    height: displayedImageSize(in: geo.size).height
                                )
                        } else if unavailableRequest != taskKey {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(magnificationGesture)
                .onTapGesture(count: 2) {
                    toggleQuickZoom()
                }

                if cgImage != nil {
                    zoomControls
                        .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: taskKey, priority: .userInitiated) {
                await loadImage(request: taskKey, pixelBounds: decodeBounds)
            }
            .onChange(of: item.uniqueId) { _, _ in
                zoomScale = 1
            }
        }
    }

    private var quantizedZoomScale: CGFloat {
        (zoomScale * 2).rounded(.up) / 2
    }

    private var displayedZoomScale: CGFloat {
        clampedZoom(zoomScale * gestureMagnification)
    }

    private var zoomPercentageText: String {
        "\(Int((displayedZoomScale * 100).rounded()))%"
    }

    private func pixelBounds(for size: CGSize) -> CGSize {
        let scale = displayScale * quantizedZoomScale
        let limit = CGFloat(Self.maximumDecodePixelSize)
        return CGSize(
            width: min(max((size.width * scale).rounded(.up), 1), limit),
            height: min(max((size.height * scale).rounded(.up), 1), limit)
        )
    }

    private func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(max(value, minZoomScale), maxZoomScale)
    }

    private func fittedImageSize(_ imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0,
              imageSize.height > 0,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return containerSize
        }

        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(
            width: imageSize.width * scale,
            height: imageSize.height * scale
        )
    }

    private func displayedImageSize(in containerSize: CGSize) -> CGSize {
        guard let cgImage else { return containerSize }
        let fitted = fittedImageSize(
            CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)),
            in: containerSize
        )
        return CGSize(
            width: fitted.width * displayedZoomScale,
            height: fitted.height * displayedZoomScale
        )
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .updating($gestureMagnification) { value, magnitude, _ in
                magnitude = value
            }
            .onEnded { value in
                zoomScale = clampedZoom(zoomScale * value)
            }
    }

    private var zoomControls: some View {
        HStack(spacing: 8) {
            Button {
                zoomScale = clampedZoom(zoomScale - zoomStep)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .disabled(zoomScale <= minZoomScale)

            Button {
                zoomScale = 1
            } label: {
                Text(zoomPercentageText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .frame(minWidth: 48)
            }
            .buttonStyle(.plain)

            Button {
                zoomScale = clampedZoom(zoomScale + zoomStep)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.plain)
            .disabled(zoomScale >= maxZoomScale)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(.quaternary, lineWidth: 1)
        )
    }

    private func toggleQuickZoom() {
        if zoomScale > 1.01 {
            zoomScale = 1
        } else {
            zoomScale = 2
        }
    }

    @MainActor
    private func loadImage(request: String, pixelBounds: CGSize) async {
        guard !Task.isCancelled else { return }
        let itemID = item.uniqueId
        let cacheKey = request as NSString
        if let cached = ClipboardImagePreviewCache.cgImage.object(forKey: cacheKey) {
            loadedImage = (itemID, cached, pixelBounds)
            return
        }
        if let loadedImage, loadedImage.itemID == itemID,
           let loadedBounds = loadedImage.pixelBounds,
           loadedBounds.width >= pixelBounds.width, loadedBounds.height >= pixelBounds.height {
            return
        }

        if cgImage == nil {
            let quickPixelSize = Int(min(512, max(pixelBounds.width, pixelBounds.height)))
            let saved = await item.loadSavedHistoryImageThumbnail(maxPixelSize: quickPixelSize)
            guard !Task.isCancelled else { return }
            if let saved { loadedImage = (itemID, saved, nil) }
        }

        let gate = ClipItemThumbnailDecodeGate.shared
        guard await gate.acquire(priority: .userInitiated) else { return }
        defer { Task { await gate.release() } }
        guard !Task.isCancelled else { return }

        let result = await item.loadHistoryImageThumbnail(fitting: pixelBounds, prefersOriginal: true)
        guard !Task.isCancelled else { return }
        guard let result else {
            unavailableRequest = request
            return
        }

        let image = result.image
        let isOriginal = result.sourceSize != nil
        if !isOriginal, let current = loadedImage, current.itemID == itemID,
           current.pixelBounds != nil || max(current.image.width, current.image.height) > max(image.width, image.height) {
            return
        }

        loadedImage = (itemID, image, isOriginal ? pixelBounds : nil)
        if isOriginal {
            ClipboardImagePreviewCache.cgImage.setObject(
                image,
                forKey: cacheKey,
                cost: image.bytesPerRow * image.height
            )
        }
    }
}

struct TransparencyCheckerboardBackground: View {
    private let squareSize: CGFloat = 12
    private let baseColor = Color(nsColor: NSColor(calibratedWhite: 0.92, alpha: 1.0))
    private let alternateColor = Color(nsColor: NSColor(calibratedWhite: 0.82, alpha: 1.0))

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let square = max(8, squareSize)
            let columns = Int(ceil(size.width / square))
            let rows = Int(ceil(size.height / square))

            context.fill(Path(bounds), with: .color(baseColor))

            for row in 0...rows {
                for column in 0...columns where (row + column).isMultiple(of: 2) {
                    let rect = CGRect(
                        x: CGFloat(column) * square,
                        y: CGFloat(row) * square,
                        width: square,
                        height: square
                    )
                    context.fill(Path(rect), with: .color(alternateColor))
                }
            }
        }
    }
}

private enum ClipboardImagePreviewCache {
    static let cgImage: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 16
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
}

// MARK: - URL Preview Content

private struct URLPreviewContent: View {
    let item: ClipboardItem

    @State private var favicon: NSImage?
    @State private var heroImage: NSImage?
    @State private var pageTitle: String = ""
    @State private var summaryText: String = ""
    @State private var detailsText: String = ""
    @State private var isLoading = false
    @State private var loadingTask: Task<Void, Never>?

    private static func detailsLine(publishedAt: Date?, duration: TimeInterval?) -> String? {
        var parts: [String] = []
        if let duration, duration > 0 {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.hour, .minute, .second]
            formatter.unitsStyle = .abbreviated
            formatter.zeroFormattingBehavior = [.dropLeading]
            if let str = formatter.string(from: duration), !str.isEmpty {
                parts.append(str)
            }
        }
        if let publishedAt {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            let str = formatter.string(from: publishedAt)
            if !str.isEmpty {
                parts.append(str)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        if let url = item.url {
            VStack(alignment: .center, spacing: Const.space12) {
                topPreviewVisual(url: url)

                VStack(spacing: Const.space4) {
                    Text(pageTitle.isEmpty ? (url.host ?? url.absoluteString) : pageTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)

                    if !summaryText.isEmpty {
                        Text(summaryText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let host = url.host, !host.isEmpty {
                        Text(host)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if !detailsText.isEmpty {
                        Text(detailsText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Text(url.absoluteString)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .onAppear {
                loadPreview(for: url)
            }
            .onDisappear {
                loadingTask?.cancel()
                loadingTask = nil
            }
        }
    }

    @ViewBuilder
    private func topPreviewVisual(url: URL) -> some View {
        if AppleStreamingMetadataResolver.isCandidateURL(url) {
            ZStack {
                if let heroImage = heroImage {
                    Image(nsImage: heroImage)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .blur(radius: 22)
                        .scaleEffect(1.16)
                        .opacity(0.92)
                        .clipped()

                    GeometryReader { proxy in
                        let side = min(proxy.size.width, proxy.size.height)
                        Image(nsImage: heroImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: side, height: side)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                    }
                } else if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                        Image(systemName: placeholderSymbol(for: url))
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 96, height: 96)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 170)
            .clipped()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                Group {
                    if let heroImage = heroImage {
                        Image(nsImage: heroImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 40, height: 40)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else if let favicon = favicon {
                        Image(nsImage: favicon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 72, height: 72)
        }
    }

    private func placeholderSymbol(for url: URL) -> String {
        switch AppleStreamingMetadataResolver.classifyForCardIcon(url: url) {
        case .podcast:
            return "dot.radiowaves.left.and.right"
        case .appleMusicSong:
            return "music.note"
        case .appleMusicAlbum:
            return "music.note.list"
        case .none:
            return "globe"
        }
    }

    private func loadPreview(for url: URL) {
        loadingTask?.cancel()
        isLoading = false
        pageTitle = url.host ?? url.absoluteString
        favicon = nil
        heroImage = nil
        summaryText = ""
        detailsText = ""
        guard DeckUserDefaults.enableLinkPreview else { return }
        guard !isLoading else { return }
        isLoading = true

        loadingTask = Task {
            let wantsArtwork = AppleStreamingMetadataResolver.isCandidateURL(url)
            let metadata = await LinkMetadataService.shared.metadata(for: url, includeImage: wantsArtwork)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if let title = metadata.title, !title.isEmpty {
                    pageTitle = title
                }
                favicon = metadata.favicon
                heroImage = metadata.heroImage
                if let summary = metadata.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    summaryText = summary
                } else if let provider = metadata.providerName, !provider.isEmpty {
                    summaryText = provider
                }
                if let details = Self.detailsLine(publishedAt: metadata.publishedAt, duration: metadata.duration) {
                    detailsText = details
                }
                isLoading = false
            }
        }
    }
}
