// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

struct HorizontalCardRemovalSlot<Content: View>: View {
    let cardWidth: CGFloat
    let slotWidth: CGFloat
    let isBlurred: Bool
    let isFading: Bool
    let isWidthCollapsing: Bool
    @ViewBuilder var content: () -> Content

    init(
        cardWidth: CGFloat,
        trailingSpacing: CGFloat,
        isBlurred: Bool,
        isFading: Bool,
        isWidthCollapsing: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cardWidth = cardWidth
        self.slotWidth = cardWidth + trailingSpacing
        self.isBlurred = isBlurred
        self.isFading = isFading
        self.isWidthCollapsing = isWidthCollapsing
        self.content = content
    }

    private var isRemoving: Bool {
        isBlurred || isFading || isWidthCollapsing
    }

    var body: some View {
        content()
            .blur(radius: isBlurred ? 8 : 0)
            .opacity(isFading ? 0 : 1)
            .scaleEffect(isFading ? 0.92 : 1)
            .frame(width: cardWidth, alignment: .leading)
            .frame(width: isWidthCollapsing ? 0 : slotWidth, alignment: .leading)
            // Leave room for the card's shadow; clip tightly to the slot only while the card is removed.
            .clipShape(Rectangle().inset(by: isRemoving ? 0 : -24))
            .allowsHitTesting(!isBlurred && !isFading && !isWidthCollapsing)
    }
}
