// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A checkerboard pattern view mimicking PNG transparency indicators.
///
/// Uses a single shared 2×2-square repeating tile (`16×16 pt`, `~1–4 KB`) instead of allocating
/// full-card-sized bitmaps (~512 KB–2 MB). Pixel-identical for all card sizes.
struct CheckerboardBackground: View {
    /// The area to cover.
    let size: CGSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    static let squareSize: CGFloat = 8
    private static var tiles: [TileKey: CGImage] = [:]

    private struct TileKey: Hashable {
        let scale: CGFloat
        let isDark: Bool
    }

    static func clearCache() {
        tiles.removeAll()
    }

    static func tileImage(scale: CGFloat, isDark: Bool) -> CGImage? {
        guard scale > 0 else { return nil }
        let key = TileKey(scale: scale, isDark: isDark)
        if let cached = tiles[key] { return cached }
        guard let tile = drawTile(scale: scale, isDark: isDark) else { return nil }
        if tiles.count >= 4 { tiles.removeAll() }
        tiles[key] = tile
        return tile
    }

    var body: some View {
        if let tile = Self.tileImage(scale: displayScale, isDark: colorScheme == .dark) {
            Image(decorative: tile, scale: displayScale)
                .resizable(resizingMode: .tile)
                .interpolation(.none)
                .frame(width: size.width, height: size.height)
        }
    }

    /// How light the two kinds of squares are.
    private static func squares(isDark: Bool) -> (first: CGFloat, second: CGFloat) {
        isDark ? (0.2, 0.15) : (0.96, 0.92)
    }

    /// How light the pattern is from a distance.
    static func brightness(isDark: Bool) -> CGFloat {
        let squares = squares(isDark: isDark)
        return (squares.first + squares.second) / 2
    }

    private static func drawTile(scale: CGFloat, isDark: Bool) -> CGImage? {
        let side = Int((squareSize * scale).rounded())
        guard side > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: side * 2, height: side * 2, bitsPerComponent: 8,
                  bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        let (first, second) = squares(isDark: isDark)
        context.setFillColor(CGColor(srgbRed: first, green: first, blue: first, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side * 2, height: side * 2))
        context.setFillColor(CGColor(srgbRed: second, green: second, blue: second, alpha: 1))
        // Top-left (row 0, col 0) keeps `first`; top-right (row 0, col 1) and bottom-left (row 1, col 0) get `second`.
        context.fill(CGRect(x: side, y: side, width: side, height: side))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }
}
