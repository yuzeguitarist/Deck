// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

extension ClipItemCardView {
    
    @ViewBuilder
    var cardContent: some View {
        let imagePixelBounds = item.itemType == .image ? imageThumbnailPixelBounds : nil
        let assetTaskID = AssetTaskID(
            itemID: item.uniqueId,
            imagePixelBounds: imagePixelBounds,
            dwellGeneration: dwellGeneration,
            isActive: isSlotActive
        )

        Group {
            if item.isMissingFile {
                missingFileContent
            } else if item.isUnsupported {
                unsupportedContent
            } else {
                switch item.itemType {
                case .image:
                    imageContent
                case .file:
                    fileContent
                case .color:
                    colorContent
                case .url:
                    if DeckUserDefaults.enableLinkPreview {
                        LinkPreviewCard(item: item, contentHeight: effectiveCardSize - Const.cardHeaderSize)
                    } else {
                        urlContent
                    }
                case .text:
                    if base64StateItemID == item.uniqueId, let cgImage = base64Thumbnail {
                        base64ImageContent(cgImage)
                    } else if DeckUserDefaults.enableLinkPreview, item.url != nil {
                        LinkPreviewCard(item: item, contentHeight: effectiveCardSize - Const.cardHeaderSize)
                    } else {
                        textContent
                    }
                case .code:
                    if base64StateItemID == item.uniqueId, let cgImage = base64Thumbnail {
                        base64ImageContent(cgImage)
                    } else {
                        codeContent
                    }
                default:
                    textContent
                }
            }
        }
        .task(id: assetTaskID, priority: .utility) {
            guard isSlotActive else {
                imageBindingGeneration &+= 1
                imageStateItemID = nil
                imageThumbnailLoadID = nil
                imageSurfaceLease = nil
                imageSurfaceRequestSize = nil
                CardSurfacePool.shared.unbind(cardID: effectiveSurfaceCardID)
                return
            }
            if item.itemType != .image, imageStateItemID != nil || imageSurfaceLease != nil {
                imageBindingGeneration &+= 1
                imageStateItemID = nil
                imageThumbnailLoadID = nil
                imageSurfaceLease = nil
                imageSurfaceRequestSize = nil
                CardSurfacePool.shared.unbind(cardID: effectiveSurfaceCardID)
            }
            guard !Task.isCancelled, shouldRunCardAssetPrefetchTask(imagePixelBounds: imagePixelBounds) else { return }
            switch item.itemType {
            case .image:
                resetImageStateIfNeeded()
            case .text, .code:
                resetBase64ThumbnailStateIfNeeded()
            default:
                break
            }
            await prefetchHeavyAssetsIfNeeded(imagePixelBounds: imagePixelBounds)
        }
        .onDisappear {
            if imagePixelBounds != nil || imageSurfaceLease != nil || imageStateItemID != nil {
                imageBindingGeneration &+= 1
                imageStateItemID = nil
                imageThumbnailLoadID = nil
                imageSurfaceLease = nil
                imageSurfaceRequestSize = nil
                CardSurfacePool.shared.unbind(cardID: effectiveSurfaceCardID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: effectiveCardSize - Const.cardHeaderSize)
        .background {
            if item.itemType == .image || item.isFileURLImage {
                Const.contentShape
                    .fill(.clear)
                    .background(alignment: .topLeading) {
                        CheckerboardBackground(
                            size: CGSize(width: effectiveCardSize, height: effectiveCardSize - Const.cardHeaderSize)
                        )
                    }
                    .clipShape(Const.contentShape)
            } else {
                Const.contentShape
                    .fill(Const.cardContentBackground)
            }
        }
        .clipped()
    }

    var missingFileMessage: String {
        if item.itemType == .image || item.isFileURLImage {
            return String(localized: "图片已被移动或删除", comment: "Missing image file message")
        }
        return String(localized: "文件已被移动或删除", comment: "Missing file message")
    }

    var missingFileContent: some View {
        VStack(spacing: Const.space8) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.orange)
            Text(missingFileMessage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Const.space12)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var unsupportedContent: some View {
        VStack(spacing: Const.space8) {
            Spacer()
            if item.isFigmaClipboard {
                let logo = Image("figma-logo")
                    .renderingMode(colorScheme == .dark ? .template : .original)
                logo
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .opacity(0.9)
                    .foregroundStyle(colorScheme == .dark ? Color.white : Color.primary)
            } else {
                Text(NSLocalizedString("Deck 无法解析本剪贴板内容", comment: "Clipboard: unsupported content"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, Const.space12)
            }
            Spacer()
        }
    }

    var textContent: some View {
        let activeSmartState = smartStateItemID == item.uniqueId ? smartState : SmartContentState()
        return Group {
            if isHorizontalLayout, activeSmartState.isMarkdown {
                MarkdownCardPreview(
                    item: item,
                    sourceText: String(item.listText.prefix(markdownCardPrefixLength)),
                    showsFileHeader: false,
                    lineLimit: textLineLimit,
                    maxLength: markdownCardPrefixLength
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                plainCardTextContent(smart: activeSmartState)
            }
        }
        .task(id: smartTaskID, priority: .utility) {
            guard isSlotActive else {
                if smartState.hasSmartContent || smartState.isLoading {
                    smartState = SmartContentState()
                    smartStateItemID = nil
                }
                return
            }
            if smartStateItemID != item.uniqueId {
                smartState = SmartContentState()
                smartStateItemID = item.uniqueId
            }
            guard shouldRunSmartAnalysisTask else {
                if smartState.hasSmartContent || smartState.isLoading {
                    smartState = SmartContentState()
                }
                return
            }

            // Defer non-essential card enrichment until the scroll gesture has had a chance
            // to settle. Avoiding the intermediate loading state keeps Markdown/text cards
            // visually stable while they are entering the LazyHStack viewport.
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, isSlotActive else { return }
            let cached = await SmartContentCache.shared.analysis(for: item)
            guard !Task.isCancelled, isSlotActive else { return }

            var nextState = SmartContentState()
            nextState.analysis = cached.analysis
            nextState.isMarkdown = cached.isMarkdown
            nextState.containsLaTeX = cached.containsLaTeX
            nextState.calculationResult = cached.calculationResult
            smartStateItemID = item.uniqueId
            if nextState.hasSmartContent || smartState.hasSmartContent || smartState.isLoading {
                smartState = nextState
            }
        }
    }

    func plainCardTextContent(smart: SmartContentState) -> some View {
        VStack(alignment: .leading, spacing: Const.space4) {
            // Smart content badges (excludes the calculation result)
            if smart.hasOtherSmartContent, let analysis = smart.analysis {
                SmartContentBadge(
                    analysis: analysis,
                    isMarkdown: smart.isMarkdown,
                    calculationResult: nil  // Calculation result is shown separately below
                )
            }

            Text(item.listText.prefix(textPrefixLength))
                .font(.system(size: 12 + contentFontIncrease))
                .foregroundStyle(.primary)
                .lineLimit(smart.calculationResult != nil ? max(4, textLineLimit - 2) : (smart.hasOtherSmartContent ? max(5, textLineLimit - 1) : textLineLimit))
                .multilineTextAlignment(.leading)

            if let calc = smart.calculationResult {
                HStack(spacing: 3) {
                    Text("=")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                    Text(calc.formattedResult)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.cyan.opacity(0.15))
                .foregroundStyle(.cyan)
                .clipShape(Capsule())
            }

            Spacer()

            Text(item.displayDescription())
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(Const.space12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    
    var imageContent: some View {
        VStack(spacing: Const.space4) {
            Group {
                if let lease = activeImageSurfaceLease {
                    CardImageSurfaceView(lease: lease, expectedItemID: item.uniqueId)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    RoundedRectangle(cornerRadius: Const.smallRadius)
                        .fill(.gray.opacity(0.15))
                        .overlay {
                            if imageStateItemID == item.uniqueId, imageThumbnailLoadID != nil {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "photo")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            
            HStack(spacing: Const.space4) {
                Text(imageDimensionDisplayText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(imageFileSizeDisplayText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.bottom, Const.space4)
        }
        .padding(.horizontal, Const.space8)
        .padding(.bottom, Const.space4)
    }

    var imageDimensionDisplayText: String {
        let currentDimensions = imageStateItemID == item.uniqueId
            ? imageDimensionText
            : Self.formatPixelSize(warmSurfaceLease?.sourceSize ?? item.cachedHistoryImageDimensions)
        return currentDimensions ?? NSLocalizedString("图片", comment: "Clipboard item description: image")
    }

    var imageFileSizeDisplayText: String {
        guard imageStateItemID == item.uniqueId else { return "—" }
        if let text = imageFileSizeText { return text }
        if isImageFileSizeLoading {
            return String(localized: "Calculating...")
        }
        return "—"
    }

    var imagePathCount: Int {
        guard item.pasteboardType == .fileURL else { return 0 }
        return item.normalizedFilePaths.count
    }

    var hasMultipleImages: Bool {
        imagePathCount > 1
    }

    var additionalImageCount: Int {
        max(0, imagePathCount - 1)
    }

    var multiImageTotalText: String {
        String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(imagePathCount))
    }

    var multiImageMoreText: String {
        String.localizedStringWithFormat(String(localized: "还有 %lld 张图片"), Int64(additionalImageCount))
    }

    func base64ImageContent(_ cgImage: CGImage) -> some View {
        VStack(spacing: Const.space4) {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text("Base64 图片")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.bottom, Const.space8)
        }
        .padding(Const.space8)
    }
    
    var fileContent: some View {
        Group {
            if item.isPDF {
                PDFThumbnailView(item: item, isHorizontalLayout: isHorizontalLayout)
            } else if item.isMarkdownFile, isHorizontalLayout {
                MarkdownCardPreview(item: item)
            } else {
                VStack(spacing: Const.space8) {
                    if let paths = item.filePaths {
                        ForEach(paths.prefix(3), id: \.self) { path in
                            HStack(spacing: Const.space8) {
                                HistoryFileIcon(path: path) {
                                    Image(systemName: "doc")
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 24, height: 24)

                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                    .font(.system(size: 11 + contentFontIncrease))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Spacer()
                            }
                        }

                        Spacer(minLength: 0)

                        if paths.count > 3 {
                            Text("还有 \(paths.count - 3) 个文件")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(Const.space12)
            }
        }
    }
    
    var colorContent: some View {
        VStack(spacing: Const.space12) {
            if let color = item.colorValue {
                RoundedRectangle(cornerRadius: Const.smallRadius)
                    .fill(Color(nsColor: color))
                    .frame(width: 80, height: 80)
                    .overlay {
                        RoundedRectangle(cornerRadius: Const.smallRadius)
                            .strokeBorder(.white.opacity(0.2), lineWidth: 1)
                    }
            }
            
            Text(item.searchText)
                .font(.system(size: 14 + contentFontIncrease, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    var urlContent: some View {
        VStack(alignment: .leading, spacing: Const.space8) {
            Image(systemName: "globe")
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
            
            Text(item.searchText)
                .font(.system(size: 11 + contentFontIncrease))
                .foregroundStyle(.blue)
                .lineLimit(max(4, textLineLimit))
                .multilineTextAlignment(.leading)
            
            Spacer()
        }
        .padding(Const.space12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    
    var codeContent: some View {
        VStack(alignment: .leading, spacing: Const.space4) {
            Text(item.listText.prefix(codePrefixLength))
                .font(.system(size: 10 + contentFontIncrease, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(codeLineLimit)
                .multilineTextAlignment(.leading)
            
            Spacer()
            
            HStack {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 10))
                Text(item.displayDescription())
                    .font(.system(size: 10))
            }
            .foregroundStyle(.secondary)
        }
        .padding(Const.space12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
