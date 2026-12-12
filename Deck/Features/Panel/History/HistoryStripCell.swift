// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import SwiftUI

/// One generic SwiftUI place of the history strip (used by `HistoryStripCheck` and the survey card).
/// Only the card itself takes the pointer; its shadow and the spacing do not.
final class HistoryStripCell: NSHostingView<HistoryStripCellContent> {
    /// The card inside the cell, where clicks count.
    var cardRect: NSRect = .zero

    convenience init() {
        self.init(rootView: HistoryStripCellContent(card: HistoryStripCellContent.Card()))
        sizingOptions = []
        safeAreaRegions = []
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.drawsAsynchronously = false
    }

    /// Shows `card`. Inside `withTransaction`, SwiftUI animates the change as the stack did.
    func show(_ card: AnyView) {
        rootView.card.view = card
    }

    /// Lets go of the card. Its view disappears, as a card that scrolls out of a lazy stack does.
    func retire() {
        rootView.card.view = AnyView(EmptyView())
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, cardRect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

/// What a generic cell of the history strip draws.
struct HistoryStripCellContent: View {
    @Observable
    final class Card {
        var view = AnyView(EmptyView())
    }

    let card: Card

    var body: some View {
        card.view
            // A slot that narrows keeps its leading edge, as it did in the stack.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
