// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct TagScrollEdges: Equatable {
    let left: CGFloat
    let right: CGFloat

    static let clear = Self(left: 0, right: 0)

    fileprivate func maskStops(
        band: CGFloat,
        steps: Int,
        opacity: (CGFloat, CGFloat) -> CGFloat
    ) -> [Gradient.Stop] {
        let positions = (0...steps).map { CGFloat($0) / CGFloat(steps) }
        let leftStops = positions.map { position in
            Gradient.Stop(color: .black.opacity(opacity(left, position)), location: band * position)
        }
        let rightStops = positions.reversed().map { position in
            Gradient.Stop(color: .black.opacity(opacity(right, position)), location: 1 - band * position)
        }
        return leftStops + rightStops
    }
}

private enum TagScrollEdge {
    static let featherWidth: CGFloat = 11
    static let blurWidth: CGFloat = 18
    static let blurRadius: CGFloat = 3
}

struct TagScrollEdgeFeather: ViewModifier {
    let edges: TagScrollEdges

    func body(content: Content) -> some View {
        content.mask {
            GeometryReader { geometry in
                let band = min(TagScrollEdge.featherWidth / max(geometry.size.width, 1), 0.5)
                LinearGradient(
                    stops: edges.maskStops(band: band, steps: 4) { strength, position in
                        let progress = position * position * (3 - 2 * position)
                        return 1 - strength * (1 - progress)
                    },
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .environment(\.layoutDirection, .leftToRight)
            }
            // Only the ends of the row fade. The glass under a finger is higher than the row.
            .padding(.vertical, -TagChipMetrics.heldGrowth.height)
        }
    }
}

struct TagScrollEdgeLabelBlur: ViewModifier {
    let edges: TagScrollEdges

    @ViewBuilder
    func body(content: Content) -> some View {
        // The parent TagScrollEdgeFeather already applies a smooth feathered fade at overflowing edges;
        // skipping per-tag 3-layer compositingGroup + blur eliminates offscreen render passes per tag.
        content
    }
}
