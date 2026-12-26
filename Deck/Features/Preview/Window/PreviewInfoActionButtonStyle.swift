// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct PreviewInfoActionButtonStyle: ButtonStyle {
    @State private var isHovered = false

    /// Whether the glass itself shows a press.
    private static var glassAnswers: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, PreviewChromeMetrics.actionHorizontalPadding)
            .frame(height: PreviewChromeMetrics.actionHeight)
            .background {
                Capsule()
                    .fill(PreviewChromeMetrics.actionHoverFill)
                    .padding(2)
                    .opacity(isHovered ? 1 : 0)
            }
            .contentShape(Capsule())
            .modifier(PreviewGlassCapsule(isInteractive: true))
            .opacity(configuration.isPressed && !Self.glassAnswers ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}
