// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A checkerboard pattern view mimicking PNG transparency indicators.
struct CheckerboardBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var squareSize: CGFloat = 8

    private var color1: Color {
        colorScheme == .dark
            ? Color(white: 0.2)
            : Color(white: 0.96)
    }

    private var color2: Color {
        colorScheme == .dark
            ? Color(white: 0.15)
            : Color(white: 0.92)
    }

    var body: some View {
        Canvas { context, size in
            let rows = Int(ceil(size.height / squareSize))
            let cols = Int(ceil(size.width / squareSize))
            for row in 0..<rows {
                for col in 0..<cols {
                    let isEven = (row + col) % 2 == 0
                    let rect = CGRect(
                        x: CGFloat(col) * squareSize,
                        y: CGFloat(row) * squareSize,
                        width: squareSize,
                        height: squareSize
                    )
                    context.fill(
                        Path(rect),
                        with: .color(isEven ? color1 : color2)
                    )
                }
            }
        }
    }
}
