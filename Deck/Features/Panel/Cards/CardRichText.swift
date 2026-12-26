// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Draws formatted text into a card with its tables, code blocks and quotes, which the drawing methods of
/// attributed strings leave out. Only whole lines are drawn.
final class CardRichText {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)

    init() {
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byTruncatingTail
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
    }

    func draw(_ text: NSAttributedString, in rect: CGRect) {
        container.size = rect.size
        storage.setAttributedString(text)
        let glyphs = layout.glyphRange(for: container)
        // The lines of a table go on where its text is cut off.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        rect.clip()
        layout.drawBackground(forGlyphRange: glyphs, at: rect.origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: rect.origin)
        storage.setAttributedString(NSAttributedString())
    }
}
