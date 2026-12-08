// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Lays out answers: every line stands on the baseline of its paragraph, so Chinese, Latin and code
/// in one line do not push lines apart; inline code has a rounded plate, quotes a bar, rules a line.
nonisolated final class AIChatProseLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    override init() {
        super.init()
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard let textStorage, glyphRange.length > 0 else { return false }
        let character = characterIndexForGlyph(at: glyphRange.location)
        guard let baseline = textStorage.attribute(.aiChatBaseline, at: character, effectiveRange: nil) as? CGFloat,
              let style = textStorage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle else { return false }
        // The first line of a paragraph has the space above it in its rectangle.
        let spaceAbove = max(0, lineFragmentRect.pointee.height - style.minimumLineHeight)
        baselineOffset.pointee = spaceAbove + baseline
        return true
    }

    // MARK: - Drawing

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        guard color == AIChatColors.inlineCode else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        color.setFill()
        for rect in UnsafeBufferPointer(start: rectArray, count: rectCount) {
            let height: CGFloat = 18
            let plate = NSRect(x: rect.minX - 3, y: rect.maxY - AIChatTypesetter.bodyLine + (AIChatTypesetter.bodyLine - height) / 2, width: rect.width + 3, height: height)
            NSBezierPath(roundedRect: plate, xRadius: 5, yRadius: 5).fill()
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        drawQuotesAndRules(in: glyphsToShow, at: origin)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    private func drawQuotesAndRules(in glyphs: NSRange, at origin: NSPoint) {
        guard let textStorage, let container = textContainers.first, textStorage.length > 0 else { return }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        AIChatColors.line.setFill()
        textStorage.enumerateAttribute(.aiChatQuote, in: characters) { value, range, _ in
            guard let depth = value as? Int else { return }
            var whole = NSRange()
            _ = textStorage.attribute(.aiChatQuote, at: range.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: textStorage.length))
            let first = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: whole.location), effectiveRange: nil)
            let last = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: NSMaxRange(whole) - 1), effectiveRange: nil)
            let top = first.maxY - AIChatTypesetter.bodyLine
            for level in 0..<depth {
                let bar = NSRect(x: origin.x + CGFloat(level) * AIChatTypesetter.quoteStep, y: origin.y + top + 2, width: 3, height: last.maxY - top - 4)
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        textStorage.enumerateAttribute(.aiChatRule, in: characters) { value, range, _ in
            guard value != nil else { return }
            let line = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            NSRect(x: origin.x, y: (origin.y + line.maxY - AIChatTypesetter.bodyLine / 2).rounded(), width: container.size.width, height: 1).fill()
        }
    }
}
