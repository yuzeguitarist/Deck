// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A subtle visual handle at the top of the horizontal panel indicating it can be resized.
struct PanelResizeHandleView: View {
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.primary.opacity(isHovering ? 0.4 : 0.15))
                .frame(width: 36, height: 4)
                .padding(.top, 6)
                .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Const.resizeHandleHeight)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
            if hovering {
                NSCursor.resizeUpDown.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}
