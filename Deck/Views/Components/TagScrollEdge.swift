// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        }
    }
}

struct TagScrollEdgeLabelBlur: ViewModifier {
    let edges: TagScrollEdges

    @ViewBuilder
    func body(content: Content) -> some View {
        if edges != .clear {
            content.hidden().overlay {
                GeometryReader { geometry in
                    if let area = blurArea(in: geometry) {
                        // Blend only the tag pixels so the three blur levels join smoothly within the edge region.
                        ZStack {
                            ForEach(0..<3) { level in
                                content
                                    .blur(radius: CGFloat(level) / 2 * TagScrollEdge.blurRadius * area.strength)
                                    .mask(blendMask(for: level, in: area))
                                    .blendMode(.plusLighter)
                                    .accessibilityHidden(level != 0)
                            }
                        }
                        .compositingGroup()
                    } else {
                        content
                    }
                }
            }
        } else {
            content
        }
    }

    private struct BlurArea {
        let start: UnitPoint
        let end: UnitPoint
        let band: CGFloat
        let edges: TagScrollEdges

        var strength: CGFloat { max(edges.left, edges.right) }
    }

    private func blurArea(in geometry: GeometryProxy) -> BlurArea? {
        let width = geometry.size.width
        guard let viewport = geometry.bounds(of: .named("tagScrollArea")),
              viewport.width > 0, width > 0 else {
            return nil
        }
        let band = min(TagScrollEdge.blurWidth, viewport.width / 2)
        let visibleEdges = TagScrollEdges(
            left: viewport.minX < width && viewport.minX + band > 0 ? edges.left : 0,
            right: viewport.maxX - band < width && viewport.maxX > 0 ? edges.right : 0
        )
        guard visibleEdges != .clear else {
            return nil
        }
        return BlurArea(
            start: UnitPoint(x: viewport.minX / width, y: 0.5),
            end: UnitPoint(x: viewport.maxX / width, y: 0.5),
            band: band / viewport.width,
            edges: visibleEdges
        )
    }

    private func blendMask(for level: Int, in area: BlurArea) -> some View {
        let stops = area.edges.maskStops(band: area.band, steps: 8) { strength, position in
            // Weights of adjacent levels always sum to one.
            let blurLevel = 2 * (1 - position) * (strength / area.strength)
            let weight = max(0, 1 - abs(CGFloat(level) - blurLevel))
            return weight * weight * (3 - 2 * weight)
        }
        return LinearGradient(stops: stops, startPoint: area.start, endPoint: area.end)
            .environment(\.layoutDirection, .leftToRight)
    }
}
