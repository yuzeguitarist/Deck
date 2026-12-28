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

    /// The app icon keeps this distance to the card's edges, and so shares the center of its corner.
    static let headerIconInset: CGFloat = 8
    static let headerIconSize: CGFloat = Const.cardHeaderSize - headerIconInset * 2
    /// Around the picture of an image card, whose corners share the centers of the card's corners as well.
    static let pictureInset: CGFloat = Const.space8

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

    // MARK: - Layer Tree Construction (Zero CATextLayers)

    func setupLayerTree() {
        guard let root = layer else { return }

        // Analytic continuous-squircle shadow layers under card container (zero offscreen pass)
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

        // Header (text surface underneath icon overlays so it can render with an opaque backing
        // and native CoreGraphics font smoothing)
        headerLayer.masksToBounds = true
        cardContainerLayer.addSublayer(headerLayer)

        headerTextSurfaceLayer.isOpaque = true
        headerLayer.addSublayer(headerTextSurfaceLayer)

        appIconLayer.contentsGravity = .resizeAspect
        appIconLayer.cornerCurve = .continuous
        appIconLayer.masksToBounds = true
        // Marks the edge of a white icon on a light header.
        appIconLayer.borderColor = NSColor.black.withAlphaComponent(0.09).cgColor
        headerLayer.addSublayer(appIconLayer)

        typeIconLayer.contentsGravity = .center
        headerLayer.addSublayer(typeIconLayer)

        timerIconLayer.contentsGravity = .center
        headerLayer.addSublayer(timerIconLayer)

        // Content area
        contentLayer.masksToBounds = true
        cardContainerLayer.addSublayer(contentLayer)

        checkerLayer.masksToBounds = true
        contentLayer.addSublayer(checkerLayer)

        contentLayer.addSublayer(imagePlaceholderLayer)

        imagePlaceholderIconLayer.contentsGravity = .center
        imagePlaceholderLayer.addSublayer(imagePlaceholderIconLayer)

        base64ImageLayer.contentsGravity = .resizeAspect
        contentLayer.addSublayer(base64ImageLayer)

        contentLayer.addSublayer(contentTextSurfaceLayer)

        footerIconLayer.contentsGravity = .center
        contentLayer.addSublayer(footerIconLayer)

        colorSwatchLayer.cornerRadius = Const.radius - Self.pictureInset
        colorSwatchLayer.cornerCurve = .continuous
        colorSwatchLayer.borderWidth = 1
        colorSwatchLayer.masksToBounds = true
        contentLayer.addSublayer(colorSwatchLayer)

        for idx in 0..<3 {
            fileRowIconLayers[idx].contentsGravity = .resizeAspect
            contentLayer.addSublayer(fileRowIconLayers[idx])
        }

        centerIconLayer.contentsGravity = .resizeAspect
        contentLayer.addSublayer(centerIconLayer)

        // Embedded pooled IOSurface image view (positioned above cardContainerLayer in view coords)
        imageSurfaceView.translatesAutoresizingMaskIntoConstraints = false
        imageSurfaceView.isHidden = true
        addSubview(imageSurfaceView)

        // Selection border above container & image surface
        selectionBorderLayer.cornerRadius = Const.radius
        selectionBorderLayer.cornerCurve = .continuous
        selectionBorderLayer.borderWidth = 2
        selectionBorderLayer.backgroundColor = nil
        // Views, such as the content of a link card, lie above every plain layer unless it is raised.
        selectionBorderLayer.zPosition = 10
        root.addSublayer(selectionBorderLayer)

        // Selection / quick-paste badge surface (only visible when needed)
        badgeSurfaceLayer.isHidden = true
        badgeSurfaceLayer.zPosition = 11
        root.addSublayer(badgeSurfaceLayer)
    }

    // MARK: - Colors & Non-Text Graphics

    private static var cachedLabelColors: [Bool: (primary: NSColor, secondary: NSColor, tertiary: NSColor)] = [:]
    static let darkHeaderBgCG = NSColor(srgbRed: 0.27, green: 0.27, blue: 0.285, alpha: 1.0).cgColor
    static let lightHeaderBgCG = NSColor(srgbRed: 0.955, green: 0.955, blue: 0.97, alpha: 1.0).cgColor
    static let darkContentBgCG = NSColor(srgbRed: 0.215, green: 0.215, blue: 0.23, alpha: 1.0).cgColor
    static let lightContentBgCG = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0).cgColor
    private static let blackCG = NSColor.black.cgColor
    private static let clearCG = NSColor.clear.cgColor
    private static let darkBorderCG = NSColor.white.withAlphaComponent(0.5).cgColor
    private static let lightBorderCG = NSColor.black.withAlphaComponent(0.4).cgColor
    static let imageFallbackLabel = NSLocalizedString("图片", comment: "Clipboard item description: image")

    func resolvedLabelColors() -> (primary: NSColor, secondary: NSColor, tertiary: NSColor) {
        let dark = isDarkAppearance
        if let hit = Self.cachedLabelColors[dark] {
            return hit
        }
        // Solid opaque ink colors on opaque card surfaces keep light-mode text and code crisp
        // instead of washing out through translucent label alpha.
        let resolved: (primary: NSColor, secondary: NSColor, tertiary: NSColor)
        if dark {
            resolved = (
                NSColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1.0),
                NSColor(srgbRed: 0.62, green: 0.62, blue: 0.66, alpha: 1.0),
                NSColor(srgbRed: 0.45, green: 0.45, blue: 0.49, alpha: 1.0)
            )
        } else {
            resolved = (
                NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1.0),
                NSColor(srgbRed: 0.40, green: 0.40, blue: 0.44, alpha: 1.0),
                NSColor(srgbRed: 0.56, green: 0.56, blue: 0.60, alpha: 1.0)
            )
        }
        Self.cachedLabelColors[dark] = resolved
        return resolved
    }

    func applyColorsAndTypography(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let scale = max(1, backingScale)
        let (_, secondaryColor, tertiaryColor) = resolvedLabelColors()
        let contentBg = dark ? Self.darkContentBgCG : Self.lightContentBgCG

        // Apply appearance-static shadow & chrome properties only when appearance actually changes.
        if lastThemeDarkApplied != dark {
            lastThemeDarkApplied = dark
            let headerBg = dark ? Self.darkHeaderBgCG : Self.lightHeaderBgCG
            ambientShadowLayer.backgroundColor = contentBg
            ambientShadowLayer.shadowColor = Self.blackCG
            ambientShadowLayer.shadowOpacity = dark ? 0.40 : 0.14
            ambientShadowLayer.shadowRadius = 14
            ambientShadowLayer.shadowOffset = CGSize(width: 0, height: 5)

            contactShadowLayer.backgroundColor = contentBg
            contactShadowLayer.shadowColor = Self.blackCG
            contactShadowLayer.shadowOpacity = dark ? 0.50 : 0.12
            contactShadowLayer.shadowRadius = dark ? 1.0 : 0.75
            contactShadowLayer.shadowOffset = CGSize(width: 0, height: dark ? 0 : 0.5)

            cardContainerLayer.backgroundColor = contentBg
            headerLayer.backgroundColor = headerBg
            selectionBorderLayer.borderColor = dark ? Self.darkBorderCG : Self.lightBorderCG
            imagePlaceholderIconLayer.contents = Self.cachedSymbolCGImage(name: "photo", pointSize: 20, color: tertiaryColor, colorKey: dark ? 31 : 30)
        }

        let targetContentBg = (item.itemType == .image || item.isFileURLImage) ? Self.clearCG : contentBg
        if contentLayer.backgroundColor !== targetContentBg {
            contentLayer.backgroundColor = targetContentBg
        }

        if abs(lastScaleApplied - scale) > 0.01 {
            lastScaleApplied = scale
            headerTextSurfaceLayer.contentsScale = scale
            contentTextSurfaceLayer.contentsScale = scale
            badgeSurfaceLayer.contentsScale = scale
            appIconLayer.contentsScale = scale
            typeIconLayer.contentsScale = scale
            timerIconLayer.contentsScale = scale
            imagePlaceholderIconLayer.contentsScale = scale
            footerIconLayer.contentsScale = scale
            centerIconLayer.contentsScale = scale
            for idx in 0..<fileRowIconLayers.count {
                fileRowIconLayers[idx].contentsScale = scale
            }
        }

        // Header graphic icons
        if item.displayTitle != nil {
            appIconLayer.isHidden = true
            typeIconLayer.isHidden = true
            timerIconLayer.isHidden = true
        } else {
            if let sourcePath = item.sourceIconFilePath {
                appIconLayer.isHidden = false
                showAppIcon(IconCache.shared.cachedCGImage(forFile: sourcePath), at: sourcePath)
            } else {
                appIconLayer.isHidden = true
                appIconLayer.contents = nil
            }

            if queuePosition != nil {
                typeIconLayer.isHidden = true
                timerIconLayer.isHidden = true
            } else {
                typeIconLayer.isHidden = false
                let symName = headerTypeSymbolName(for: item)
                typeIconLayer.contents = Self.cachedSymbolCGImage(name: symName, pointSize: 12, color: secondaryColor, colorKey: dark ? 11 : 10)

                if item.isTemporary {
                    timerIconLayer.isHidden = false
                    timerIconLayer.contents = Self.cachedSymbolCGImage(name: "timer", pointSize: 10, color: NSColor.systemOrange, colorKey: 20)
                } else {
                    timerIconLayer.isHidden = true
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

        updateDynamicOverlays(for: item)
    }

    /// Fits the visible part of an app icon to its place, whatever margin the icon file leaves around it.
    func showAppIcon(_ icon: CGImage?, at path: String) {
        appIconLayer.contents = icon
        guard let icon else {
            // The outline of the icon before it must not stay.
            appIconLayer.borderWidth = 0
            return
        }
        let shape = AppIconShape.of(icon, at: path)
        appIconLayer.contentsRect = shape.visibleRect
        appIconLayer.cornerRadius = shape.isTile ? Const.radius - Self.headerIconInset : 0
        appIconLayer.borderWidth = shape.isTile ? 0.5 : 0
    }

    func updateDynamicOverlays(for item: ClipboardItem) {
        selectionBorderLayer.isHidden = !isSelected
        if queuePosition != nil, item.displayTitle == nil {
            typeIconLayer.isHidden = true
            timerIconLayer.isHidden = true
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

    /// Below the color, which has the place that a picture has on its card.
    var colorNameFrame: CGRect {
        let height = ceil((14 + contentFontIncrease) * 1.25)
        return CGRect(x: 0, y: cardSize - Const.cardHeaderSize - Const.space8 - height, width: cardSize, height: height)
    }

    /// Whether the card lists its files by icon and name. Every card does whose files are gone, since nothing
    /// else is left to show of them.
    func showsFileRows(_ item: ClipboardItem) -> Bool {
        !item.isUnsupported && (item.isMissingFile || (item.itemType == .file && !item.isPDF && !item.isMarkdownFile))
    }

    // MARK: - Content Mode Switching (Graphic Layers)

    func updateContentPresentation(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let (_, secondaryColor, _) = resolvedLabelColors()

        imageSurfaceView.isHidden = true
        imagePlaceholderLayer.isHidden = true
        base64ImageLayer.isHidden = true
        footerIconLayer.isHidden = true
        colorSwatchLayer.isHidden = true
        for idx in 0..<3 {
            fileRowIconLayers[idx].isHidden = true
            fileRowIconLayers[idx].contents = nil
        }
        centerIconLayer.isHidden = true

        let activeSmart = smartItemID == item.uniqueId ? smartState : SmartContentState()
        let needsLinkCard = DeckUserDefaults.enableLinkPreview && (item.itemType == .url || (item.itemType == .text && item.url != nil))
        let needsPDFCard = item.itemType == .file && item.isPDF
        let needsSmartBadgeFallback = !activeSmart.isMarkdown && activeSmart.hasOtherSmartContent && activeSmart.analysis != nil

        if !item.isMissingFile && !item.isUnsupported && (needsLinkCard || needsPDFCard || needsSmartBadgeFallback) {
            mountFallbackHostingView(for: item, needsLinkCard: needsLinkCard, needsPDFCard: needsPDFCard, smart: activeSmart)
            return
        }
        removeFallbackHostingView()

        if showsFileRows(item) {
            for (idx, path) in item.normalizedFilePaths.prefix(3).enumerated() {
                fileRowIconLayers[idx].isHidden = false
                fileRowIconLayers[idx].opacity = item.isMissingFile ? 0.45 : 1
                fileRowIconLayers[idx].contents = fileIconCGImages[idx]
                    ?? IconCache.shared.cachedCGImage(forFile: path)
                    ?? Self.cachedSymbolCGImage(name: "doc", pointSize: 16, color: secondaryColor, colorKey: dark ? 15 : 14)
            }
            return
        }

        if item.isUnsupported {
            if item.isFigmaClipboard {
                centerIconLayer.isHidden = false
                if let img = NSImage(named: "figma-logo") {
                    var r = NSRect(x: 0, y: 0, width: 64, height: 64)
                    centerIconLayer.contents = img.cgImage(forProposedRect: &r, context: nil, hints: nil)
                }
            }
            return
        }

        switch item.itemType {
        case .image:
            if let lease = imageSurfaceLease, lease.itemID == item.uniqueId {
                imageSurfaceView.isHidden = false
                imageSurfaceView.apply(lease: lease, expectedItemID: item.uniqueId)
                imagePlaceholderLayer.isHidden = true
            } else {
                imageSurfaceView.apply(lease: nil)
                imageSurfaceView.isHidden = true
                imagePlaceholderLayer.isHidden = false
            }

        case .color:
            if let color = item.colorValue {
                colorSwatchLayer.isHidden = false
                colorSwatchLayer.backgroundColor = color.cgColor
                colorSwatchLayer.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
            }

        case .code:
            footerIconLayer.isHidden = false
            footerIconLayer.contents = Self.cachedSymbolCGImage(
                name: "chevron.left.forwardslash.chevron.right",
                pointSize: 10,
                color: secondaryColor,
                colorKey: dark ? 13 : 12
            )

        case .url:
            centerIconLayer.isHidden = false
            centerIconLayer.contents = Self.cachedSymbolCGImage(name: "globe", pointSize: 24, color: secondaryColor, colorKey: dark ? 17 : 16)

        default:
            break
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

        // Lies on the whole card, below the header, so it has the corners of the card. The card covers the glass of
        // the panel, so its text has plain colors, not those of text on glass.
        let content = AnyView(view.padding(.top, Const.cardHeaderSize).environment(\.backgroundMaterial, nil))
        if let host = fallbackHostingView {
            host.rootView = content
        } else {
            let host = NSHostingView(rootView: content)
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor.clear.cgColor
            host.layer?.contentsFormat = .RGBA8Uint
            host.layer?.drawsAsynchronously = false
            addSubview(host)
            fallbackHostingView = host
        }
        fallbackHostItemID = item.uniqueId
    }

    // MARK: - Geometry Layout & Pooled Text Surface Rendering

    func layoutCardLayers(
        for item: ClipboardItem,
        allowDeferredText: Bool? = nil
    ) {
        let allowDeferredText = allowDeferredText ?? CardTextSurfacePool.shared.isActivelyScrolling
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

        // Header geometry
        let headerH = Const.cardHeaderSize
        headerLayer.frame = CGRect(x: 0, y: 0, width: size, height: headerH)
        headerTextSurfaceLayer.frame = CGRect(x: 0, y: 0, width: size, height: headerH)
        let padH = Const.space12

        if item.displayTitle == nil {
            if !appIconLayer.isHidden {
                appIconLayer.frame = CGRect(
                    x: Self.headerIconInset, y: Self.headerIconInset, width: Self.headerIconSize, height: Self.headerIconSize
                )
            }
            if queuePosition == nil {
                let imageCount = item.pasteboardType == .fileURL ? item.normalizedFilePaths.count : 0
                let hasMulti = imageCount > 1
                let hasTimer = !timerIconLayer.isHidden
                let topRowY: CGFloat = hasMulti ? 6 : floor((headerH - 16) * 0.5)
                var iconRight = size - padH
                if hasTimer {
                    timerIconLayer.frame = CGRect(x: iconRight - 12, y: topRowY + 2, width: 12, height: 12)
                    iconRight -= 16
                }
                typeIconLayer.frame = CGRect(x: iconRight - 16, y: topRowY, width: 16, height: 16)
            }
        }

        // Content geometry
        let contentH = max(1, size - headerH)
        let contentFrame = CGRect(x: 0, y: headerH, width: size, height: contentH)
        contentLayer.frame = contentFrame
        checkerLayer.frame = CGRect(origin: .zero, size: contentFrame.size)

        if let host = fallbackHostingView {
            host.frame = cardBox
            host.layer?.cornerRadius = Const.radius
            host.layer?.masksToBounds = true
        }

        if item.itemType == .image && !item.isMissingFile && !item.isUnsupported && fallbackHostingView == nil {
            let metaH: CGFloat = 15
            let metaY = contentH - Const.space4 - Const.space4 - 13
            let inset = Self.pictureInset
            let imgBox = CGRect(x: inset, y: inset, width: size - inset * 2, height: max(1, metaY - Const.space6 - inset))
            imagePlaceholderLayer.frame = imgBox
            imagePlaceholderIconLayer.frame = CGRect(x: floor((imgBox.width - 28) * 0.5), y: floor((imgBox.height - 28) * 0.5), width: 28, height: 28)
            let targetImgFrame = CGRect(x: m + imgBox.minX, y: m + headerH + imgBox.minY, width: imgBox.width, height: imgBox.height)
            if imageSurfaceView.frame != targetImgFrame {
                imageSurfaceView.frame = targetImgFrame
            }
            contentTextSurfaceLayer.frame = CGRect(x: Const.space8, y: metaY - 1, width: size - Const.space8 * 2, height: metaH)
        } else {
            contentTextSurfaceLayer.frame = CGRect(origin: .zero, size: contentFrame.size)
            if item.itemType == .color && !item.isMissingFile && !item.isUnsupported {
                colorSwatchLayer.frame = CGRect(
                    x: Self.pictureInset, y: Self.pictureInset, width: size - Self.pictureInset * 2,
                    height: colorNameFrame.minY - Const.space6 - Self.pictureInset
                )
            } else if showsFileRows(item) {
                let rowH: CGFloat = 24
                var y = Const.space12
                for idx in 0..<3 where !fileRowIconLayers[idx].isHidden {
                    fileRowIconLayers[idx].frame = CGRect(x: padH, y: y, width: rowH, height: rowH)
                    y += rowH + Const.space8
                }
            } else if item.isUnsupported {
                if item.isFigmaClipboard {
                    centerIconLayer.frame = CGRect(x: floor((size - 64) * 0.5), y: floor((contentH - 64) * 0.5), width: 64, height: 64)
                } else if !centerIconLayer.isHidden {
                    let iconSz: CGFloat = 26
                    let textH: CGFloat = 32
                    let topY = floor((contentH - (iconSz + Const.space8 + textH)) * 0.5)
                    centerIconLayer.frame = CGRect(x: floor((size - iconSz) * 0.5), y: topY, width: iconSz, height: iconSz)
                }
            } else if item.itemType == .url && !DeckUserDefaults.enableLinkPreview {
                centerIconLayer.frame = CGRect(x: padH, y: Const.space12, width: 26, height: 26)
            } else if !footerIconLayer.isHidden {
                footerIconLayer.frame = CGRect(x: padH, y: Self.footerY(in: contentH), width: 14, height: Self.footerHeight)
            }
        }

        // Render immediately when stationary (panel open, new clip, tag filter, appearance flip)
        // so cards never commit a blank frame; coalesce pre-commit only during active 120 Hz scroll.
        renderHeaderTextSurface(for: item, allowDeferred: allowDeferredText)
        renderContentTextSurface(for: item, allowDeferred: allowDeferredText)
        renderBadgeSurface(cardBox: cardBox, allowDeferred: allowDeferredText)
    }


    static let footerHeight: CGFloat = 13

    /// The upper edge of the last line. Its characters end two points above the box of the line, so the box goes
    /// that much below the margin, and the characters keep the same distance to the bottom as to the side.
    static func footerY(in contentHeight: CGFloat) -> CGFloat {
        contentHeight - Const.space12 + 2 - footerHeight
    }

    func formattedImageMetaText() -> String {
        let dims = imageDimensionText ?? Self.imageFallbackLabel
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

    override func isAccessibilityElement() -> Bool {
        isSlotActive && !isEditingTitle && !isBlurred && !isFading && !isWidthCollapsing
    }

    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityElement(), let item, let onTap else { return false }
        onTap(item)
        return true
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilitySelected() -> Bool { isAccessibilityElement() && isSelected }

    override func accessibilityLabel() -> String? {
        guard isAccessibilityElement(), let item else { return nil }
        if let title = item.displayTitle { return title }
        switch item.itemType {
        case .text, .richText, .code:
            return String(item.listText.prefix(textPrefixLength))
        default:
            return item.displayDescription()
        }
    }

    override func accessibilityValue() -> Any? {
        guard isAccessibilityElement() else { return nil }
        return selectionNumber.map {
            String(format: NSLocalizedString("已选第 %lld 项", comment: "VoiceOver: the place of an item among the selected ones"), Int64($0))
        } ?? ""
    }
}
