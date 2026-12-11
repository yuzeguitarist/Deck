// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore
import SwiftUI

extension HorizontalHistoryCardView {
    // MARK: - Metrics (exact match to ClipItemCardView)

    var cardScale: CGFloat {
        cardSize / Const.cardSize
    }

    var contentFontIncrease: CGFloat {
        2 + min(max(cardScale - 1, 0) * 3, 2)
    }

    var titleFontSize: CGFloat {
        15 + contentFontIncrease / 2
    }

    var effectiveHeaderHeight: CGFloat {
        Const.cardHeaderSize * cardScale
    }

    var headerAppIconSize: CGFloat {
        min(Const.cardAppIconSize, max(Const.appIconSize, effectiveHeaderHeight - 12))
    }

    var textPrefixLength: Int {
        Int(400 * cardScale)
    }

    var markdownCardPrefixLength: Int {
        Int(1_400 * cardScale)
    }

    var codePrefixLength: Int {
        Int(600 * cardScale)
    }

    var textLineLimit: Int {
        Int(6 * cardScale * 1.5)
    }

    var codeLineLimit: Int {
        Int(8 * cardScale * 1.5)
    }

    // MARK: - Layer Tree Construction

    func setupLayerTree() {
        guard let root = layer else { return }

        // Analytic shadow layers under card container (zero offscreen pass)
        for shadow in [ambientShadowLayer, contactShadowLayer] {
            shadow.cornerRadius = Const.radius
            shadow.cornerCurve = .continuous
            shadow.masksToBounds = false
            root.addSublayer(shadow)
        }

        // Clipped card container
        cardContainerLayer.cornerRadius = Const.radius
        cardContainerLayer.cornerCurve = .continuous
        cardContainerLayer.masksToBounds = true
        root.addSublayer(cardContainerLayer)

        // Header
        headerLayer.masksToBounds = true
        cardContainerLayer.addSublayer(headerLayer)

        appIconLayer.contentsGravity = .resizeAspect
        headerLayer.addSublayer(appIconLayer)
        headerLayer.addSublayer(appNameLayer)
        headerLayer.addSublayer(timestampLayer)

        queueLabelLayer.alignmentMode = .right
        headerLayer.addSublayer(queueLabelLayer)

        typeIconLayer.contentsGravity = .center
        headerLayer.addSublayer(typeIconLayer)

        timerIconLayer.contentsGravity = .center
        headerLayer.addSublayer(timerIconLayer)

        multiImageLabelLayer.alignmentMode = .right
        headerLayer.addSublayer(multiImageLabelLayer)

        customTitleLayer.alignmentMode = .center
        headerLayer.addSublayer(customTitleLayer)

        // Content area
        contentLayer.masksToBounds = true
        cardContainerLayer.addSublayer(contentLayer)

        checkerLayer.masksToBounds = true
        contentLayer.addSublayer(checkerLayer)

        imagePlaceholderLayer.cornerRadius = Const.smallRadius
        imagePlaceholderLayer.cornerCurve = .continuous
        imagePlaceholderLayer.masksToBounds = true
        contentLayer.addSublayer(imagePlaceholderLayer)

        imagePlaceholderIconLayer.contentsGravity = .center
        imagePlaceholderLayer.addSublayer(imagePlaceholderIconLayer)

        base64ImageLayer.contentsGravity = .resizeAspect
        contentLayer.addSublayer(base64ImageLayer)

        imageMetaLayer.alignmentMode = .center
        contentLayer.addSublayer(imageMetaLayer)

        bodyTextLayer.isWrapped = true
        bodyTextLayer.truncationMode = .end
        contentLayer.addSublayer(bodyTextLayer)

        calcPillLayer.masksToBounds = true
        contentLayer.addSublayer(calcPillLayer)
        calcTextLayer.alignmentMode = .center
        calcPillLayer.addSublayer(calcTextLayer)

        footerIconLayer.contentsGravity = .center
        contentLayer.addSublayer(footerIconLayer)
        contentLayer.addSublayer(footerTextLayer)

        colorSwatchLayer.cornerRadius = Const.smallRadius
        colorSwatchLayer.cornerCurve = .continuous
        colorSwatchLayer.borderWidth = 1
        colorSwatchLayer.masksToBounds = true
        contentLayer.addSublayer(colorSwatchLayer)

        colorHexLayer.alignmentMode = .center
        contentLayer.addSublayer(colorHexLayer)

        for idx in 0..<3 {
            fileRowIconLayers[idx].contentsGravity = .resizeAspect
            contentLayer.addSublayer(fileRowIconLayers[idx])
            contentLayer.addSublayer(fileRowTextLayers[idx])
        }
        fileOverflowLayer.alignmentMode = .center
        fileOverflowLayer.isWrapped = true
        contentLayer.addSublayer(fileOverflowLayer)

        centerIconLayer.contentsGravity = .resizeAspect
        contentLayer.addSublayer(centerIconLayer)
        centerTextLayer.alignmentMode = .center
        centerTextLayer.isWrapped = true
        contentLayer.addSublayer(centerTextLayer)

        // Embedded pooled IOSurface image view (positioned above cardContainerLayer in view coords)
        imageSurfaceView.isHidden = true
        addSubview(imageSurfaceView)

        // Selection border above container & image surface
        selectionBorderLayer.cornerRadius = Const.radius
        selectionBorderLayer.cornerCurve = .continuous
        selectionBorderLayer.borderWidth = 2
        selectionBorderLayer.backgroundColor = nil
        root.addSublayer(selectionBorderLayer)

        // Selection badge
        selectionRingLayer.masksToBounds = true
        selectionFillLayer.masksToBounds = true
        selectionTextLayer.alignmentMode = .center
        selectionRingLayer.addSublayer(selectionFillLayer)
        selectionFillLayer.addSublayer(selectionTextLayer)
        root.addSublayer(selectionRingLayer)

        // Quick paste badge
        quickPasteBgLayer.cornerRadius = 2.5
        quickPasteBgLayer.cornerCurve = .continuous
        quickPasteBgLayer.masksToBounds = true
        quickPasteIconLayer.contentsGravity = .center
        quickPasteBgLayer.addSublayer(quickPasteIconLayer)
        quickPasteBgLayer.addSublayer(quickPasteTextLayer)
        root.addSublayer(quickPasteBgLayer)
    }

    // MARK: - Colors & Typography

    func applyColorsAndTypography(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let scale = max(1, backingScale)

        let headerBg: CGColor = dark
            ? NSColor(red: 0.27, green: 0.27, blue: 0.285, alpha: 1.0).cgColor
            : NSColor(red: 0.955, green: 0.955, blue: 0.97, alpha: 1.0).cgColor
        let contentBg: CGColor = dark
            ? NSColor(red: 0.215, green: 0.215, blue: 0.23, alpha: 1.0).cgColor
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0).cgColor
        var primaryColor: NSColor = NSColor.labelColor
        var secondaryColor: NSColor = NSColor.secondaryLabelColor
        var tertiaryColor: NSColor = NSColor.tertiaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            primaryColor = NSColor.labelColor.usingColorSpace(.sRGB) ?? NSColor.labelColor
            secondaryColor = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? NSColor.secondaryLabelColor
            tertiaryColor = NSColor.tertiaryLabelColor.usingColorSpace(.sRGB) ?? NSColor.tertiaryLabelColor
        }
        let orangeColor = NSColor.systemOrange
        let cyanColor = NSColor.systemCyan

        // Shadows (exact match to ClipItemCardView.cardShadows(isDark:))
        ambientShadowLayer.backgroundColor = contentBg
        ambientShadowLayer.shadowColor = NSColor.black.cgColor
        ambientShadowLayer.shadowOpacity = dark ? 0.40 : 0.14
        ambientShadowLayer.shadowRadius = 14
        ambientShadowLayer.shadowOffset = CGSize(width: 0, height: 5)

        contactShadowLayer.backgroundColor = contentBg
        contactShadowLayer.shadowColor = NSColor.black.cgColor
        contactShadowLayer.shadowOpacity = dark ? 0.50 : 0.12
        contactShadowLayer.shadowRadius = dark ? 1.0 : 0.75
        contactShadowLayer.shadowOffset = CGSize(width: 0, height: dark ? 0 : 0.5)

        cardContainerLayer.backgroundColor = contentBg
        headerLayer.backgroundColor = headerBg
        contentLayer.backgroundColor = (item.itemType == .image || item.isFileURLImage) ? NSColor.clear.cgColor : contentBg

        selectionBorderLayer.borderColor = (dark ? NSColor.white.withAlphaComponent(0.5) : NSColor.black.withAlphaComponent(0.4)).cgColor

        // Update scales on text and symbol layers (2x Retina symbols must match backing scale!)
        for tl in [
            appNameLayer, timestampLayer, queueLabelLayer, multiImageLabelLayer, customTitleLayer,
            imageMetaLayer, bodyTextLayer, calcTextLayer, footerTextLayer, colorHexLayer,
            fileOverflowLayer, centerTextLayer, selectionTextLayer, quickPasteTextLayer,
        ] + fileRowTextLayers {
            tl.contentsScale = scale
        }
        for il in [
            appIconLayer, typeIconLayer, timerIconLayer, imagePlaceholderIconLayer,
            footerIconLayer, centerIconLayer, quickPasteIconLayer,
        ] + fileRowIconLayers {
            il.contentsScale = scale
        }

        // Header text & icons
        if let title = item.displayTitle {
            customTitleLayer.isHidden = false
            appIconLayer.isHidden = true
            appNameLayer.isHidden = true
            timestampLayer.isHidden = true
            queueLabelLayer.isHidden = true
            typeIconLayer.isHidden = true
            timerIconLayer.isHidden = true
            multiImageLabelLayer.isHidden = true
            customTitleLayer.font = NSFont.systemFont(ofSize: titleFontSize, weight: .semibold)
            customTitleLayer.fontSize = titleFontSize
            customTitleLayer.foregroundColor = primaryColor.cgColor
            customTitleLayer.string = title
        } else {
            customTitleLayer.isHidden = true
            if let sourcePath = item.sourceIconFilePath {
                appIconLayer.isHidden = false
                appIconLayer.contents = IconCache.shared.cachedCGImage(forFile: sourcePath)
            } else {
                appIconLayer.isHidden = true
                appIconLayer.contents = nil
            }
            appNameLayer.isHidden = false
            appNameLayer.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            appNameLayer.fontSize = 11
            appNameLayer.foregroundColor = primaryColor.cgColor
            appNameLayer.string = item.appName.isEmpty ? NSLocalizedString("未知", comment: "Unknown source app") : item.appName

            timestampLayer.isHidden = false
            timestampLayer.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            timestampLayer.fontSize = 10
            timestampLayer.foregroundColor = secondaryColor.cgColor
            timestampLayer.string = item.timestamp.relativeDate()

            if let q = queuePosition {
                queueLabelLayer.isHidden = false
                typeIconLayer.isHidden = true
                timerIconLayer.isHidden = true
                multiImageLabelLayer.isHidden = true
                queueLabelLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
                queueLabelLayer.fontSize = 11
                queueLabelLayer.foregroundColor = orangeColor.cgColor
                queueLabelLayer.string = "#\(q + 1)"
            } else {
                queueLabelLayer.isHidden = true
                typeIconLayer.isHidden = false
                let symName = headerTypeSymbolName(for: item)
                typeIconLayer.contents = Self.cachedSymbolCGImage(name: symName, pointSize: 12, color: secondaryColor, colorKey: dark ? 11 : 10)

                if item.isTemporary {
                    timerIconLayer.isHidden = false
                    timerIconLayer.contents = Self.cachedSymbolCGImage(name: "timer", pointSize: 10, color: orangeColor, colorKey: 20)
                } else {
                    timerIconLayer.isHidden = true
                }

                let imageCount = item.pasteboardType == .fileURL ? item.normalizedFilePaths.count : 0
                if imageCount > 1 {
                    multiImageLabelLayer.isHidden = false
                    multiImageLabelLayer.font = NSFont.systemFont(ofSize: 9, weight: .medium)
                    multiImageLabelLayer.fontSize = 9
                    multiImageLabelLayer.foregroundColor = secondaryColor.cgColor
                    multiImageLabelLayer.string = String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(imageCount))
                } else {
                    multiImageLabelLayer.isHidden = true
                }
            }
        }

        // Checkerboard pattern
        if item.itemType == .image || item.isFileURLImage {
            checkerLayer.isHidden = false
            checkerLayer.backgroundColor = Self.checkerboardPatternColor(scale: scale, isDark: dark)
        } else {
            checkerLayer.isHidden = true
        }

        // Placeholder styling
        imagePlaceholderLayer.backgroundColor = NSColor.gray.withAlphaComponent(0.15).cgColor
        imagePlaceholderIconLayer.contents = Self.cachedSymbolCGImage(name: "photo", pointSize: 20, color: tertiaryColor, colorKey: dark ? 31 : 30)

        // Calc pill styling
        calcPillLayer.backgroundColor = cyanColor.withAlphaComponent(0.15).cgColor
        calcTextLayer.foregroundColor = cyanColor.cgColor

        // Badges
        updateDynamicOverlays(for: item)
    }

    func updateDynamicOverlays(for item: ClipboardItem) {
        let dark = isDarkAppearance
        selectionBorderLayer.isHidden = !isSelected

        if let q = queuePosition, item.displayTitle == nil {
            queueLabelLayer.isHidden = false
            queueLabelLayer.string = "#\(q + 1)"
            typeIconLayer.isHidden = true
            timerIconLayer.isHidden = true
            multiImageLabelLayer.isHidden = true
        }

        // Selection badge
        if let sel = selectionNumber {
            selectionRingLayer.isHidden = false
            selectionRingLayer.backgroundColor = dark
                ? NSColor(red: 0.215, green: 0.215, blue: 0.23, alpha: 1.0).cgColor
                : NSColor.white.cgColor
            selectionFillLayer.backgroundColor = dark
                ? NSColor(white: 0.92, alpha: 1.0).cgColor
                : NSColor(white: 0.12, alpha: 1.0).cgColor
            selectionTextLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            selectionTextLayer.fontSize = 11
            selectionTextLayer.foregroundColor = dark
                ? NSColor(red: 0.11, green: 0.11, blue: 0.118, alpha: 1.0).cgColor
                : NSColor.white.cgColor
            selectionTextLayer.string = "\(sel)"
        } else {
            selectionRingLayer.isHidden = true
        }

        // Quick paste badge
        if selectionNumber == nil, let qp = quickPasteNumber {
            quickPasteBgLayer.isHidden = false
            quickPasteBgLayer.backgroundColor = dark
                ? NSColor.black.withAlphaComponent(0.88).cgColor
                : NSColor.white.withAlphaComponent(0.96).cgColor
            let fg = dark ? NSColor.white.withAlphaComponent(0.72) : NSColor.black.withAlphaComponent(0.42)
            quickPasteIconLayer.contents = Self.cachedSymbolCGImage(name: "list.number", pointSize: 11, color: fg, colorKey: dark ? 41 : 40)
            quickPasteTextLayer.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            quickPasteTextLayer.fontSize = 12
            quickPasteTextLayer.foregroundColor = fg.cgColor
            quickPasteTextLayer.string = "\(qp)"
        } else {
            quickPasteBgLayer.isHidden = true
        }
    }

    func applyRemovalVisualState() {
        let targetAlpha: CGFloat = isFading ? 0.0 : 1.0
        if alphaValue != targetAlpha {
            alphaValue = targetAlpha
        }
        let targetScale: CGFloat = isWidthCollapsing ? 0.92 : 1.0
        let transform = targetScale == 1.0 ? CATransform3DIdentity : CATransform3DMakeScale(targetScale, targetScale, 1)
        cardContainerLayer.transform = transform
        ambientShadowLayer.opacity = isFading ? 0 : 1
        contactShadowLayer.opacity = isFading ? 0 : 1
    }

    // MARK: - Content Mode Switching

    func updateContentPresentation(for item: ClipboardItem) {
        let dark = isDarkAppearance
        var primaryColor: NSColor = NSColor.labelColor
        var secondaryColor: NSColor = NSColor.secondaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            primaryColor = NSColor.labelColor.usingColorSpace(.sRGB) ?? NSColor.labelColor
            secondaryColor = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? NSColor.secondaryLabelColor
        }

        // Hide all content sub-elements first and clear hidden text strings so CA releases backing stores
        imageSurfaceView.isHidden = true
        imagePlaceholderLayer.isHidden = true
        base64ImageLayer.isHidden = true
        imageMetaLayer.isHidden = true
        imageMetaLayer.string = nil
        bodyTextLayer.isHidden = true
        bodyTextLayer.string = nil
        calcPillLayer.isHidden = true
        calcTextLayer.string = nil
        footerIconLayer.isHidden = true
        footerTextLayer.isHidden = true
        footerTextLayer.string = nil
        colorSwatchLayer.isHidden = true
        colorHexLayer.isHidden = true
        colorHexLayer.string = nil
        for idx in 0..<3 {
            fileRowIconLayers[idx].isHidden = true
            fileRowIconLayers[idx].contents = nil
            fileRowTextLayers[idx].isHidden = true
            fileRowTextLayers[idx].string = nil
        }
        fileOverflowLayer.isHidden = true
        fileOverflowLayer.string = nil
        centerIconLayer.isHidden = true
        centerTextLayer.isHidden = true
        centerTextLayer.string = nil

        // Determine if exotic SwiftUI fallback is needed
        let activeSmart = smartItemID == item.uniqueId ? smartState : SmartContentState()
        let needsLinkCard = DeckUserDefaults.enableLinkPreview && (item.itemType == .url || (item.itemType == .text && item.url != nil))
        let needsPDFCard = item.itemType == .file && item.isPDF
        let needsSmartBadgeFallback = !activeSmart.isMarkdown && activeSmart.hasOtherSmartContent && activeSmart.analysis != nil

        if !item.isMissingFile && !item.isUnsupported && (needsLinkCard || needsPDFCard || needsSmartBadgeFallback) {
            mountFallbackHostingView(for: item, needsLinkCard: needsLinkCard, needsPDFCard: needsPDFCard, smart: activeSmart)
            return
        }
        removeFallbackHostingView()

        if item.isMissingFile {
            centerIconLayer.isHidden = false
            centerIconLayer.contents = Self.cachedSymbolCGImage(name: "exclamationmark.triangle.fill", pointSize: 22, color: .systemOrange, colorKey: 21)
            centerTextLayer.isHidden = false
            centerTextLayer.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            centerTextLayer.fontSize = 11
            centerTextLayer.foregroundColor = secondaryColor.cgColor
            centerTextLayer.string = (item.itemType == .image || item.isFileURLImage)
                ? String(localized: "图片已被移动或删除", comment: "Missing image file message")
                : String(localized: "文件已被移动或删除", comment: "Missing file message")
            return
        }

        if item.isUnsupported {
            if item.isFigmaClipboard {
                centerIconLayer.isHidden = false
                if let img = NSImage(named: "figma-logo") {
                    var r = NSRect(x: 0, y: 0, width: 64, height: 64)
                    centerIconLayer.contents = img.cgImage(forProposedRect: &r, context: nil, hints: nil)
                }
            } else {
                centerTextLayer.isHidden = false
                centerTextLayer.font = NSFont.systemFont(ofSize: 12, weight: .medium)
                centerTextLayer.fontSize = 12
                centerTextLayer.foregroundColor = secondaryColor.cgColor
                centerTextLayer.string = NSLocalizedString("Deck 无法解析本剪贴板内容", comment: "Clipboard: unsupported content")
            }
            return
        }

        switch item.itemType {
        case .image:
            if let lease = imageSurfaceLease {
                imageSurfaceView.isHidden = false
                imageSurfaceView.apply(lease: lease)
                imagePlaceholderLayer.isHidden = true
            } else {
                imageSurfaceView.isHidden = true
                imagePlaceholderLayer.isHidden = false
            }
            imageMetaLayer.isHidden = false
            imageMetaLayer.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            imageMetaLayer.fontSize = 10
            imageMetaLayer.foregroundColor = secondaryColor.cgColor
            imageMetaLayer.string = formattedImageMetaText()

        case .color:
            if let color = item.colorValue {
                colorSwatchLayer.isHidden = false
                colorSwatchLayer.backgroundColor = color.cgColor
                colorSwatchLayer.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
            }
            colorHexLayer.isHidden = false
            let fontSize = 14 + contentFontIncrease
            colorHexLayer.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
            colorHexLayer.fontSize = fontSize
            colorHexLayer.foregroundColor = primaryColor.cgColor
            colorHexLayer.string = item.searchText

        case .code:
            bodyTextLayer.isHidden = false
            let fontSize = 10 + contentFontIncrease
            let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            bodyTextLayer.string = NSAttributedString(
                string: String(item.listText.prefix(codePrefixLength)),
                attributes: [.font: font, .foregroundColor: primaryColor]
            )
            footerIconLayer.isHidden = false
            footerIconLayer.contents = Self.cachedSymbolCGImage(name: "chevron.left.forwardslash.chevron.right", pointSize: 10, color: secondaryColor, colorKey: dark ? 13 : 12)
            footerTextLayer.isHidden = false
            footerTextLayer.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            footerTextLayer.fontSize = 10
            footerTextLayer.foregroundColor = secondaryColor.cgColor
            footerTextLayer.string = item.displayDescription()

        case .file:
            if item.isMarkdownFile {
                bodyTextLayer.isHidden = false
                if markdownItemID == item.uniqueId, let md = markdownAttributed {
                    bodyTextLayer.string = md
                } else {
                    let fallback = item.firstMarkdownPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? item.displayDescription()
                    bodyTextLayer.string = NSAttributedString(
                        string: fallback,
                        attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: primaryColor]
                    )
                }
                footerTextLayer.isHidden = false
                footerTextLayer.font = NSFont.systemFont(ofSize: 10, weight: .regular)
                footerTextLayer.fontSize = 10
                footerTextLayer.foregroundColor = secondaryColor.cgColor
                footerTextLayer.string = item.displayDescription()
            } else if let paths = item.filePaths {
                let rowFontSize = 11 + contentFontIncrease
                let rowFont = NSFont.systemFont(ofSize: rowFontSize, weight: .regular)
                for (idx, path) in paths.prefix(3).enumerated() {
                    let icon = fileIconCGImages[idx]
                        ?? IconCache.shared.cachedCGImage(forFile: path)
                        ?? Self.cachedSymbolCGImage(name: "doc", pointSize: 16, color: secondaryColor, colorKey: dark ? 15 : 14)
                    fileRowIconLayers[idx].isHidden = false
                    fileRowIconLayers[idx].contents = icon
                    fileRowTextLayers[idx].isHidden = false
                    fileRowTextLayers[idx].font = rowFont
                    fileRowTextLayers[idx].fontSize = rowFontSize
                    fileRowTextLayers[idx].foregroundColor = primaryColor.cgColor
                    fileRowTextLayers[idx].string = URL(fileURLWithPath: path).lastPathComponent
                }
                if paths.count > 3 {
                    fileOverflowLayer.isHidden = false
                    fileOverflowLayer.font = NSFont.systemFont(ofSize: 10, weight: .regular)
                    fileOverflowLayer.fontSize = 10
                    fileOverflowLayer.foregroundColor = secondaryColor.cgColor
                    fileOverflowLayer.string = "还有 \(paths.count - 3) 个文件"
                }
            }

        case .url:
            centerIconLayer.isHidden = false
            centerIconLayer.contents = Self.cachedSymbolCGImage(name: "globe", pointSize: 24, color: secondaryColor, colorKey: dark ? 17 : 16)
            bodyTextLayer.isHidden = false
            let fontSize = 11 + contentFontIncrease
            bodyTextLayer.string = NSAttributedString(
                string: item.searchText,
                attributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.systemBlue]
            )

        default:
            // Plain text or Markdown text card
            bodyTextLayer.isHidden = false
            if activeSmart.isMarkdown, markdownItemID == item.uniqueId, let md = markdownAttributed {
                bodyTextLayer.string = md
            } else {
                let fontSize = 12 + contentFontIncrease
                let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
                bodyTextLayer.string = NSAttributedString(
                    string: String(item.listText.prefix(textPrefixLength)),
                    attributes: [.font: font, .foregroundColor: primaryColor]
                )
            }
            if !activeSmart.isMarkdown, let calc = activeSmart.calculationResult {
                calcPillLayer.isHidden = false
                let pillText = NSMutableAttributedString(
                    string: "= ",
                    attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.systemCyan]
                )
                pillText.append(NSAttributedString(
                    string: calc.formattedResult,
                    attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.systemCyan]
                ))
                calcTextLayer.string = pillText
            }
            footerTextLayer.isHidden = false
            footerTextLayer.font = NSFont.systemFont(ofSize: 10, weight: .regular)
            footerTextLayer.fontSize = 10
            footerTextLayer.foregroundColor = secondaryColor.cgColor
            footerTextLayer.string = item.displayDescription()
        }
    }

    private func mountFallbackHostingView(
        for item: ClipboardItem,
        needsLinkCard: Bool,
        needsPDFCard: Bool,
        smart: SmartContentState
    ) {
        let contentH = cardSize - Const.cardHeaderSize
        let view: AnyView
        if needsLinkCard {
            view = AnyView(LinkPreviewCard(item: item, contentHeight: contentH))
        } else if needsPDFCard {
            view = AnyView(PDFThumbnailView(item: item, isHorizontalLayout: true))
        } else if let analysis = smart.analysis {
            view = AnyView(
                VStack(alignment: .leading, spacing: Const.space4) {
                    SmartContentBadge(analysis: analysis, isMarkdown: false, calculationResult: nil)
                    Text(item.listText.prefix(textPrefixLength))
                        .font(.system(size: 12 + contentFontIncrease))
                        .foregroundStyle(.primary)
                        .lineLimit(max(5, textLineLimit - 1))
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Text(item.displayDescription())
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(Const.space12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            )
        } else {
            return
        }

        if let host = fallbackHostingView {
            host.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            host.layer?.contentsFormat = .RGBA8Uint
            host.layer?.drawsAsynchronously = false
            addSubview(host)
            fallbackHostingView = host
        }
        fallbackHostItemID = item.uniqueId
    }

    // MARK: - Geometry Layout

    func layoutCardLayers(for item: ClipboardItem) {
        let m = HistoryStripView.margin
        let size = cardSize
        let cardBox = CGRect(x: m, y: m, width: size, height: size)
        cardRect = cardBox

        let continuousPath = Self.continuousShadowPath(for: size)
        ambientShadowLayer.frame = cardBox
        ambientShadowLayer.shadowPath = continuousPath
        contactShadowLayer.frame = cardBox
        contactShadowLayer.shadowPath = continuousPath

        cardContainerLayer.frame = cardBox
        selectionBorderLayer.frame = cardBox

        // Header
        let headerH = Const.cardHeaderSize
        headerLayer.frame = CGRect(x: 0, y: 0, width: size, height: headerH)
        let padH = Const.space12

        if !customTitleLayer.isHidden {
            let h = ceil(titleFontSize * 1.25)
            customTitleLayer.frame = CGRect(x: padH, y: floor((headerH - h) * 0.5), width: max(1, size - padH * 2), height: h)
        } else {
            var leftX = padH
            if !appIconLayer.isHidden {
                let iconSz = headerAppIconSize
                appIconLayer.frame = CGRect(x: leftX, y: floor((headerH - iconSz) * 0.5), width: iconSz, height: iconSz)
                leftX += iconSz + Const.space8
            }

            var rightX = size - padH
            if !queueLabelLayer.isHidden {
                let qw: CGFloat = 28
                queueLabelLayer.frame = CGRect(x: rightX - qw, y: floor((headerH - 14) * 0.5), width: qw, height: 14)
                rightX -= qw + 4
            } else {
                let hasMulti = !multiImageLabelLayer.isHidden
                let hasTimer = !timerIconLayer.isHidden
                let topRowY: CGFloat = hasMulti ? 6 : floor((headerH - 16) * 0.5)
                var iconRight = rightX
                if hasTimer {
                    timerIconLayer.frame = CGRect(x: iconRight - 12, y: topRowY + 2, width: 12, height: 12)
                    iconRight -= 16
                }
                typeIconLayer.frame = CGRect(x: iconRight - 16, y: topRowY, width: 16, height: 16)
                iconRight -= 20
                if hasMulti {
                    multiImageLabelLayer.frame = CGRect(x: rightX - 44, y: 23, width: 44, height: 12)
                    rightX = min(iconRight, rightX - 48)
                } else {
                    rightX = iconRight
                }
            }

            let textW = max(20, rightX - leftX)
            let nameH: CGFloat = 14
            let timeH: CGFloat = 13
            let stackH = nameH + 1 + timeH
            let topY = floor((headerH - stackH) * 0.5)
            appNameLayer.frame = CGRect(x: leftX, y: topY, width: textW, height: nameH)
            timestampLayer.frame = CGRect(x: leftX, y: topY + nameH + 1, width: textW, height: timeH)
        }

        // Content
        let contentH = max(1, size - headerH)
        let contentFrame = CGRect(x: 0, y: headerH, width: size, height: contentH)
        contentLayer.frame = contentFrame
        checkerLayer.frame = CGRect(origin: .zero, size: contentFrame.size)

        if let host = fallbackHostingView {
            host.frame = CGRect(x: m, y: m + headerH, width: size, height: contentH)
            host.layer?.cornerRadius = Const.radius
            host.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            host.layer?.masksToBounds = true
        }

        if item.itemType == .image && !item.isMissingFile && !item.isUnsupported {
            let metaH: CGFloat = 13
            let metaY = contentH - Const.space4 - Const.space4 - metaH
            imageMetaLayer.frame = CGRect(x: Const.space8, y: metaY, width: size - Const.space8 * 2, height: metaH)
            let imgBox = CGRect(x: Const.space8, y: 0, width: size - Const.space8 * 2, height: max(1, metaY - Const.space4))
            imagePlaceholderLayer.frame = imgBox
            imagePlaceholderIconLayer.frame = CGRect(x: floor((imgBox.width - 28) * 0.5), y: floor((imgBox.height - 28) * 0.5), width: 28, height: 28)
            imageSurfaceView.frame = CGRect(x: m + imgBox.minX, y: m + headerH + imgBox.minY, width: imgBox.width, height: imgBox.height)
        } else if item.itemType == .color && !item.isMissingFile && !item.isUnsupported {
            let swatchSz: CGFloat = 80
            let hexH = ceil((14 + contentFontIncrease) * 1.25)
            let totalH = swatchSz + Const.space12 + hexH
            let topY = floor((contentH - totalH) * 0.5)
            colorSwatchLayer.frame = CGRect(x: floor((size - swatchSz) * 0.5), y: topY, width: swatchSz, height: swatchSz)
            colorHexLayer.frame = CGRect(x: padH, y: topY + swatchSz + Const.space12, width: size - padH * 2, height: hexH)
        } else if item.itemType == .file && !item.isPDF && !item.isMarkdownFile && !item.isMissingFile && !item.isUnsupported {
            let rowH: CGFloat = 24
            var y = Const.space12
            for idx in 0..<3 where !fileRowIconLayers[idx].isHidden {
                fileRowIconLayers[idx].frame = CGRect(x: padH, y: y, width: rowH, height: rowH)
                let textH = ceil((11 + contentFontIncrease) * 1.25)
                fileRowTextLayers[idx].frame = CGRect(x: padH + rowH + Const.space8, y: y + floor((rowH - textH) * 0.5), width: max(1, size - padH * 2 - rowH - Const.space8), height: textH)
                y += rowH + Const.space8
            }
            if !fileOverflowLayer.isHidden {
                fileOverflowLayer.frame = CGRect(x: padH, y: contentH - Const.space12 - 14, width: size - padH * 2, height: 14)
            }
        } else if item.isMissingFile || item.isUnsupported {
            if item.isFigmaClipboard {
                centerIconLayer.frame = CGRect(x: floor((size - 64) * 0.5), y: floor((contentH - 64) * 0.5), width: 64, height: 64)
            } else if !centerIconLayer.isHidden {
                let iconSz: CGFloat = 26
                let textH: CGFloat = 32
                let topY = floor((contentH - (iconSz + Const.space8 + textH)) * 0.5)
                centerIconLayer.frame = CGRect(x: floor((size - iconSz) * 0.5), y: topY, width: iconSz, height: iconSz)
                centerTextLayer.frame = CGRect(x: padH, y: topY + iconSz + Const.space8, width: size - padH * 2, height: textH)
            } else {
                centerTextLayer.frame = CGRect(x: padH, y: floor((contentH - 48) * 0.5), width: size - padH * 2, height: 48)
            }
        } else if item.itemType == .url && !DeckUserDefaults.enableLinkPreview {
            centerIconLayer.frame = CGRect(x: padH, y: Const.space12, width: 26, height: 26)
            bodyTextLayer.frame = CGRect(x: padH, y: Const.space12 + 26 + Const.space8, width: size - padH * 2, height: max(1, contentH - Const.space12 * 2 - 34))
        } else if !bodyTextLayer.isHidden {
            let footerH: CGFloat = 13
            let footerY = contentH - Const.space12 - footerH
            let textW = max(1, size - padH * 2)

            if !calcPillLayer.isHidden, let attr = bodyTextLayer.string as? NSAttributedString {
                let pillH: CGFloat = 20
                let maxTextH = max(16, footerY - Const.space12 - pillH - Const.space8)
                let measured = attr.boundingRect(with: CGSize(width: textW, height: maxTextH), options: [.usesLineFragmentOrigin, .usesFontLeading])
                let usedH = min(maxTextH, ceil(measured.height))
                bodyTextLayer.frame = CGRect(x: padH, y: Const.space12, width: textW, height: usedH)

                let pillAttr = calcTextLayer.string as? NSAttributedString
                let pillW = min(textW, ceil((pillAttr?.size().width ?? 40)) + 12)
                calcPillLayer.frame = CGRect(x: padH, y: Const.space12 + usedH + Const.space4, width: pillW, height: pillH)
                calcPillLayer.cornerRadius = pillH * 0.5
                calcTextLayer.frame = CGRect(x: 6, y: 3, width: max(1, pillW - 12), height: pillH - 6)
            } else {
                let maxTextH = max(16, footerY - Const.space12 - Const.space4)
                bodyTextLayer.frame = CGRect(x: padH, y: Const.space12, width: textW, height: maxTextH)
            }

            if !footerIconLayer.isHidden {
                footerIconLayer.frame = CGRect(x: padH, y: footerY, width: 14, height: footerH)
                footerTextLayer.frame = CGRect(x: padH + 18, y: footerY, width: max(1, textW - 18), height: footerH)
            } else {
                footerTextLayer.frame = CGRect(x: padH, y: footerY, width: textW, height: footerH)
            }
        }

        // Selection badge (bottomTrailing, padding bottom: 8, trailing: 10)
        if !selectionRingLayer.isHidden {
            let textW = (selectionTextLayer.string as? String).map { CGFloat($0.count) * 7 + 10 } ?? 20
            let innerW = max(20, textW)
            let innerH: CGFloat = 20
            let ringW = innerW + 3
            let ringH = innerH + 3
            selectionRingLayer.frame = CGRect(x: cardBox.maxX - 10 - ringW, y: cardBox.maxY - 8 - ringH, width: ringW, height: ringH)
            selectionRingLayer.cornerRadius = ringH * 0.5
            selectionFillLayer.frame = CGRect(x: 1.5, y: 1.5, width: innerW, height: innerH)
            selectionFillLayer.cornerRadius = innerH * 0.5
            selectionTextLayer.frame = CGRect(x: 0, y: 3, width: innerW, height: 14)
        }

        // Quick paste badge (bottomTrailing, padding bottom: 7, trailing: 4)
        if !quickPasteBgLayer.isHidden {
            let numLen = CGFloat((quickPasteTextLayer.string as? String)?.count ?? 1)
            let w: CGFloat = 3 + 13 + 1.5 + numLen * 7.5 + 3
            let h: CGFloat = 18
            quickPasteBgLayer.frame = CGRect(x: cardBox.maxX - 4 - w, y: cardBox.maxY - 7 - h, width: w, height: h)
            quickPasteIconLayer.frame = CGRect(x: 3, y: 2, width: 13, height: 14)
            quickPasteTextLayer.frame = CGRect(x: 17.5, y: 1.5, width: w - 20.5, height: 15)
        }
    }

    func formattedImageMetaText() -> String {
        let dims = imageDimensionText ?? NSLocalizedString("图片", comment: "Clipboard item description: image")
        let sizeText = imageFileSizeText ?? "—"
        return "\(dims) \(sizeText)"
    }

    private func headerTypeSymbolName(for item: ClipboardItem) -> String {
        guard item.itemType == .url, let url = item.url else {
            return item.itemType.icon
        }
        switch AppleStreamingMetadataResolver.classifyForCardIcon(url: url) {
        case .podcast:
            if #available(macOS 26.0, *) { return "apple.podcasts.pages" }
            return "dot.radiowaves.left.and.right"
        case .appleMusicSong:
            return "music.note"
        case .appleMusicAlbum:
            return "music.note.list"
        case .none:
            return item.itemType.icon
        }
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilitySelected() -> Bool { isSelected }

    override func accessibilityLabel() -> String? {
        guard let item else { return nil }
        return item.displayTitle ?? item.displayDescription()
    }

    override func accessibilityValue() -> Any? {
        selectionNumber.map {
            String(format: NSLocalizedString("已选第 %lld 项", comment: "VoiceOver: the place of an item among the selected ones"), Int64($0))
        } ?? ""
    }
}
