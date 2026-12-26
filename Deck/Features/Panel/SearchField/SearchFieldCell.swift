// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Draws the pills while the field has no keyboard.
final class SearchFieldCell: NSTextFieldCell {
    private let storage = NSTextStorage()
    private let pills = SearchRulePills()
    private let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: 100))

    override init(textCell string: String) {
        super.init(textCell: string)
        storage.addLayoutManager(pills.layout)
        pills.layout.addTextContainer(container)
        container.lineFragmentPadding = 2
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var showsRules: Bool { (controlView as? NoSelectTextField)?.showsRules == true }

    override func cellSize(forBounds rect: NSRect) -> NSSize {
        var size = super.cellSize(forBounds: rect)
        if showsRules { size.height = SearchRulePills.lineHeight }
        return size
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard showsRules, let field = controlView as? NoSelectTextField else { return super.drawInterior(withFrame: cellFrame, in: controlView) }
        let editor = field.currentEditor()
        let isEmpty = (editor?.string ?? stringValue).isEmpty
        // While it is edited, the field editor draws the text.
        guard isEmpty || editor == nil else { return }
        // The placeholder leaves room for the insertion point in front of it.
        let origin = NSPoint(x: cellFrame.minX + (isEmpty ? 2 : 0), y: cellFrame.minY)
        storage.setAttributedString(NSAttributedString(string: isEmpty ? field.searchPlaceholder : stringValue, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: isEmpty ? NSColor.placeholderTextColor : NSColor.textColor,
        ]))
        pills.update()
        let layout = pills.layout
        let glyphs = layout.glyphRange(for: container)
        NSGraphicsContext.saveGraphicsState()
        cellFrame.clip()
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
        NSGraphicsContext.restoreGraphicsState()
    }
}
