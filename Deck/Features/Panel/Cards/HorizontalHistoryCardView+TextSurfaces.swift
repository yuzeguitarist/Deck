// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

extension HorizontalHistoryCardView {
    // MARK: - Pre-Allocated Static Fonts & Labels (Zero CoreText TASCIIDataCache Churn)

    private struct ScaledFontKey: Hashable {
        let kind: UInt8 // 0 = regular, 1 = semibold, 2 = monoRegular, 3 = monoMedium
        let sizeTenth: Int
    }

    private static let unknownAppLabel = NSLocalizedString("未知", comment: "Unknown source app")
    private static let missingImageLabel = String(localized: "图片已被移动或删除", comment: "Missing image file message")
    private static let missingFileLabel = String(localized: "文件已被移动或删除", comment: "Missing file message")
    private static let unsupportedLabel = NSLocalizedString("Deck 无法解析本剪贴板内容", comment: "Clipboard: unsupported content")

    private static let appNameFont11Medium = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let dateFont10 = NSFont.systemFont(ofSize: 10, weight: .regular)
    private static let queueFont11Bold = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
    private static let multiFont9Medium = NSFont.systemFont(ofSize: 9, weight: .medium)
    private static let missingFont11Semibold = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let unsupportedFont12Medium = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let fallbackBodyFont12 = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let calcBoldFont11 = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
    private static let calcSemiboldFont11 = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
    private static let selBadgeFont11Semibold = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    private static let qpBadgeFont12 = NSFont.systemFont(ofSize: 12, weight: .regular)

    private static let selRingDarkCG = NSColor(red: 0.215, green: 0.215, blue: 0.23, alpha: 1.0).cgColor
    private static let selRingLightCG = NSColor.white.cgColor
    private static let selFillDarkCG = NSColor(white: 0.92, alpha: 1.0).cgColor
    private static let selFillLightCG = NSColor(white: 0.12, alpha: 1.0).cgColor
    private static let selFgDarkColor = NSColor(red: 0.11, green: 0.11, blue: 0.118, alpha: 1.0)
    private static let qpBgDarkCG = NSColor.black.withAlphaComponent(0.88).cgColor
    private static let qpBgLightCG = NSColor.white.withAlphaComponent(0.96).cgColor
    private static let qpFgDarkColor = NSColor.white.withAlphaComponent(0.72)
    private static let qpFgLightColor = NSColor.black.withAlphaComponent(0.42)

    private static var scaledFontCache: [ScaledFontKey: NSFont] = [:]

    private static func cachedScaledFont(kind: UInt8, size: CGFloat) -> NSFont {
        let key = ScaledFontKey(kind: kind, sizeTenth: Int((size * 10).rounded()))
        if let hit = scaledFontCache[key] { return hit }
        let font: NSFont = switch kind {
        case 1: .systemFont(ofSize: size, weight: .semibold)
        case 2: .monospacedSystemFont(ofSize: size, weight: .regular)
        case 3: .monospacedSystemFont(ofSize: size, weight: .medium)
        default: .systemFont(ofSize: size, weight: .regular)
        }
        if scaledFontCache.count >= 32 { scaledFontCache.removeAll(keepingCapacity: true) }
        scaledFontCache[key] = font
        return font
    }

    /// Maps semantic translucent label colors inside rendered Markdown (`NSColor.labelColor` /
    /// `secondaryLabelColor`) onto the card's solid ink tokens so Markdown cards match plain text
    /// and code cards in stroke weight and contrast, while preserving link/syntax-highlight hues.
    private static func crispCardAttributed(
        _ source: NSAttributedString,
        primaryColor: NSColor,
        secondaryColor: NSColor
    ) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        mutable.enumerateAttribute(.foregroundColor, in: fullRange, options: []) { value, range, _ in
            guard let color = value as? NSColor else {
                mutable.addAttribute(.foregroundColor, value: primaryColor, range: range)
                return
            }
            if color == NSColor.labelColor || color == NSColor.textColor {
                mutable.addAttribute(.foregroundColor, value: primaryColor, range: range)
            } else if color == NSColor.secondaryLabelColor {
                mutable.addAttribute(.foregroundColor, value: secondaryColor, range: range)
            }
        }
        return mutable
    }

    // MARK: - Deferred Pre-Commit Flush

    func flushDeferredTextSurfaces() {
        // Keep dirty flags sticky if the cell is not yet attached to a window;
        // `viewDidMoveToWindow()` flushes them immediately on attachment (`DeferredTextFlush` invariant).
        guard isSlotActive, !isHidden, superview != nil, window != nil, let item else { return }
        let doHeader = needsHeaderRender
        let doContent = needsContentRender
        let doBadge = needsBadgeRender
        needsHeaderRender = false
        needsContentRender = false
        needsBadgeRender = false
        if doHeader {
            renderHeaderTextSurface(for: item, allowDeferred: false)
        }
        if doContent {
            renderContentTextSurface(for: item, allowDeferred: false)
        }
        if doBadge {
            renderBadgeSurface(cardBox: cardRect, allowDeferred: false)
        }
    }

    // MARK: - Pooled CPU Text Surface Renderers

    func renderHeaderTextSurface(for item: ClipboardItem, allowDeferred: Bool = true) {
        let size = cardSize
        let headerH = Const.cardHeaderSize
        let scale = max(1, backingScale)
        let dark = isDarkAppearance
        let padH = Const.space12
        let customTitle = item.displayTitle ?? ""
        let dateStr = customTitle.isEmpty ? CardTextSurfacePool.shared.relativeDateString(for: item.timestamp) : ""
        let imageCount = (customTitle.isEmpty && queuePosition == nil && item.pasteboardType == .fileURL) ? item.normalizedFilePaths.count : 0
        let hasAppIcon = customTitle.isEmpty && !appIconLayer.isHidden
        let hasTimer = customTitle.isEmpty && queuePosition == nil && item.isTemporary
        let appName = customTitle.isEmpty ? (item.appName.isEmpty ? Self.unknownAppLabel : item.appName) : ""

        // Pure content-addressed Tier A key (NO item.uniqueId): all identical headers share ONE IOSurface.
        let cacheKey = "hh|\(Int(size.rounded()))@\(Int(scale.rounded()))|\(dark ? 1 : 0)|\(queuePosition ?? -1)|\(hasAppIcon ? 1 : 0)|\(hasTimer ? 1 : 0)|\(imageCount)|\(customTitle)|\(appName)|\(dateStr)"

        if cacheKey == lastHeaderCacheKey && headerTextSurfaceLayer.contents != nil {
            needsHeaderRender = false
            return
        }

        let pool = CardTextSurfacePool.shared
        if let sharedHit = pool.lookupSharedImmutable(cacheKey: cacheKey) {
            headerTextSurfaceLayer.contentsScale = scale
            headerTextSurfaceLayer.contents = sharedHit
            lastHeaderCacheKey = cacheKey
            needsHeaderRender = false
            return
        }

        if allowDeferred {
            if lastHeaderCacheKey != cacheKey {
                headerTextSurfaceLayer.contents = nil
                lastHeaderCacheKey = ""
            }
            needsHeaderRender = true
            pool.enqueueDeferredRender(self)
            return
        }

        let (primaryColor, secondaryColor, _) = resolvedLabelColors()
        let qPos = queuePosition
        let titleSz = titleFontSize
        let iconSz = headerAppIconSize

        let surface = pool.acquireOrRenderSharedImmutable(
            cacheKey: cacheKey,
            pointSize: CGSize(width: size, height: headerH),
            scale: scale,
            appearance: effectiveAppearance,
            opaqueBackground: dark ? Self.darkHeaderBgCG : Self.lightHeaderBgCG
        ) { _ in
            if !customTitle.isEmpty {
                let h = ceil(titleSz * 1.25)
                CardTextSurfacePool.drawSingleLine(
                    customTitle,
                    font: Self.cachedScaledFont(kind: 1, size: titleSz),
                    color: primaryColor,
                    in: CGRect(x: padH, y: floor((headerH - h) * 0.5), width: max(1, size - padH * 2), height: h),
                    alignment: .center
                )
                return
            }

            var leftX = padH
            if hasAppIcon {
                leftX += iconSz + Const.space8
            }

            var rightX = size - padH
            if let q = qPos {
                let qw: CGFloat = 28
                CardTextSurfacePool.drawSingleLine(
                    "#\(q + 1)",
                    font: Self.queueFont11Bold,
                    color: .systemOrange,
                    in: CGRect(x: rightX - qw, y: floor((headerH - 15) * 0.5), width: qw, height: 15),
                    alignment: .right
                )
                rightX -= qw + 4
            } else {
                var iconRight = rightX
                if hasTimer { iconRight -= 16 }
                iconRight -= 20
                if imageCount > 1 {
                    let countStr = String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(imageCount))
                    CardTextSurfacePool.drawSingleLine(
                        countStr,
                        font: Self.multiFont9Medium,
                        color: secondaryColor,
                        in: CGRect(x: rightX - 44, y: 23, width: 44, height: 13),
                        alignment: .right
                    )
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
            CardTextSurfacePool.drawSingleLine(
                appName,
                font: Self.appNameFont11Medium,
                color: primaryColor,
                in: CGRect(x: leftX, y: topY, width: textW, height: nameH + 1),
                alignment: .left
            )
            CardTextSurfacePool.drawSingleLine(
                dateStr,
                font: Self.dateFont10,
                color: secondaryColor,
                in: CGRect(x: leftX, y: topY + nameH + 1, width: textW, height: timeH + 1),
                alignment: .left
            )
        }

        headerTextSurfaceLayer.contentsScale = scale
        headerTextSurfaceLayer.contents = surface
        lastHeaderCacheKey = surface != nil ? cacheKey : ""
        needsHeaderRender = false
    }

    func renderContentTextSurface(for item: ClipboardItem, allowDeferred: Bool = true) {
        let size = cardSize
        let headerH = Const.cardHeaderSize
        let contentH = max(1, size - headerH)
        let scale = max(1, backingScale)
        let dark = isDarkAppearance
        let padH = Const.space12
        let pool = CardTextSurfacePool.shared

        // No content text surface when fallback SwiftUI host or Figma logo-only card is active.
        if fallbackHostingView != nil || (item.isUnsupported && item.isFigmaClipboard) {
            if contentTextSurfaceLayer.contents != nil || !contentTextSurfaceLayer.isHidden {
                pool.unbind(ownerID: contentTextOwnerID)
                contentTextSurfaceLayer.contents = nil
                contentTextSurfaceLayer.isHidden = true
                lastContentCacheKey = ""
            }
            needsContentRender = false
            return
        }

        contentTextSurfaceLayer.isHidden = false
        let (primaryColor, secondaryColor, _) = resolvedLabelColors()

        // Tier A shared immutable minimal strip for image cards (~244 x 15 pt = 58 KB shared across all identical cards!).
        if item.itemType == .image && !item.isMissingFile && !item.isUnsupported {
            contentTextSurfaceLayer.isOpaque = false
            let stripW = max(1, size - Const.space8 * 2)
            let stripH: CGFloat = 15
            let metaText = formattedImageMetaText()
            let cacheKey = "him|\(Int(stripW.rounded()))@\(Int(scale.rounded()))|\(dark ? 1 : 0)|\(metaText)"
            if cacheKey == lastContentCacheKey && contentTextSurfaceLayer.contents != nil {
                needsContentRender = false
                return
            }
            if let sharedHit = pool.lookupSharedImmutable(cacheKey: cacheKey) {
                pool.unbind(ownerID: contentTextOwnerID)
                contentTextSurfaceLayer.contentsScale = scale
                contentTextSurfaceLayer.contents = sharedHit
                lastContentCacheKey = cacheKey
                needsContentRender = false
                return
            }
            if allowDeferred {
                if lastContentCacheKey != cacheKey {
                    contentTextSurfaceLayer.contents = nil
                    lastContentCacheKey = ""
                }
                needsContentRender = true
                pool.enqueueDeferredRender(self)
                return
            }
            pool.unbind(ownerID: contentTextOwnerID)
            let surface = pool.acquireOrRenderSharedImmutable(
                cacheKey: cacheKey,
                pointSize: CGSize(width: stripW, height: stripH),
                scale: scale,
                appearance: effectiveAppearance
            ) { _ in
                CardTextSurfacePool.drawSingleLine(
                    metaText,
                    font: Self.dateFont10,
                    color: secondaryColor,
                    in: CGRect(x: 0, y: 1, width: stripW, height: 13),
                    alignment: .center
                )
            }
            contentTextSurfaceLayer.contentsScale = scale
            contentTextSurfaceLayer.contents = surface
            lastContentCacheKey = surface != nil ? cacheKey : ""
            needsContentRender = false
            return
        }

        // Tier B mutable size-class ring for unique full body text cards.
        let useOpaqueBody = !(item.itemType == .image || item.isFileURLImage)
        contentTextSurfaceLayer.isOpaque = useOpaqueBody
        let bodyBgCG: CGColor? = useOpaqueBody ? (dark ? Self.darkContentBgCG : Self.lightContentBgCG) : nil
        let activeSmart = smartItemID == item.uniqueId ? smartState : SmartContentState()
        let hasMD = markdownItemID == item.uniqueId && markdownAttributed != nil
        let calcStr = (!activeSmart.isMarkdown ? activeSmart.calculationResult?.formattedResult : nil) ?? ""
        let cacheKey = "hb|\(item.uniqueId)|\(Int(size.rounded()))x\(Int(contentH.rounded()))@\(Int(scale.rounded()))|\(dark ? 1 : 0)|\(useOpaqueBody ? 1 : 0)|\(item.isMissingFile ? 1 : 0)|\(item.isUnsupported ? 1 : 0)|\(hasMD ? 1 : 0)|\(calcStr)"
        if cacheKey == lastContentCacheKey && contentTextSurfaceLayer.contents != nil {
            needsContentRender = false
            return
        }

        let bodySize = CGSize(width: size, height: contentH)
        if let warm = pool.lookupWarmMutable(cacheKey: cacheKey, ownerID: contentTextOwnerID, pointSize: bodySize, scale: scale) {
            contentTextSurfaceLayer.contentsScale = scale
            contentTextSurfaceLayer.contents = warm.surface
            lastContentCacheKey = cacheKey
            needsContentRender = false
            return
        }

        if allowDeferred {
            if lastContentCacheKey != cacheKey {
                contentTextSurfaceLayer.contents = nil
                lastContentCacheKey = ""
            }
            needsContentRender = true
            pool.enqueueDeferredRender(self)
            return
        }

        let fontInc = contentFontIncrease
        let codeMax = codePrefixLength
        let textMax = textPrefixLength
        let mdAttr = hasMD ? markdownAttributed : nil
        let showFooterIcon = !footerIconLayer.isHidden

        let lease = pool.acquireOrRender(
            cacheKey: cacheKey,
            ownerID: contentTextOwnerID,
            pointSize: bodySize,
            scale: scale,
            appearance: effectiveAppearance,
            opaqueBackground: bodyBgCG
        ) { ctx in
            if item.isMissingFile {
                let iconSz: CGFloat = 26
                let textH: CGFloat = 32
                let topY = floor((contentH - (iconSz + Const.space8 + textH)) * 0.5)
                let msg = (item.itemType == .image || item.isFileURLImage) ? Self.missingImageLabel : Self.missingFileLabel
                CardTextSurfacePool.drawWrappedPlain(
                    msg,
                    font: Self.missingFont11Semibold,
                    color: secondaryColor,
                    in: CGRect(x: padH, y: topY + iconSz + Const.space8, width: max(1, size - padH * 2), height: textH),
                    alignment: .center
                )
                return
            }

            if item.isUnsupported {
                CardTextSurfacePool.drawWrappedPlain(
                    Self.unsupportedLabel,
                    font: Self.unsupportedFont12Medium,
                    color: secondaryColor,
                    in: CGRect(x: padH, y: floor((contentH - 48) * 0.5), width: max(1, size - padH * 2), height: 48),
                    alignment: .center
                )
                return
            }

            switch item.itemType {
            case .color:
                let swatchSz: CGFloat = 80
                let hexFontSz = 14 + fontInc
                let hexH = ceil(hexFontSz * 1.25)
                let totalH = swatchSz + Const.space12 + hexH
                let topY = floor((contentH - totalH) * 0.5)
                CardTextSurfacePool.drawSingleLine(
                    item.searchText,
                    font: Self.cachedScaledFont(kind: 3, size: hexFontSz),
                    color: primaryColor,
                    in: CGRect(x: padH, y: topY + swatchSz + Const.space12, width: max(1, size - padH * 2), height: hexH),
                    alignment: .center
                )

            case .file where !item.isMarkdownFile:
                if let paths = item.filePaths {
                    let rowH: CGFloat = 24
                    let rowFontSize = 11 + fontInc
                    let rowFont = Self.cachedScaledFont(kind: 0, size: rowFontSize)
                    let textH = ceil(rowFontSize * 1.25)
                    var y = Const.space12
                    for path in paths.prefix(3) {
                        let name = URL(fileURLWithPath: path).lastPathComponent
                        CardTextSurfacePool.drawSingleLine(
                            name,
                            font: rowFont,
                            color: primaryColor,
                            in: CGRect(
                                x: padH + rowH + Const.space8,
                                y: y + floor((rowH - textH) * 0.5),
                                width: max(1, size - padH * 2 - rowH - Const.space8),
                                height: textH
                            ),
                            alignment: .left
                        )
                        y += rowH + Const.space8
                    }
                    if paths.count > 3 {
                        CardTextSurfacePool.drawSingleLine(
                            "还有 \(paths.count - 3) 个文件",
                            font: Self.dateFont10,
                            color: secondaryColor,
                            in: CGRect(x: padH, y: contentH - Const.space12 - 14, width: max(1, size - padH * 2), height: 14),
                            alignment: .center
                        )
                    }
                }

            case .url:
                CardTextSurfacePool.drawWrappedPlain(
                    item.searchText,
                    font: Self.cachedScaledFont(kind: 0, size: 11 + fontInc),
                    color: NSColor.systemBlue,
                    in: CGRect(x: padH, y: Const.space12 + 26 + Const.space8, width: max(1, size - padH * 2), height: max(1, contentH - Const.space12 * 2 - 34))
                )

            default:
                let footerH: CGFloat = 13
                let footerY = contentH - Const.space12 - footerH
                let textW = max(1, size - padH * 2)

                if calcStr.isEmpty {
                    let maxTextH = max(16, footerY - Const.space12 - Const.space4)
                    let textRect = CGRect(x: padH, y: Const.space12, width: textW, height: maxTextH)
                    if item.itemType == .code {
                        CardTextSurfacePool.drawWrappedPlain(
                            String(item.listText.prefix(codeMax)),
                            font: Self.cachedScaledFont(kind: 2, size: 10 + fontInc),
                            color: primaryColor,
                            in: textRect
                        )
                    } else if item.isMarkdownFile {
                        if let mdAttr {
                            CardTextSurfacePool.drawWrapped(
                                Self.crispCardAttributed(mdAttr, primaryColor: primaryColor, secondaryColor: secondaryColor),
                                in: textRect
                            )
                        } else {
                            let fallback = item.firstMarkdownPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? item.displayDescription()
                            CardTextSurfacePool.drawWrappedPlain(fallback, font: Self.fallbackBodyFont12, color: primaryColor, in: textRect)
                        }
                    } else if activeSmart.isMarkdown, let mdAttr {
                        CardTextSurfacePool.drawWrapped(
                            Self.crispCardAttributed(mdAttr, primaryColor: primaryColor, secondaryColor: secondaryColor),
                            in: textRect
                        )
                    } else {
                        CardTextSurfacePool.drawWrappedPlain(
                            String(item.listText.prefix(textMax)),
                            font: Self.cachedScaledFont(kind: 0, size: 12 + fontInc),
                            color: primaryColor,
                            in: textRect
                        )
                    }
                } else {
                    let bodyAttr: NSAttributedString
                    if item.itemType == .code {
                        bodyAttr = NSAttributedString(
                            string: String(item.listText.prefix(codeMax)),
                            attributes: [.font: Self.cachedScaledFont(kind: 2, size: 10 + fontInc), .foregroundColor: primaryColor]
                        )
                    } else {
                        bodyAttr = NSAttributedString(
                            string: String(item.listText.prefix(textMax)),
                            attributes: [.font: Self.cachedScaledFont(kind: 0, size: 12 + fontInc), .foregroundColor: primaryColor]
                        )
                    }
                    let pillH: CGFloat = 20
                    let maxTextH = max(16, footerY - Const.space12 - pillH - Const.space8)
                    let measured = bodyAttr.boundingRect(
                        with: CGSize(width: textW, height: maxTextH),
                        options: [.usesLineFragmentOrigin, .usesFontLeading]
                    )
                    let usedH = min(maxTextH, ceil(measured.height))
                    CardTextSurfacePool.drawWrapped(bodyAttr, in: CGRect(x: padH, y: Const.space12, width: textW, height: usedH))

                    let pillText = NSMutableAttributedString(
                        string: "= ",
                        attributes: [.font: Self.calcBoldFont11, .foregroundColor: NSColor.systemCyan]
                    )
                    pillText.append(NSAttributedString(
                        string: calcStr,
                        attributes: [.font: Self.calcSemiboldFont11, .foregroundColor: NSColor.systemCyan]
                    ))
                    let pillW = min(textW, ceil(pillText.size().width) + 12)
                    let pillRect = CGRect(x: padH, y: Const.space12 + usedH + Const.space4, width: pillW, height: pillH)
                    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
                    ctx.saveGState()
                    ctx.setFillColor(NSColor.systemCyan.withAlphaComponent(0.15).cgColor)
                    ctx.addPath(pillPath)
                    ctx.fillPath()
                    ctx.restoreGState()
                    CardTextSurfacePool.drawSingleLineAttributed(
                        pillText,
                        in: CGRect(x: pillRect.minX + 6, y: pillRect.minY + 3, width: max(1, pillW - 12), height: pillH - 6),
                        alignment: .center
                    )
                }

                let footerX = showFooterIcon ? (padH + 18) : padH
                let footerW = max(1, showFooterIcon ? (textW - 18) : textW)
                CardTextSurfacePool.drawSingleLine(
                    item.displayDescription(),
                    font: Self.dateFont10,
                    color: secondaryColor,
                    in: CGRect(x: footerX, y: footerY, width: footerW, height: footerH + 1),
                    alignment: .left
                )
            }
        }

        contentTextSurfaceLayer.contentsScale = scale
        contentTextSurfaceLayer.contents = lease?.surface
        lastContentCacheKey = lease != nil ? cacheKey : ""
        needsContentRender = false
    }

    func renderBadgeSurface(cardBox: CGRect, allowDeferred: Bool = true) {
        let dark = isDarkAppearance
        let scale = max(1, backingScale)
        let pool = CardTextSurfacePool.shared

        if let sel = selectionNumber {
            let textStr = "\(sel)"
            let innerW = max(20, CGFloat(textStr.count) * 7 + 10)
            let innerH: CGFloat = 20
            let ringW = innerW + 3
            let ringH = innerH + 3
            badgeSurfaceLayer.isHidden = false
            badgeSurfaceLayer.frame = CGRect(x: cardBox.maxX - 10 - ringW, y: cardBox.maxY - 8 - ringH, width: ringW, height: ringH)

            let cacheKey = "hsel|\(sel)|\(dark ? 1 : 0)@\(Int(scale.rounded()))"
            if cacheKey == lastBadgeCacheKey && badgeSurfaceLayer.contents != nil {
                needsBadgeRender = false
                return
            }
            if let sharedHit = pool.lookupSharedImmutable(cacheKey: cacheKey) {
                badgeSurfaceLayer.contentsScale = scale
                badgeSurfaceLayer.contents = sharedHit
                lastBadgeCacheKey = cacheKey
                needsBadgeRender = false
                return
            }
            if allowDeferred {
                if lastBadgeCacheKey != cacheKey {
                    badgeSurfaceLayer.contents = nil
                    lastBadgeCacheKey = ""
                }
                needsBadgeRender = true
                pool.enqueueDeferredRender(self)
                return
            }
            let surface = pool.acquireOrRenderSharedImmutable(
                cacheKey: cacheKey,
                pointSize: CGSize(width: ringW, height: ringH),
                scale: scale,
                appearance: effectiveAppearance
            ) { ctx in
                ctx.saveGState()
                ctx.setFillColor(dark ? Self.selRingDarkCG : Self.selRingLightCG)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: ringW, height: ringH), cornerWidth: ringH * 0.5, cornerHeight: ringH * 0.5, transform: nil))
                ctx.fillPath()
                ctx.setFillColor(dark ? Self.selFillDarkCG : Self.selFillLightCG)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 1.5, y: 1.5, width: innerW, height: innerH), cornerWidth: innerH * 0.5, cornerHeight: innerH * 0.5, transform: nil))
                ctx.fillPath()
                ctx.restoreGState()

                CardTextSurfacePool.drawSingleLine(
                    textStr,
                    font: Self.selBadgeFont11Semibold,
                    color: dark ? Self.selFgDarkColor : NSColor.white,
                    in: CGRect(x: 1.5, y: 4.5, width: innerW, height: 14),
                    alignment: .center
                )
            }
            badgeSurfaceLayer.contentsScale = scale
            badgeSurfaceLayer.contents = surface
            lastBadgeCacheKey = surface != nil ? cacheKey : ""
            needsBadgeRender = false
            return
        }

        if let qp = quickPasteNumber {
            let textStr = "\(qp)"
            let w: CGFloat = 3 + 13 + 1.5 + CGFloat(textStr.count) * 7.5 + 3
            let h: CGFloat = 18
            badgeSurfaceLayer.isHidden = false
            badgeSurfaceLayer.frame = CGRect(x: cardBox.maxX - 4 - w, y: cardBox.maxY - 7 - h, width: w, height: h)

            let cacheKey = "hqp|\(qp)|\(dark ? 1 : 0)@\(Int(scale.rounded()))"
            if cacheKey == lastBadgeCacheKey && badgeSurfaceLayer.contents != nil {
                needsBadgeRender = false
                return
            }
            if let sharedHit = pool.lookupSharedImmutable(cacheKey: cacheKey) {
                badgeSurfaceLayer.contentsScale = scale
                badgeSurfaceLayer.contents = sharedHit
                lastBadgeCacheKey = cacheKey
                needsBadgeRender = false
                return
            }
            if allowDeferred {
                if lastBadgeCacheKey != cacheKey {
                    badgeSurfaceLayer.contents = nil
                    lastBadgeCacheKey = ""
                }
                needsBadgeRender = true
                pool.enqueueDeferredRender(self)
                return
            }
            let surface = pool.acquireOrRenderSharedImmutable(
                cacheKey: cacheKey,
                pointSize: CGSize(width: w, height: h),
                scale: scale,
                appearance: effectiveAppearance
            ) { ctx in
                let fg = dark ? Self.qpFgDarkColor : Self.qpFgLightColor

                ctx.saveGState()
                ctx.setFillColor(dark ? Self.qpBgDarkCG : Self.qpBgLightCG)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
                ctx.fillPath()
                ctx.restoreGState()

                if let symCG = Self.cachedSymbolCGImage(name: "list.number", pointSize: 11, color: fg, colorKey: dark ? 41 : 40) {
                    let symW = CGFloat(symCG.width) / 2.0
                    let symH = CGFloat(symCG.height) / 2.0
                    let drawRect = CGRect(
                        x: 3 + (13 - symW) * 0.5,
                        y: 2 + (14 - symH) * 0.5,
                        width: symW,
                        height: symH
                    )
                    ctx.saveGState()
                    ctx.translateBy(x: 0, y: drawRect.minY + drawRect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(symCG, in: drawRect)
                    ctx.restoreGState()
                }

                CardTextSurfacePool.drawSingleLine(
                    textStr,
                    font: Self.qpBadgeFont12,
                    color: fg,
                    in: CGRect(x: 17.5, y: 1.5, width: max(1, w - 20.5), height: 15),
                    alignment: .left
                )
            }
            badgeSurfaceLayer.contentsScale = scale
            badgeSurfaceLayer.contents = surface
            lastBadgeCacheKey = surface != nil ? cacheKey : ""
            needsBadgeRender = false
            return
        }

        if !badgeSurfaceLayer.isHidden || badgeSurfaceLayer.contents != nil {
            pool.unbind(ownerID: badgeSurfaceOwnerID)
            badgeSurfaceLayer.contents = nil
            badgeSurfaceLayer.isHidden = true
            lastBadgeCacheKey = ""
        }
        needsBadgeRender = false
    }
}
