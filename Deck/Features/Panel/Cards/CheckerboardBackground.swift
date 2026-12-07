// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A checkerboard pattern view mimicking PNG transparency indicators.
struct CheckerboardBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    private static let squareSize: CGFloat = 8
    private static let lightTile = makeTile(first: Color(white: 0.96), second: Color(white: 0.92))
    private static let darkTile = makeTile(first: Color(white: 0.2), second: Color(white: 0.15))

    private static func makeTile(first: Color, second: Color) -> Image {
        let side = squareSize
        let bounds = CGRect(x: 0, y: 0, width: 2 * side, height: 2 * side)
        return Image(size: bounds.size, opaque: true) { context in
            context.fill(Path(bounds), with: .color(first))
            var diagonal = Path()
            diagonal.addRect(CGRect(x: side, y: 0, width: side, height: side))
            diagonal.addRect(CGRect(x: 0, y: side, width: side, height: side))
            context.fill(diagonal, with: .color(second))
        }.interpolation(.none)
    }

    var body: some View {
        let tile = colorScheme == .dark ? Self.darkTile : Self.lightTile
        Canvas { context, size in
            let side = Self.squareSize
            // Cover the last whole squares so the card's clip controls the edges.
            let bounds = CGRect(x: 0, y: 0,
                                width: ceil(size.width / side) * side,
                                height: ceil(size.height / side) * side)
            context.fill(Path(bounds), with: .tiledImage(tile))
        }
    }
}
