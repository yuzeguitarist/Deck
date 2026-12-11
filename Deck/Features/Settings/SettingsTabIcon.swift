// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ImageIO
import SwiftUI

/// Sidebar and header icon: a rounded tile with a symbol, or the app icon for About.
///
/// Pre-renders gradient/neutral/Orbit tiles once on CPU into bounded `CGImage` bitmaps instead of
/// mounting 15 live SwiftUI `LinearGradient` + `RoundedRectangle.strokeBorder` RenderBox shapes
/// (which trigger macOS 27's `AGXMetalG17X` `+90–100 MB` Metal pool on Settings open) and
/// downsamples `OrbitIcon.png` directly to backing pixel size via ImageIO.
struct SettingsTabIcon: View {
    let tab: SettingsTab
    let size: CGFloat
    var hasHeaderShadow: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        switch tab.tile {
        case .appIcon:
            AppIconView(size: size + 2)
                .frame(width: size, height: size)
        case .neutral, .gradient, .orbitIcon:
            let scale = max(1, displayScale)
            let isDark = colorScheme == .dark
            if let cgImage = Self.cachedTileImage(tab: tab, size: size, scale: scale, isDark: isDark, hasHeaderShadow: hasHeaderShadow) {
                if hasHeaderShadow {
                    let canvas = size + Self.shadowPad * 2
                    Color.clear
                        .frame(width: size, height: size)
                        .overlay {
                            Image(decorative: cgImage, scale: scale)
                                .frame(width: canvas, height: canvas)
                                .allowsHitTesting(false)
                        }
                } else {
                    Image(decorative: cgImage, scale: scale)
                        .frame(width: size, height: size)
                }
            } else {
                Color.clear.frame(width: size, height: size)
            }
        }
    }

    private static let shadowPad: CGFloat = 14
    private static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private static let tileCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 48
        return cache
    }()

    static func clearCache() {
        tileCache.removeAllObjects()
    }

    private static func cachedTileImage(
        tab: SettingsTab,
        size: CGFloat,
        scale: CGFloat,
        isDark: Bool,
        hasHeaderShadow: Bool
    ) -> CGImage? {
        let key = "\(tab.rawValue)_\(Int((size * 10).rounded()))_\(Int((scale * 10).rounded()))_\(isDark ? 1 : 0)_\(hasHeaderShadow ? 1 : 0)" as NSString
        if let hit = tileCache.object(forKey: key) {
            return hit
        }
        guard let rendered = renderTileImage(tab: tab, size: size, scale: scale, isDark: isDark, hasHeaderShadow: hasHeaderShadow) else {
            return nil
        }
        tileCache.setObject(rendered, forKey: key)
        return rendered
    }

    private static func renderTileImage(
        tab: SettingsTab,
        size: CGFloat,
        scale: CGFloat,
        isDark: Bool,
        hasHeaderShadow: Bool
    ) -> CGImage? {
        let pad: CGFloat = hasHeaderShadow ? shadowPad : 0
        let canvasPt = size + pad * 2
        let pxSize = max(1, Int(ceil(canvasPt * scale)))
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pxSize,
            height: pxSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: displayP3,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)

        let rect = CGRect(x: pad, y: pad, width: size, height: size)
        let cornerRadius = size * 0.28
        let squircle = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect).cgPath

        if hasHeaderShadow {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -3 * scale),
                blur: 6 * scale,
                color: CGColor(gray: 0, alpha: 0.10)
            )
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.addPath(squircle)
            ctx.fillPath()
            ctx.restoreGState()
        }

        switch tab.tile {
        case .appIcon:
            return nil
        case .neutral:
            let topColor = cgColor(hex: isDark ? "6A6A70" : "FFFFFF")
            let bottomColor = cgColor(hex: isDark ? "48484D" : "E6E6E9")
            drawGradientFill(in: ctx, rect: rect, clipPath: squircle, top: topColor, bottom: bottomColor)
            drawStrokeBorder(in: ctx, rect: rect, cornerRadius: cornerRadius, color: CGColor(gray: isDark ? 1 : 0, alpha: 0.10))
            drawSymbol(
                in: ctx,
                rect: rect,
                name: tab.icon,
                pointSize: size * 0.52,
                color: cgColor(hex: isDark ? "F2F2F7" : "48484D")
            )
        case .gradient(let top, let bottom):
            drawGradientFill(in: ctx, rect: rect, clipPath: squircle, top: cgColor(hex: top), bottom: cgColor(hex: bottom))
            drawStrokeBorder(in: ctx, rect: rect, cornerRadius: cornerRadius, color: CGColor(gray: 0, alpha: 0.08))
            drawSymbol(
                in: ctx,
                rect: rect,
                name: tab.icon,
                pointSize: size * 0.52,
                color: CGColor(gray: 1, alpha: 1)
            )
        case .orbitIcon:
            if let orbitCG = downsampledOrbitImage(maxPixelSize: max(1, Int(ceil(size * scale)))) {
                ctx.saveGState()
                ctx.addPath(squircle)
                ctx.clip()
                ctx.draw(orbitCG, in: rect)
                ctx.restoreGState()
                drawStrokeBorder(in: ctx, rect: rect, cornerRadius: cornerRadius, color: CGColor(gray: 0, alpha: 0.08))
            } else {
                drawGradientFill(in: ctx, rect: rect, clipPath: squircle, top: cgColor(hex: "5ED8EE"), bottom: cgColor(hex: "14A3C7"))
                drawStrokeBorder(in: ctx, rect: rect, cornerRadius: cornerRadius, color: CGColor(gray: 0, alpha: 0.08))
                drawSymbol(
                    in: ctx,
                    rect: rect,
                    name: tab.icon,
                    pointSize: size * 0.52,
                    color: CGColor(gray: 1, alpha: 1)
                )
            }
        }

        return ctx.makeImage()
    }

    private static func drawGradientFill(in ctx: CGContext, rect: CGRect, clipPath: CGPath, top: CGColor, bottom: CGColor) {
        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()
        if let gradient = CGGradient(colorsSpace: displayP3, colors: [top, bottom] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()
    }

    private static func drawStrokeBorder(in ctx: CGContext, rect: CGRect, cornerRadius: CGFloat, color: CGColor) {
        let insetRect = rect.insetBy(dx: 0.25, dy: 0.25)
        let borderPath = RoundedRectangle(cornerRadius: max(0, cornerRadius - 0.25), style: .continuous).path(in: insetRect).cgPath
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(0.5)
        ctx.addPath(borderPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawSymbol(in ctx: CGContext, rect: CGRect, name: String, pointSize: CGFloat, color: CGColor) {
        guard let glyph = SettingsSymbolGlyphs.glyph(name, pointSize: pointSize, weight: .semibold),
              let symbolCG = glyph.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let symbolSize = glyph.image.size
        // SwiftUI `.offset(y: +dy)` shifts downward; in bottom-up CG coordinates that is `-dy`.
        let drawRect = CGRect(
            x: rect.midX + glyph.offset.width - symbolSize.width / 2,
            y: rect.midY - glyph.offset.height - symbolSize.height / 2,
            width: symbolSize.width,
            height: symbolSize.height
        )
        ctx.saveGState()
        ctx.clip(to: drawRect, mask: symbolCG)
        ctx.setFillColor(color)
        ctx.fill(drawRect)
        ctx.restoreGState()
    }

    private static func downsampledOrbitImage(maxPixelSize: Int) -> CGImage? {
        let candidates = [
            Bundle.main.url(forResource: "OrbitIcon", withExtension: "png", subdirectory: "Orbit"),
            Bundle.main.url(forResource: "OrbitIcon", withExtension: "png"),
        ]
        for url in candidates.compactMap({ $0 }) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return thumb
            }
        }
        return nil
    }

    private static func cgColor(hex: String) -> CGColor {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted), radix: 16) ?? 0
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}
