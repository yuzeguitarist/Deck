// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

extension HorizontalHistoryCardView {
    // MARK: - Pooled CPU Text Surface Renderers

    func renderHeaderTextSurface(for item: ClipboardItem) {
        let size = cardSize
        let headerH = Const.cardHeaderSize
        let scale = max(1, backingScale)
        let dark = isDarkAppearance
        let padH = Const.space12
        let dateStr = item.displayTitle == nil ? CardTextSurfacePool.shared.relativeDateString(for: item.timestamp) : ""
        let imageCount = (item.displayTitle == nil && queuePosition == nil && item.pasteboardType == .fileURL) ? item.normalizedFilePaths.count : 0
        let hasAppIcon = item.displayTitle == nil && !appIconLayer.isHidden
        let hasTimer = item.displayTitle == nil && queuePosition == nil && item.isTemporary
        let customTitle = item.displayTitle ?? ""
        let cacheKey = "hh|\(item.uniqueId)|\(Int(size.rounded()))@\(Int(scale.rounded()))|\(dark ? 1 : 0)|\(queuePosition ?? -1)|\(dateStr)|\(customTitle)|\(imageCount)|\(hasAppIcon ? 1 : 0)|\(hasTimer ? 1 : 0)"

        if cacheKey == lastHeaderCacheKey && headerTextSurfaceLayer.contents != nil {
            return
        }

        let (primaryColor, secondaryColor, _) = resolvedLabelColors()
        let qPos = queuePosition
        let titleSz = titleFontSize
        let iconSz = headerAppIconSize
        let appName = item.appName.isEmpty ? NSLocalizedString("未知", comment: "Unknown source app") : item.appName

        let lease = CardTextSurfacePool.shared.acquireOrRender(
            cacheKey: cacheKey,
            ownerID: headerTextOwnerID,
            pointSize: CGSize(width: size, height: headerH),
            scale: scale,
            appearance: effectiveAppearance
        ) { _ in
            if !customTitle.isEmpty {
                let h = ceil(titleSz * 1.25)
                CardTextSurfacePool.drawSingleLine(
                    customTitle,
                    font: .systemFont(ofSize: titleSz, weight: .semibold),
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
                    font: .monospacedDigitSystemFont(ofSize: 11, weight: .bold),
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
                        font: .systemFont(ofSize: 9, weight: .medium),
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
                font: .systemFont(ofSize: 11, weight: .medium),
                color: primaryColor,
                in: CGRect(x: leftX, y: topY, width: textW, height: nameH + 1),
                alignment: .left
            )
            CardTextSurfacePool.drawSingleLine(
                dateStr,
                font: .systemFont(ofSize: 10, weight: .regular),
                color: secondaryColor,
                in: CGRect(x: leftX, y: topY + nameH + 1, width: textW, height: timeH + 1),
                alignment: .left
            )
        }

        headerTextSurfaceLayer.contentsScale = scale
        headerTextSurfaceLayer.contents = lease?.surface
        lastHeaderCacheKey = lease != nil ? cacheKey : ""
    }

    func renderContentTextSurface(for item: ClipboardItem) {
        let size = cardSize
        let headerH = Const.cardHeaderSize
        let contentH = max(1, size - headerH)
        let scale = max(1, backingScale)
        let dark = isDarkAppearance
        let padH = Const.space12

        // No content text surface when fallback SwiftUI host or Figma logo-only card is active.
        if fallbackHostingView != nil || (item.isUnsupported && item.isFigmaClipboard) {
            if contentTextSurfaceLayer.contents != nil || !contentTextSurfaceLayer.isHidden {
                CardTextSurfacePool.shared.unbind(ownerID: contentTextOwnerID)
                contentTextSurfaceLayer.contents = nil
                contentTextSurfaceLayer.isHidden = true
                lastContentCacheKey = ""
            }
            return
        }

        contentTextSurfaceLayer.isHidden = false
        let (primaryColor, secondaryColor, _) = resolvedLabelColors()

        // Fast minimal strip for image cards (~244 x 15 pt = 58 KB only!)
        if item.itemType == .image && !item.isMissingFile && !item.isUnsupported {
            let stripW = max(1, size - Const.space8 * 2)
            let stripH: CGFloat = 15
            let metaText = formattedImageMetaText()
            let cacheKey = "him|\(item.uniqueId)|\(Int(stripW.rounded()))@\(Int(scale.rounded()))|\(dark ? 1 : 0)|\(metaText)"
            if cacheKey == lastContentCacheKey && contentTextSurfaceLayer.contents != nil {
                return
            }
            let lease = CardTextSurfacePool.shared.acquireOrRender(
                cacheKey: cacheKey,
                ownerID: contentTextOwnerID,
                pointSize: CGSize(width: stripW, height: stripH),
                scale: scale,
                appearance: effectiveAppearance
            ) { _ in
                CardTextSurfacePool.drawSingleLine(
                    metaText,
                    font: .systemFont(ofSize: 10, weight: .regular),
                    color: secondaryColor,
                    in: CGRect(x: 0, y: 1, width: stripW, height: 13),
                    alignment: .center
                )
            }
            contentTextSurfaceLayer.contentsScale = scale
            contentTextSurfaceLayer.contents = lease?.surface
            lastContentCacheKey = lease != nil ? cacheKey : ""
            return
        }

        // Full body text surface for non-image cards.
        let activeSmart = smartItemID == item.uniqueId ? smartState : SmartContentState()
        let hasMD = markdownItemID == item.uniqueId && markdownAttributed != nil
        let calcStr = (!activeSmart.isMarkdown ? activeSmart.calculationResult?.formattedResult : nil) ?? ""
        let cacheKey = "hb|\(item.uniqueId)|\(Int(size.rounded()))x\(Int(contentH.rounded()))@\(Int(scale.rounded()))|\(dark ? 1 : 0)|\(item.isMissingFile ? 1 : 0)|\(item.isUnsupported ? 1 : 0)|\(hasMD ? 1 : 0)|\(calcStr)"
        if cacheKey == lastContentCacheKey && contentTextSurfaceLayer.contents != nil {
            return
        }

        let fontInc = contentFontIncrease
        let codeMax = codePrefixLength
        let textMax = textPrefixLength
        let mdAttr = hasMD ? markdownAttributed : nil
        let showFooterIcon = !footerIconLayer.isHidden

        let lease = CardTextSurfacePool.shared.acquireOrRender(
            cacheKey: cacheKey,
            ownerID: contentTextOwnerID,
            pointSize: CGSize(width: size, height: contentH),
            scale: scale,
            appearance: effectiveAppearance
        ) { ctx in
            if item.isMissingFile {
                let iconSz: CGFloat = 26
                let textH: CGFloat = 32
                let topY = floor((contentH - (iconSz + Const.space8 + textH)) * 0.5)
                let msg = (item.itemType == .image || item.isFileURLImage)
                    ? String(localized: "图片已被移动或删除", comment: "Missing image file message")
                    : String(localized: "文件已被移动或删除", comment: "Missing file message")
                let attr = NSAttributedString(
                    string: msg,
                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: secondaryColor]
                )
                CardTextSurfacePool.drawWrapped(
                    attr,
                    in: CGRect(x: padH, y: topY + iconSz + Const.space8, width: max(1, size - padH * 2), height: textH),
                    alignment: .center
                )
                return
            }

            if item.isUnsupported {
                let msg = NSLocalizedString("Deck 无法解析本剪贴板内容", comment: "Clipboard: unsupported content")
                let attr = NSAttributedString(
                    string: msg,
                    attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: secondaryColor]
                )
                CardTextSurfacePool.drawWrapped(
                    attr,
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
                    font: .monospacedSystemFont(ofSize: hexFontSz, weight: .medium),
                    color: primaryColor,
                    in: CGRect(x: padH, y: topY + swatchSz + Const.space12, width: max(1, size - padH * 2), height: hexH),
                    alignment: .center
                )

            case .file where !item.isMarkdownFile:
                if let paths = item.filePaths {
                    let rowH: CGFloat = 24
                    let rowFontSize = 11 + fontInc
                    let rowFont = NSFont.systemFont(ofSize: rowFontSize, weight: .regular)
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
                            font: .systemFont(ofSize: 10, weight: .regular),
                            color: secondaryColor,
                            in: CGRect(x: padH, y: contentH - Const.space12 - 14, width: max(1, size - padH * 2), height: 14),
                            alignment: .center
                        )
                    }
                }

            case .url:
                let attr = NSAttributedString(
                    string: item.searchText,
                    attributes: [.font: NSFont.systemFont(ofSize: 11 + fontInc), .foregroundColor: NSColor.systemBlue]
                )
                CardTextSurfacePool.drawWrapped(
                    attr,
                    in: CGRect(x: padH, y: Const.space12 + 26 + Const.space8, width: max(1, size - padH * 2), height: max(1, contentH - Const.space12 * 2 - 34))
                )

            default:
                let footerH: CGFloat = 13
                let footerY = contentH - Const.space12 - footerH
                let textW = max(1, size - padH * 2)

                let bodyAttr: NSAttributedString
                if item.itemType == .code {
                    let font = NSFont.monospacedSystemFont(ofSize: 10 + fontInc, weight: .regular)
                    bodyAttr = NSAttributedString(
                        string: String(item.listText.prefix(codeMax)),
                        attributes: [.font: font, .foregroundColor: primaryColor]
                    )
                } else if item.isMarkdownFile {
                    if let mdAttr {
                        bodyAttr = mdAttr
                    } else {
                        let fallback = item.firstMarkdownPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? item.displayDescription()
                        bodyAttr = NSAttributedString(
                            string: fallback,
                            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: primaryColor]
                        )
                    }
                } else if activeSmart.isMarkdown, let mdAttr {
                    bodyAttr = mdAttr
                } else {
                    let font = NSFont.systemFont(ofSize: 12 + fontInc, weight: .regular)
                    bodyAttr = NSAttributedString(
                        string: String(item.listText.prefix(textMax)),
                        attributes: [.font: font, .foregroundColor: primaryColor]
                    )
                }

                if !calcStr.isEmpty {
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
                        attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.systemCyan]
                    )
                    pillText.append(NSAttributedString(
                        string: calcStr,
                        attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.systemCyan]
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
                } else {
                    let maxTextH = max(16, footerY - Const.space12 - Const.space4)
                    CardTextSurfacePool.drawWrapped(bodyAttr, in: CGRect(x: padH, y: Const.space12, width: textW, height: maxTextH))
                }

                let footerX = showFooterIcon ? (padH + 18) : padH
                let footerW = max(1, showFooterIcon ? (textW - 18) : textW)
                CardTextSurfacePool.drawSingleLine(
                    item.displayDescription(),
                    font: .systemFont(ofSize: 10, weight: .regular),
                    color: secondaryColor,
                    in: CGRect(x: footerX, y: footerY, width: footerW, height: footerH + 1),
                    alignment: .left
                )
            }
        }

        contentTextSurfaceLayer.contentsScale = scale
        contentTextSurfaceLayer.contents = lease?.surface
        lastContentCacheKey = lease != nil ? cacheKey : ""
    }

    func renderBadgeSurface(cardBox: CGRect) {
        let dark = isDarkAppearance
        let scale = max(1, backingScale)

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
                return
            }
            let lease = CardTextSurfacePool.shared.acquireOrRender(
                cacheKey: cacheKey,
                ownerID: badgeSurfaceOwnerID,
                pointSize: CGSize(width: ringW, height: ringH),
                scale: scale,
                appearance: effectiveAppearance
            ) { ctx in
                let ringBg = dark ? NSColor(red: 0.215, green: 0.215, blue: 0.23, alpha: 1.0) : NSColor.white
                let fillBg = dark ? NSColor(white: 0.92, alpha: 1.0) : NSColor(white: 0.12, alpha: 1.0)
                let fg = dark ? NSColor(red: 0.11, green: 0.11, blue: 0.118, alpha: 1.0) : NSColor.white

                ctx.saveGState()
                ctx.setFillColor(ringBg.cgColor)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: ringW, height: ringH), cornerWidth: ringH * 0.5, cornerHeight: ringH * 0.5, transform: nil))
                ctx.fillPath()
                ctx.setFillColor(fillBg.cgColor)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 1.5, y: 1.5, width: innerW, height: innerH), cornerWidth: innerH * 0.5, cornerHeight: innerH * 0.5, transform: nil))
                ctx.fillPath()
                ctx.restoreGState()

                CardTextSurfacePool.drawSingleLine(
                    textStr,
                    font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                    color: fg,
                    in: CGRect(x: 1.5, y: 4.5, width: innerW, height: 14),
                    alignment: .center
                )
            }
            badgeSurfaceLayer.contentsScale = scale
            badgeSurfaceLayer.contents = lease?.surface
            lastBadgeCacheKey = lease != nil ? cacheKey : ""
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
                return
            }
            let lease = CardTextSurfacePool.shared.acquireOrRender(
                cacheKey: cacheKey,
                ownerID: badgeSurfaceOwnerID,
                pointSize: CGSize(width: w, height: h),
                scale: scale,
                appearance: effectiveAppearance
            ) { ctx in
                let bg = dark ? NSColor.black.withAlphaComponent(0.88) : NSColor.white.withAlphaComponent(0.96)
                let fg = dark ? NSColor.white.withAlphaComponent(0.72) : NSColor.black.withAlphaComponent(0.42)

                ctx.saveGState()
                ctx.setFillColor(bg.cgColor)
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
                    font: .systemFont(ofSize: 12, weight: .regular),
                    color: fg,
                    in: CGRect(x: 17.5, y: 1.5, width: max(1, w - 20.5), height: 15),
                    alignment: .left
                )
            }
            badgeSurfaceLayer.contentsScale = scale
            badgeSurfaceLayer.contents = lease?.surface
            lastBadgeCacheKey = lease != nil ? cacheKey : ""
            return
        }

        if !badgeSurfaceLayer.isHidden || badgeSurfaceLayer.contents != nil {
            CardTextSurfacePool.shared.unbind(ownerID: badgeSurfaceOwnerID)
            badgeSurfaceLayer.contents = nil
            badgeSurfaceLayer.isHidden = true
            lastBadgeCacheKey = ""
        }
    }
}
