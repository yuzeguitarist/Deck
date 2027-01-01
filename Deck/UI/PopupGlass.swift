// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The surface of a popup that fills its window: Liquid Glass on macOS 26 and later, a material before
/// that. The window draws the shadow; that of the glass would be cut off at the window's edges.
struct PopupGlass: ViewModifier {
    let cornerRadius: CGFloat
    /// Laid on the glass, for text that has to be read over any background. Without it the glass is bare.
    var sheet: Color? = SettingsColors.menuSheet
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .modifier(GlassSheet(color: sheet ?? .clear, shape: shape))
                .background(BackdropBlur(radius: 10, cornerRadius: cornerRadius))
                .clipShape(shape)
        } else {
            content
                .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.regularMaterial))
                .clipShape(shape)
                .overlay(shape.strokeBorder(SettingsColors.menuHairline, lineWidth: 0.5))
        }
    }
}
