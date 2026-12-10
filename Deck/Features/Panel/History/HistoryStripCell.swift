// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// One place of the history strip: a hosting view for the SwiftUI card, lent to another place when its
/// own leaves the screen. Only the card itself takes the pointer; its shadow and the spacing do not.
final class HistoryStripCell: NSHostingView<HistoryStripCellContent> {
    /// The card inside the cell, where clicks count.
    var cardRect: NSRect = .zero

    convenience init() {
        self.init(rootView: HistoryStripCellContent(card: HistoryStripCellContent.Card()))
        sizingOptions = []
        safeAreaRegions = []
    }

    /// Shows `card`. Inside `withTransaction`, SwiftUI animates the change as the stack did.
    func show(_ card: AnyView) {
        rootView.card.view = card
    }

    /// Lets go of the card. Its view disappears, as a card that scrolls out of a lazy stack does: a title
    /// that was being edited is put back, and nothing stays alive in a hidden cell.
    func retire() {
        rootView.card.view = AnyView(EmptyView())
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, cardRect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

/// What a cell of the history strip draws. The card changes through observation, not by a new root view, so
/// that SwiftUI takes the transaction it changed in: a card that blurs, fades and narrows as it is deleted
/// does so in the strip as it did in the stack.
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
