// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A checkerboard pattern view mimicking PNG transparency indicators.
///
/// The pattern is one picture shared by every card of a size. A drawing of its own in each card cost the
/// GPU memory of several pictures per card while the history scrolled. The picture covers `size` with
/// whole squares, so it is placed from the top left corner and clipped by the card.
struct CheckerboardBackground: View {
    /// The area to cover.
    let size: CGSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private static let squareSize: CGFloat = 8
    private static var patterns: [PatternKey: CGImage] = [:]

    private struct PatternKey: Hashable {
        let columns: Int
        let rows: Int
        let scale: CGFloat
        let isDark: Bool
    }

    var body: some View {
        if let pattern = Self.pattern(size: size, scale: displayScale, isDark: colorScheme == .dark) {
            Image(decorative: pattern, scale: displayScale)
                .interpolation(.none)
        }
    }

    /// Whole squares that cover `size`, so the card's clip controls the edges.
    private static func pattern(size: CGSize, scale: CGFloat, isDark: Bool) -> CGImage? {
        guard size.width > 0, size.height > 0, scale > 0 else { return nil }
        let key = PatternKey(
            columns: Int((size.width / squareSize).rounded(.up)),
            rows: Int((size.height / squareSize).rounded(.up)),
            scale: scale,
            isDark: isDark
        )
        if let pattern = patterns[key] { return pattern }
        guard let pattern = draw(key) else { return nil }
        // Sizes change only when the panel is resized; keep the newest few.
        if patterns.count >= 4 { patterns.removeAll() }
        patterns[key] = pattern
        return pattern
    }

    private static func draw(_ key: PatternKey) -> CGImage? {
        let side = Int((squareSize * key.scale).rounded())
        guard side > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: key.columns * side, height: key.rows * side, bitsPerComponent: 8,
                  bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        let (first, second): (CGFloat, CGFloat) = key.isDark ? (0.2, 0.15) : (0.96, 0.92)
        context.setFillColor(CGColor(srgbRed: first, green: first, blue: first, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.setFillColor(CGColor(srgbRed: second, green: second, blue: second, alpha: 1))
        // The square at the top left has the first color; rows are counted from the top.
        for row in 0..<key.rows {
            for column in stride(from: (row + 1) % 2, to: key.columns, by: 2) {
                context.fill(CGRect(x: column * side, y: context.height - (row + 1) * side, width: side, height: side))
            }
        }
        return context.makeImage()
    }
}
