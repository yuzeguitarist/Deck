// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Behind the name of a tag that is being written. It is always there, so it can grow out of the add button.
struct TagEditingCapsule: View {
    var isShown = true

    var body: some View {
        SelectionCapsule()
            .frame(height: TagChipMetrics.chipHeight)
            .opacity(isShown ? 1 : 0)
    }
}

/// Gives way a little under the pointer.
struct TagPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
