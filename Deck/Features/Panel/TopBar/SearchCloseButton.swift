// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Leaves the search of the vertical panel, in which the search field takes the place of the tags.
struct SearchCloseButton: View {
    static let size: CGFloat = 32
    @State private var isHovered = false

    var body: some View {
        Button {
            DeckViewModel.shared.clearQuery()
            DeckViewModel.shared.focusArea = .history
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: Self.size, height: Self.size)
                .contentShape(Circle())
        }
        .buttonStyle(TagPressStyle())
        .modifier(PreviewGlassCapsule(isInteractive: true))
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(NSLocalizedString("关闭", comment: "Close"))
    }
}
