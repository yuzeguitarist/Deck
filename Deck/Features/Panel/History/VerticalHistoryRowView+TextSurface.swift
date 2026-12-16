// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

extension VerticalHistoryRowView {
    // MARK: - Tight-Cropped Pooled Text Surface Rendering

    /// Tight-crops the vertical text surface to the exact drawn band (`37 pt` normal vs `72 pt` full row,
    /// cutting vertical `IOSurface` RAM & `__bzero` bandwidth by ~48%).
    func textSurfaceVerticalBand(rowHeight h: CGFloat, hasMulti: Bool) -> (topY: CGFloat, height: CGFloat) {
        if isCompact {
            let bandH = min(h, 20)
            return (floor((h - bandH) * 0.5), bandH)
        }
        if hasMulti || currentSelectionNumber != nil {
            let topY: CGFloat = min(12, max(0, h - 48))
            return (topY, min(h - topY, 48))
        }
        let topY: CGFloat = max(0, min(18, floor((h - 37) * 0.5)))
        return (topY, min(h - topY, 37))
    }

    var hasMarks: Bool {
        currentQueuePosition != nil || currentQuickPasteNumber != nil || (currentItem?.isTemporary ?? false)
    }

    func refreshTextLayers(for item: ClipboardItem) {
        renderOrScheduleTextSurface(for: item, allowDeferred: CardTextSurfacePool.shared.isActivelyScrolling)
    }

    func flushDeferredTextSurfaces() {
        guard needsTextSurfaceRender, !isHidden, superview != nil, window != nil, let item = currentItem else { return }
        needsTextSurfaceRender = false
        renderOrScheduleTextSurface(for: item, allowDeferred: false)
    }

    func renderOrScheduleTextSurface(for item: ClipboardItem, allowDeferred: Bool) {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 1 else { return }

        let hPad: CGFloat = isCompact ? Const.space8 : Const.space12
        let iconSize: CGFloat = isCompact ? Const.verticalCompactRowIconSize : Const.verticalRowIconSize
        let trailingWidth: CGFloat = isCompact ? 56 : Const.verticalRowTrailingWidth
        let trailingX = max(hPad + iconSize + Const.space8, w - hPad - trailingWidth)
        let textX = hPad + iconSize + Const.space8
        let textWidth = max(20, trailingX - textX - Const.space8)
        let surfaceW = max(1, w - hPad - textX)
        let trailingLocalX = trailingX - textX

        let compact = isCompact
        let selNum = currentSelectionNumber
        let queuePos = currentQueuePosition
        let quickNum = currentQuickPasteNumber
        let showMarks = hasMarks
        let hasMulti = !compact && Self.hasMultipleImages(item)
        let multiCount = hasMulti ? item.normalizedFilePaths.count : 0
        let (surfaceTopY, surfaceH) = textSurfaceVerticalBand(rowHeight: h, hasMulti: hasMulti)
        let dark = isDarkAppearance
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let dateStr = CardTextSurfacePool.shared.relativeDateString(for: item.timestamp)
        let titleText = item.displayTitle ?? primaryText(for: item)
        let hasCustomTitle = item.displayTitle != nil
        let useSharedImmutable = item.itemType == .image

        let cacheKey: String
        if useSharedImmutable {
            // Content-addressed key (no item.uniqueId): all identical image rows share one Tier A IOSurface.
            cacheKey = "vi|\(compact ? 1 : 0)|\(dark ? 1 : 0)|\(Int(surfaceW.rounded()))x\(Int(surfaceH.rounded()))@\(Int(scale.rounded()))|\(selNum ?? -1)|\(queuePos ?? -1)|\(quickNum ?? -1)|\(item.isTemporary ? 1 : 0)|\(multiCount)|\(hasCustomTitle ? 1 : 0)|\(titleText)|\(item.appName)|\(dateStr)"
        } else {
            cacheKey = "v|\(item.uniqueId)|\(compact ? 1 : 0)|\(dark ? 1 : 0)|\(Int(surfaceW.rounded()))x\(Int(surfaceH.rounded()))@\(Int(scale.rounded()))|\(selNum ?? -1)|\(queuePos ?? -1)|\(quickNum ?? -1)|\(item.isTemporary ? 1 : 0)|\(dateStr)|\(item.displayTitle ?? "")"
        }

        if cacheKey == lastTextCacheKey && textSurfaceLayer.contents != nil {
            needsTextSurfaceRender = false
            return
        }

        let surfaceSize = CGSize(width: surfaceW, height: surfaceH)
        let pool = CardTextSurfacePool.shared

        // Fast zero-render warm lookup before deferring.
        if useSharedImmutable {
            if let sharedHit = pool.lookupSharedImmutable(cacheKey: cacheKey) {
                pool.unbind(ownerID: textSurfaceOwnerID)
                textSurfaceLayer.contentsScale = scale
                textSurfaceLayer.contents = sharedHit
                lastTextCacheKey = cacheKey
                needsTextSurfaceRender = false
                return
            }
        } else if let warm = pool.lookupWarmMutable(cacheKey: cacheKey, ownerID: textSurfaceOwnerID, pointSize: surfaceSize, scale: scale) {
            textSurfaceLayer.contentsScale = scale
            textSurfaceLayer.contents = warm.surface
            lastTextCacheKey = cacheKey
            needsTextSurfaceRender = false
            return
        }

        if allowDeferred {
            // Defer miss rasterization to pre-commit so scrolled-past rows never burn CoreText CPU.
            if lastTextCacheKey != cacheKey {
                textSurfaceLayer.contents = nil
                lastTextCacheKey = ""
            }
            needsTextSurfaceRender = true
            pool.enqueueDeferredRender(self)
            return
        }

        let drawBlock: (CGContext) -> Void = { ctx in
            let primaryColor = dark ? Self.primaryDarkColor : Self.primaryLightColor
            let secondaryColor = dark ? Self.secondaryDarkColor : Self.secondaryLightColor
            let titleFont = hasCustomTitle ? Self.titleFont13Semibold : Self.titleFont13Medium

            if compact {
                let titleH: CGFloat = 17
                CardTextSurfacePool.drawSingleLine(
                    titleText,
                    font: titleFont,
                    color: primaryColor,
                    in: CGRect(x: 0, y: ((h - titleH) * 0.5).rounded() - surfaceTopY, width: textWidth, height: titleH),
                    alignment: .left
                )

                if let number = selNum {
                    Self.drawSelectionBadge(
                        in: ctx,
                        number: number,
                        trailingX: trailingLocalX,
                        trailingWidth: trailingWidth,
                        centerY: h * 0.5 - surfaceTopY,
                        dark: dark
                    )
                } else if showMarks {
                    let mark = Self.makeCompactMarksString(queuePosition: queuePos, quickPasteNumber: quickNum, dark: dark)
                    CardTextSurfacePool.drawSingleLineAttributed(
                        mark,
                        in: CGRect(x: trailingLocalX, y: ((h - 15) * 0.5).rounded() - surfaceTopY, width: trailingWidth, height: 15),
                        alignment: .right
                    )
                } else {
                    CardTextSurfacePool.drawSingleLine(
                        dateStr,
                        font: Self.dateFont10,
                        color: secondaryColor,
                        in: CGRect(x: trailingLocalX, y: ((h - 14) * 0.5).rounded() - surfaceTopY, width: trailingWidth, height: 14),
                        alignment: .right
                    )
                }
            } else {
                let titleH: CGFloat = 17
                let subH: CGFloat = 15
                let stackH = titleH + 2 + subH
                let topY = ((h - stackH) * 0.5).rounded() - surfaceTopY
                CardTextSurfacePool.drawSingleLine(
                    titleText,
                    font: titleFont,
                    color: primaryColor,
                    in: CGRect(x: 0, y: topY, width: textWidth, height: titleH),
                    alignment: .left
                )

                // Fast path (98%+ rows): plain appName needs zero NSMutableAttributedString allocation.
                if queuePos == nil && quickNum == nil && !item.isTemporary {
                    if !item.appName.isEmpty {
                        CardTextSurfacePool.drawSingleLine(
                            item.appName,
                            font: Self.subtitleFont11,
                            color: secondaryColor,
                            in: CGRect(x: 0, y: topY + titleH + 2, width: textWidth, height: subH),
                            alignment: .left
                        )
                    }
                } else {
                    let sub = Self.makeSubtitleString(
                        for: item,
                        queuePosition: queuePos,
                        quickPasteNumber: quickNum,
                        secondaryColor: secondaryColor,
                        dark: dark
                    )
                    CardTextSurfacePool.drawSingleLineAttributed(
                        sub,
                        in: CGRect(x: 0, y: topY + titleH + 2, width: textWidth, height: subH),
                        alignment: .left
                    )
                }

                let dateY: CGFloat = (hasMulti ? 12 : 18) - surfaceTopY
                CardTextSurfacePool.drawSingleLine(
                    dateStr,
                    font: Self.dateFont10,
                    color: secondaryColor,
                    in: CGRect(x: trailingLocalX, y: dateY, width: trailingWidth, height: 14),
                    alignment: .right
                )

                if hasMulti {
                    let countStr = String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(multiCount))
                    CardTextSurfacePool.drawSingleLine(
                        countStr,
                        font: Self.countFont9Medium,
                        color: secondaryColor,
                        in: CGRect(x: trailingLocalX, y: dateY + 15, width: trailingWidth, height: 12),
                        alignment: .right
                    )
                }

                if let number = selNum {
                    Self.drawSelectionBadge(
                        in: ctx,
                        number: number,
                        trailingX: trailingLocalX,
                        trailingWidth: trailingWidth,
                        centerY: h - 22 - surfaceTopY,
                        dark: dark
                    )
                }
            }
        }

        let renderedSurface: IOSurfaceRef?
        if useSharedImmutable {
            pool.unbind(ownerID: textSurfaceOwnerID)
            renderedSurface = pool.acquireOrRenderSharedImmutable(
                cacheKey: cacheKey,
                pointSize: surfaceSize,
                scale: scale,
                appearance: effectiveAppearance,
                draw: drawBlock
            )
        } else {
            renderedSurface = pool.acquireOrRender(
                cacheKey: cacheKey,
                ownerID: textSurfaceOwnerID,
                pointSize: surfaceSize,
                scale: scale,
                appearance: effectiveAppearance,
                draw: drawBlock
            )?.surface
        }

        textSurfaceLayer.contentsScale = scale
        textSurfaceLayer.contents = renderedSurface
        lastTextCacheKey = renderedSurface != nil ? cacheKey : ""
        needsTextSurfaceRender = false
    }

    static func makeSubtitleString(
        for item: ClipboardItem,
        queuePosition: Int?,
        quickPasteNumber: Int?,
        secondaryColor: NSColor,
        dark: Bool
    ) -> NSAttributedString {
        let sub = NSMutableAttributedString()
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: Self.subtitleFont11,
            .foregroundColor: secondaryColor
        ]
        if !item.appName.isEmpty {
            sub.append(NSAttributedString(string: item.appName, attributes: baseAttrs))
        }
        if let q = queuePosition {
            if sub.length > 0 {
                sub.append(NSAttributedString(string: " • ", attributes: [.font: Self.subtitleDotFont9, .foregroundColor: secondaryColor]))
            }
            sub.append(NSAttributedString(
                string: "#\(q + 1)",
                attributes: [.font: Self.subtitleBoldFont11, .foregroundColor: NSColor.systemOrange]
            ))
        }
        if let qp = quickPasteNumber {
            if sub.length > 0 {
                sub.append(NSAttributedString(string: " • ", attributes: [.font: Self.subtitleDotFont9, .foregroundColor: secondaryColor]))
            }
            let qpColor = dark ? Self.quickPasteDarkColor : Self.quickPasteLightColor
            sub.append(NSAttributedString(
                string: "#\(qp)",
                attributes: [.font: Self.subtitleBoldFont11, .foregroundColor: qpColor]
            ))
        }
        if item.isTemporary {
            sub.append(NSAttributedString(
                string: " ⏱",
                attributes: [.font: Self.dateFont10, .foregroundColor: NSColor.systemOrange]
            ))
        }
        return sub
    }

    static func makeCompactMarksString(queuePosition: Int?, quickPasteNumber: Int?, dark: Bool) -> NSAttributedString {
        let mark = NSMutableAttributedString()
        if let q = queuePosition {
            mark.append(NSAttributedString(
                string: "#\(q + 1)",
                attributes: [.font: Self.subtitleBoldFont11, .foregroundColor: NSColor.systemOrange]
            ))
        }
        if let qp = quickPasteNumber {
            if mark.length > 0 { mark.append(NSAttributedString(string: " ")) }
            let qpColor = dark ? Self.quickPasteDarkColor : Self.quickPasteLightColor
            mark.append(NSAttributedString(
                string: "#\(qp)",
                attributes: [.font: Self.subtitleBoldFont11, .foregroundColor: qpColor]
            ))
        }
        return mark
    }

    static func drawSelectionBadge(
        in ctx: CGContext,
        number: Int,
        trailingX: CGFloat,
        trailingWidth: CGFloat,
        centerY: CGFloat,
        dark: Bool
    ) {
        let digits = number >= 10 ? 2 : 1
        let badgeW: CGFloat = digits > 1 ? 24 : 20
        let badgeH: CGFloat = 20
        let badgeRect = CGRect(
            x: trailingX + trailingWidth - badgeW,
            y: (centerY - badgeH * 0.5).rounded(),
            width: badgeW,
            height: badgeH
        )
        let pillPath = CGPath(roundedRect: badgeRect, cornerWidth: badgeH * 0.5, cornerHeight: badgeH * 0.5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(dark ? Self.whiteCG : Self.blackCG)
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.restoreGState()

        let fg = dark ? Self.badgeDarkTextColor : NSColor.white
        CardTextSurfacePool.drawSingleLine(
            "\(number)",
            font: Self.badgeFont11Semibold,
            color: fg,
            in: CGRect(x: badgeRect.minX, y: badgeRect.minY + 3, width: badgeW, height: 14),
            alignment: .center
        )
    }

    func primaryText(for item: ClipboardItem) -> String {
        switch item.itemType {
        case .image where isCompact && Self.hasMultipleImages(item):
            return String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(item.normalizedFilePaths.count))
        case .image:
            if loadedDimItemID == item.uniqueId, let dim = loadedDimText {
                return dim
            }
            if let size = item.cachedHistoryImageDimensions {
                return "\(Int(size.width)) × \(Int(size.height))"
            }
            return Self.imageFallbackLabel
        case .file:
            if let paths = item.filePaths, let first = paths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            return item.displayDescription()
        case .color:
            return item.colorValue?.hexString ?? item.searchText
        case .url:
            return item.searchText
        default:
            // A single vertical row (~200 pt wide at 13 pt) displays at most ~16 CJK or ~36 ASCII chars;
            // capping before CoreText avoids shaping 100+ hidden characters only to truncate them.
            let text = item.listText
            let limit = (text.utf8.first.map { $0 >= 0x80 } ?? false) ? 32 : 56
            let prefix = text.prefix(limit)
            if prefix.utf8.contains(0x0A) {
                return String(prefix).replacingOccurrences(of: "\n", with: " ")
            }
            return String(prefix)
        }
    }

    static func hasMultipleImages(_ item: ClipboardItem) -> Bool {
        item.itemType == .image && item.pasteboardType == .fileURL && item.normalizedFilePaths.count > 1
    }
}
