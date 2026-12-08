// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Glass with a sheet on it, for what stands over other apps. Glass alone is as light as what lies
/// behind it, and on a display with high dynamic range brighter than white, also where it is tinted.
/// Below the sheet only its edge, its shadow and a trace of the background are left of it.
@available(macOS 26.0, *)
struct GlassSheet<Outline: InsettableShape>: ViewModifier {
    let color: Color
    let shape: Outline

    func body(content: Content) -> some View {
        content
            .background(color, in: shape)
            .background { Color.clear.glassEffect(.regular, in: shape) }
    }
}
