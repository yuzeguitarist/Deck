// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

private struct LegacySidebarBlurRangeKey: EnvironmentKey {
    static let defaultValue: ClosedRange<CGFloat>? = nil
}

extension EnvironmentValues {
    var legacySidebarBlurRange: ClosedRange<CGFloat>? {
        get { self[LegacySidebarBlurRangeKey.self] }
        set { self[LegacySidebarBlurRangeKey.self] = newValue }
    }
}

/// Filters only the list pixels; the search field, window buttons and sidebar material are excluded.
struct LegacySidebarContentBlur: ViewModifier {
    @Environment(\.legacySidebarBlurRange) private var blurRange

    @ViewBuilder
    func body(content: Content) -> some View {
        if let blurRange {
            content.visualEffect { layer, geometry in
                let origin = Float(geometry.frame(in: .global).minY)
                let start = Float(blurRange.lowerBound)
                let end = Float(blurRange.upperBound)
                return layer
                    .layerEffect(
                        ShaderLibrary.deckSidebarProgressiveBlur(.float(origin), .float(start), .float(end), .float2(1, 0)),
                        maxSampleOffset: CGSize(width: 16, height: 0)
                    )
                    .layerEffect(
                        ShaderLibrary.deckSidebarProgressiveBlur(.float(origin), .float(start), .float(end), .float2(0, 1)),
                        maxSampleOffset: CGSize(width: 0, height: 16)
                    )
            }
        } else {
            content
        }
    }
}
