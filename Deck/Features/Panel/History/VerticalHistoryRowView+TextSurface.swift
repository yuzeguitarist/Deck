// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        if hasMulti {
            let topY: CGFloat = min(12, max(0, h - 48))
            return (topY, min(h - topY, 48))
        }
        let topY: CGFloat = max(0, min(18, floor((h - 37) * 0.5)))
        let bottomY = badge == nil ? topY + 37 : max(topY + 37, badgeTop(rowHeight: h) + ItemBadge.height)
        return (topY, min(h, bottomY) - topY)
    }

    /// The badge stands in the line of the subtitle, below the date, or in the only line there is.
    func badgeTop(rowHeight h: CGFloat) -> CGFloat {
        let middle = isCompact ? h * 0.5 : (h + 17 + 2) * 0.5
        return (middle - ItemBadge.height * 0.5).rounded()
    }

    static let pinSize: CGFloat = 12

    /// What the pin takes from the only line of a compact row, with the space beside it.
    var pinWidth: CGFloat { isCompact && hasPin ? Self.pinSize + Const.space4 : 0 }

    var hasMarks: Bool {
        currentQueuePosition != nil || (currentItem?.isTemporary ?? false)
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
        let textWidth = max(20, trailingX - textX - Const.space8 - pinWidth)
        let surfaceW = max(1, w - hPad - textX)
        let trailingLocalX = trailingX - textX

        let compact = isCompact
        let badge = badge
        let badgeTopY = badgeTop(rowHeight: h)
        let queuePos = currentQueuePosition
        let showMarks = hasMarks
        let hasMulti = showsImageCount(of: item)
        let multiCount = hasMulti ? item.normalizedFilePaths.count : 0
        let (surfaceTopY, surfaceH) = textSurfaceVerticalBand(rowHeight: h, hasMulti: hasMulti)
        let dark = isDarkAppearance
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let dateStr = CardTextSurfacePool.shared.relativeDateString(for: item.timestamp)
        let titleText = item.displayTitle ?? primaryText(for: item)
        let hasCustomTitle = item.displayTitle != nil
        let useSharedImmutable = item.itemType == .image

        let badgeKey = badge?.cacheKey(isDark: dark) ?? ""

        let cacheKey: String
        if useSharedImmutable {
            // Content-addressed key (no item.uniqueId): all identical image rows share one Tier A IOSurface.
            cacheKey = "vi|\(compact ? 1 : 0)|\(Int(pinWidth))|\(dark ? 1 : 0)|\(Int(surfaceW.rounded()))x\(Int(surfaceH.rounded()))@\(Int(scale.rounded()))|\(badgeKey)|\(queuePos ?? -1)|\(item.isTemporary ? 1 : 0)|\(multiCount)|\(hasCustomTitle ? 1 : 0)|\(titleText)|\(item.appName)|\(dateStr)"
        } else {
            cacheKey = "v|\(item.uniqueId)|\(compact ? 1 : 0)|\(Int(pinWidth))|\(dark ? 1 : 0)|\(Int(surfaceW.rounded()))x\(Int(surfaceH.rounded()))@\(Int(scale.rounded()))|\(badgeKey)|\(queuePos ?? -1)|\(item.isTemporary ? 1 : 0)|\(dateStr)|\(item.displayTitle ?? "")"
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

                if badge == nil, showMarks {
                    let mark = Self.makeCompactMarksString(queuePosition: queuePos)
                    CardTextSurfacePool.drawSingleLineAttributed(
                        mark,
                        in: CGRect(x: trailingLocalX, y: ((h - 15) * 0.5).rounded() - surfaceTopY, width: trailingWidth, height: 15),
                        alignment: .right
                    )
                } else if badge == nil {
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
                if queuePos == nil && !item.isTemporary {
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
                        secondaryColor: secondaryColor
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
            }

            if let badge {
                badge.draw(in: ctx, at: CGPoint(x: trailingLocalX + trailingWidth - badge.size.width, y: badgeTopY - surfaceTopY), on: .glass, isDark: dark)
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
        secondaryColor: NSColor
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
        if item.isTemporary {
            sub.append(NSAttributedString(
                string: " ⏱",
                attributes: [.font: Self.dateFont10, .foregroundColor: NSColor.systemOrange]
            ))
        }
        return sub
    }

    static func makeCompactMarksString(queuePosition: Int?) -> NSAttributedString {
        let mark = NSMutableAttributedString()
        if let q = queuePosition {
            mark.append(NSAttributedString(
                string: "#\(q + 1)",
                attributes: [.font: Self.subtitleBoldFont11, .foregroundColor: NSColor.systemOrange]
            ))
        }
        return mark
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

    /// The count stands between the date and the type, where the badge comes.
    func showsImageCount(of item: ClipboardItem) -> Bool {
        !isCompact && badge == nil && Self.hasMultipleImages(item)
    }

    static func hasMultipleImages(_ item: ClipboardItem) -> Bool {
        item.itemType == .image && item.pasteboardType == .fileURL && item.normalizedFilePaths.count > 1
    }
}
