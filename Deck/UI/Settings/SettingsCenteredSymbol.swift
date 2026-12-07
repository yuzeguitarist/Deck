// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// An SF Symbol optically centered in its frame. A symbol's own frame follows type metrics, and
/// a lopsided symbol looks off center even when its bounds are centered, so the symbol is moved
/// to put the midpoint of its ink's bounds and its ink's center of mass on the frame's center.
struct SettingsCenteredSymbol: View {
    let name: String
    let pointSize: CGFloat
    var weight: NSFont.Weight = .semibold
    let color: Color

    var body: some View {
        if let glyph = SettingsSymbolGlyphs.glyph(name, pointSize: pointSize, weight: weight) {
            Image(nsImage: glyph.image)
                .renderingMode(.template)
                .foregroundStyle(color)
                .offset(glyph.offset)
                .accessibilityHidden(true)
        }
    }
}

/// Symbol images and the offsets that center their ink, cached by symbol, size and weight.
@MainActor
enum SettingsSymbolGlyphs {
    struct Glyph {
        let image: NSImage
        let offset: CGSize
    }

    private static var cache: [String: Glyph] = [:]

    static func glyph(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> Glyph? {
        let key = "\(name)|\(pointSize)|\(weight.rawValue)"
        if let cached = cache[key] { return cached }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) else { return nil }
        // A symbol image is laid out by its cap-height alignment rect; a plain image by its bounds.
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            return true
        }
        image.isTemplate = true
        let glyph = Glyph(image: image, offset: inkOffset(of: symbol))
        cache[key] = glyph
        return glyph
    }

    /// How far to move the image so its optical center lands on its own center.
    private static func inkOffset(of image: NSImage) -> CGSize {
        let scale: CGFloat = 4
        let size = image.size
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32
              ),
              let context = NSGraphicsContext(bitmapImageRep: bitmap),
              let pixels = bitmap.bitmapData else { return .zero }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        NSGraphicsContext.restoreGraphicsState()

        // Rows run top to bottom in the bitmap's memory.
        var minX = width, maxX = -1, minY = height, maxY = -1
        var mass: CGFloat = 0, massX: CGFloat = 0, massY: CGFloat = 0
        for y in 0..<height {
            for x in 0..<width {
                let alpha = pixels[(y * width + x) * 4 + 3]
                guard alpha > 0 else { continue }
                let weight = CGFloat(alpha) / 255
                mass += weight
                massX += weight * (CGFloat(x) + 0.5)
                massY += weight * (CGFloat(y) + 0.5)
                guard alpha > 32 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY, mass > 0 else { return .zero }
        let centerX = (CGFloat(minX + maxX + 1) / 2 + massX / mass) / 2 / scale
        let centerY = (CGFloat(minY + maxY + 1) / 2 + massY / mass) / 2 / scale
        return CGSize(width: size.width / 2 - centerX, height: size.height / 2 - centerY)
    }
}
