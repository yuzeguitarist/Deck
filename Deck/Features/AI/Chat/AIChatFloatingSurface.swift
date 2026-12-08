// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// What a control is made of that floats over text: glass where the system has it.
struct AIChatFloatingSurface<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    @Environment(\.accessibilityReduceTransparency) private var isTransparencyReduced

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !isTransparencyReduced {
            content.modifier(GlassSheet(color: AIChatColors.floating.opacity(0.88), shape: shape))
        } else {
            content
                .background(AIChatColors.floating, in: shape)
                .overlay(shape.strokeBorder(AIChatColors.hairline, lineWidth: 0.5).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.1), radius: 5, y: 2)
        }
    }
}
