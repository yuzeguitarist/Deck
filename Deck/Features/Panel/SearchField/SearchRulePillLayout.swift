// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Lays text out with room for pills and has them drawn behind it.
nonisolated final class SearchRulePillLayout: NSLayoutManager {
    nonisolated(unsafe) weak var pills: SearchRulePills?
    private nonisolated(unsafe) var origin = NSPoint.zero

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        self.origin = origin
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        let pills = pills
        MainActor.assumeIsolated { pills?.draw(at: origin) }
    }

    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor
    ) {
        let pills = pills
        guard MainActor.assumeIsolated({ pills?.isEnabled == true }) else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        let origin = origin
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // The layout manager uses this memory again to answer where the pills are.
        let selected = Array(UnsafeBufferPointer(start: rectArray, count: rectCount))
        // A pill that is selected as a whole shows it with its own color.
        let shown = MainActor.assumeIsolated { pills?.boxes(in: charRange, at: origin) ?? [] }
        let beginsWithPill = MainActor.assumeIsolated { pills?.pieces.contains { $0.range.location == charRange.location } == true }
        color.setFill()
        for rect in selected {
            // Lower than a pill, so what is selected in one stays inside it.
            var box = rect.insetBy(dx: 0, dy: 3)
            // Where a pill begins or ends what is selected, no grey corner shows beside its round end.
            if let last = shown.last, last.maxX >= box.maxX - 1 { box.size.width = last.midX - box.minX }
            if let first = shown.first, beginsWithPill { (box.origin.x, box.size.width) = (first.midX, box.maxX - first.midX) }
            guard box.width > 0 else { continue }
            let corner = min(4, box.width / 2)
            let path = CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)
            context.addPath(shown.reduce(path) {
                $0.subtracting(CGPath(roundedRect: $1, cornerWidth: $1.height / 2, cornerHeight: $1.height / 2, transform: nil))
            })
            context.fillPath()
        }
    }

    /// The line of an empty field stands where that of a filled one does.
    override func setExtraLineFragmentRect(_ fragmentRect: NSRect, usedRect: NSRect, textContainer container: NSTextContainer) {
        let pills = pills
        var (fragment, used) = (fragmentRect, usedRect)
        if MainActor.assumeIsolated({ pills?.isEnabled == true }) {
            (fragment.size.height, used.size.height) = (SearchRulePills.lineHeight, SearchRulePills.lineHeight)
        }
        super.setExtraLineFragmentRect(fragment, usedRect: used, textContainer: container)
    }
}

/// Draws the rules of a search as colored pills with a symbol. The text itself stays what it is, so typing,
/// deleting and copying work as in any other field.
final class SearchRulePills: NSObject, NSLayoutManagerDelegate {
    let layout = SearchRulePillLayout()
    private static let inset: CGFloat = 7
    /// Between what is seen of the symbol and the prefix.
    private static let symbolGap: CGFloat = 1.5
    private static let height: CGFloat = 21
    /// The line has room for a pill, and is the same for every script: Chinese comes from a font with higher
    /// lines, and the text must not move up or down when the first character is written.
    nonisolated static let lineHeight: CGFloat = 23
    nonisolated static let baseline: CGFloat = 16.5

    private static let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)

    private struct Symbol {
        let image: NSImage
        /// Where it is drawn in its image. Each symbol leaves another margin free.
        let ink: ClosedRange<CGFloat>
    }

    private static var symbols: [String: Symbol] = [:]

    private static func symbol(of kind: SearchRuleKind) -> Symbol? {
        if let known = symbols[kind.symbolName] { return known }
        guard let image = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(symbolConfiguration) else { return nil }
        let scale: CGFloat = 4
        let (width, height) = (Int(image.size.width * scale), Int(image.size.height * scale))
        var ink = 0...image.size.width
        if let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ), let pixels = context.data?.assumingMemoryBound(to: UInt8.self) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
            let drawn = (0..<width).filter { column in (0..<height).contains { pixels[$0 * width + column] > 100 } }
            if let first = drawn.first, let last = drawn.last { ink = CGFloat(first) / scale...CGFloat(last + 1) / scale }
        }
        let symbol = Symbol(image: image, ink: ink)
        symbols[kind.symbolName] = symbol
        return symbol
    }

    /// Every prefix stands equally close to its symbol.
    private static func symbolWidth(of kind: SearchRuleKind) -> CGFloat {
        symbol(of: kind).map { $0.ink.upperBound - $0.ink.lowerBound } ?? 0
    }

    private static let measured: (pills: SearchRulePills, storage: NSTextStorage, container: NSTextContainer) = {
        let (pills, storage) = (SearchRulePills(), NSTextStorage())
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: 100))
        storage.addLayoutManager(pills.layout)
        pills.layout.addTextContainer(container)
        container.lineFragmentPadding = 2
        return (pills, storage, container)
    }()
    private static var lastWidth: (text: String, width: CGFloat) = ("", 0)

    /// The width that `text` takes in the search field, with its pills.
    static func width(of text: String) -> CGFloat {
        if lastWidth.text == text { return lastWidth.width }
        let (pills, storage, container) = measured
        storage.setAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
        pills.update()
        pills.layout.ensureLayout(for: container)
        let width = ceil(pills.layout.usedRect(for: container).maxX + pills.endWidth)
        lastWidth = (text, width)
        return width
    }

    /// Only the search field has rules; the panel's other fields share its field editor.
    var isEnabled = true
    private(set) var pieces: [SearchRuleParser.RulePiece] = []
    /// The pill that is being written, by its place. The insertion point stands in it, behind the last
    /// character, and outside of every other pill.
    var openPill: Int?
    /// What is selected in the field.
    var selection = NSRange(location: 0, length: 0)
    /// What an input method has not decided yet. It may put spaces between syllables, which end no rule.
    var composed: NSRange?

    func isPill(_ range: NSRange) -> Bool {
        pieces.contains { $0.range == range }
    }

    /// The round end of a pill that ends the text, which the line does not count.
    var endWidth: CGFloat {
        guard let last = pieces.last, NSMaxRange(last.range) == layout.textStorage?.length else { return 0 }
        return Self.inset + 1
    }

    /// The finished pill that ends at `index`.
    func closedPill(endingAt index: Int) -> SearchRuleParser.RulePiece? {
        pieces.first { NSMaxRange($0.range) == index && $0.range.location != openPill && NSMaxRange($0.prefix) < index }
    }

    override init() {
        super.init()
        layout.pills = self
        layout.delegate = self
    }

    /// Finds the rules again and colors them.
    func update() {
        guard let textStorage = layout.textStorage else { return }
        let whole = NSRange(location: 0, length: textStorage.length)
        let found = isEnabled ? SearchRuleParser.rulePieces(in: textStorage.string, composed: composed) : []
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        for piece in found {
            let value = NSRange(location: NSMaxRange(piece.prefix), length: NSMaxRange(piece.range) - NSMaxRange(piece.prefix))
            layout.addTemporaryAttribute(.foregroundColor, value: piece.kind.pillInk, forCharacterRange: piece.prefix)
            layout.addTemporaryAttribute(.foregroundColor, value: NSColor.textColor, forCharacterRange: value)
        }
        guard found != pieces else { return }
        pieces = found
        // The space before and after a pill depends on where the pills are.
        layout.invalidateGlyphs(forCharacterRange: whole, changeInLength: 0, actualCharacterRange: nil)
        layout.invalidateLayout(forCharacterRange: whole, actualCharacterRange: nil)
    }

    /// Where the middle of the insertion point belongs in front of the character at `index`. A text view takes
    /// it from the line, which ends behind the round end of a last pill and not behind the text.
    func insertionX(at index: Int) -> CGFloat {
        guard let container = layout.textContainers.first, let length = layout.textStorage?.length, length > 0 else {
            return layout.textContainers.first?.lineFragmentPadding ?? 0
        }
        if index > 0, pieces.contains(where: { NSMaxRange($0.range) == index }) || index == length {
            let last = layout.glyphRange(forCharacterRange: NSRange(location: index - 1, length: 1), actualCharacterRange: nil)
            // Behind the round end of a finished pill, a little apart from the last character elsewhere.
            if let pill = closedPill(endingAt: index) {
                let glyphs = layout.glyphRange(forCharacterRange: pill.range, actualCharacterRange: nil)
                return layout.boundingRect(forGlyphRange: glyphs, in: container).maxX + Self.inset + 2
            }
            let end = layout.boundingRect(forGlyphRange: last, in: container)
            return isRightToLeft(last.location) ? end.minX - 1 : end.maxX + 1
        }
        let glyph = layout.glyphIndexForCharacter(at: max(0, min(index, length - 1)))
        if isRightToLeft(glyph) { return layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX }
        let start = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x
        return start - (pieces.contains { $0.range.location == index } ? 1 : 0)
    }

    /// Whether the text runs to the left there, as Arabic and Hebrew do.
    private func isRightToLeft(_ glyph: Int) -> Bool {
        var level: UInt8 = 0
        layout.getGlyphs(in: NSRange(location: glyph, length: 1), glyphs: nil, properties: nil, characterIndexes: nil, bidiLevels: &level)
        return level % 2 == 1
    }

    fileprivate func draw(at origin: NSPoint) {
        for piece in pieces {
            guard let (box, textStart) = place(of: piece, at: origin) else { continue }
            draw(piece, in: box, textStart: textStart)
        }
    }

    private func place(of piece: SearchRuleParser.RulePiece, at origin: NSPoint) -> (box: NSRect, textStart: CGFloat)? {
        guard let container = layout.textContainers.first, let length = layout.textStorage?.length, NSMaxRange(piece.range) <= length else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: piece.range, actualCharacterRange: nil)
        var box = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        guard box.width > 1 else { return nil }
        // The space after the value is wider and takes the end of the pill.
        let text = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: piece.prefix, actualCharacterRange: nil), in: container)
        box.origin.x -= piece.hasMarker ? 0 : Self.inset
        box.size.width += piece.hasMarker ? Self.inset : Self.inset * 2
        let gap = gap(before: piece.range.location)
        (box.origin.x, box.size.width) = (box.minX + gap, box.width - gap)
        box = NSRect(x: box.minX, y: box.midY - Self.height / 2, width: box.width, height: Self.height).integral
        return (box, text.minX + origin.x)
    }

    /// The pills that `range` covers as a whole.
    fileprivate func boxes(in range: NSRange, at origin: NSPoint) -> [NSRect] {
        pieces.filter { NSIntersectionRange(range, $0.range).length == $0.range.length }.compactMap { place(of: $0, at: origin)?.box }
    }

    private func draw(_ piece: SearchRuleParser.RulePiece, in box: NSRect, textStart: CGFloat) {
        let isSelected = selection.length > 0 && NSIntersectionRange(selection, piece.range).length == piece.range.length
        let ink = piece.kind.pillInk
        // What is looked for has a fill, what is left out an outline.
        if piece.kind.isExclusion {
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: (box.height - 1) / 2, yRadius: (box.height - 1) / 2)
            path.lineWidth = 1
            path.setLineDash([3, 2], count: 2, phase: 0)
            piece.kind.pillColor.withAlphaComponent(0.7).setStroke()
            path.stroke()
            if isSelected {
                piece.kind.pillColor.withAlphaComponent(0.3).setFill()
                path.fill()
            }
        } else {
            piece.kind.pillColor.withAlphaComponent(isSelected ? 0.6 : 0.25).setFill()
            NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        }

        guard piece.hasMarker, let symbol = Self.symbol(of: piece.kind),
              let image = symbol.image.withSymbolConfiguration(Self.symbolConfiguration.applying(.init(paletteColors: [ink]))) else { return }
        let place = NSRect(
            x: textStart - Self.symbolGap - symbol.ink.upperBound, y: box.midY - image.size.height / 2,
            width: image.size.width, height: image.size.height
        )
        image.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: - Space for the pills

    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard isEnabled else { return false }
        lineFragmentRect.pointee.size.height = Self.lineHeight
        lineFragmentUsedRect.pointee.size.height = Self.lineHeight
        baselineOffset.pointee = Self.baseline
        // A pill without a symbol has no character that makes room for its round start.
        if let first = pieces.first, first.range.location == 0, !first.hasMarker {
            lineFragmentRect.pointee.origin.x += Self.inset
            lineFragmentUsedRect.pointee.origin.x += Self.inset
        }
        return true
    }

    /// The room in front of a pill that follows another one without a space, for the round end of that one and
    /// for the insertion point between them.
    private func gap(before index: Int) -> CGFloat {
        pieces.contains { NSMaxRange($0.range) == index } ? Self.inset + 4 : 0
    }

    private func isMarker(_ index: Int) -> Bool {
        markedKind(at: index) != nil
    }

    private func markedKind(at index: Int) -> SearchRuleKind? {
        isEnabled ? pieces.first { $0.hasMarker && $0.range.location == index }?.kind : nil
    }

    /// The width of a space directly before or after a pill, whose round ends need their place.
    private func spaceWidth(at index: Int) -> CGFloat? {
        guard isEnabled else { return nil }
        if pieces.contains(where: { NSMaxRange($0.range) == index }) { return Self.inset + 7 }
        return pieces.first { $0.range.location == index + 1 }.map { $0.hasMarker ? 8 : Self.inset + 7 }
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
        font: NSFont, forGlyphRange glyphRange: NSRange
    ) -> Int {
        let text = (layoutManager.textStorage?.string ?? "") as NSString
        var changed = Array(UnsafeBufferPointer(start: properties, count: glyphRange.length))
        var isChanged = false
        for index in 0..<glyphRange.length {
            let character = characterIndexes[index]
            guard isMarker(character) || (character < text.length && text.character(at: character) == 0x20 && spaceWidth(at: character) != nil) else { continue }
            changed[index] = .controlCharacter
            isChanged = true
        }
        guard isChanged else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        isMarker(charIndex) || spaceWidth(at: charIndex) != nil ? .whitespace : action
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for textContainer: NSTextContainer,
        proposedLineFragment proposedRect: NSRect, glyphPosition: NSPoint, characterIndex charIndex: Int
    ) -> NSRect {
        let width = markedKind(at: charIndex).map { gap(before: charIndex) + Self.inset + Self.symbolWidth(of: $0) + Self.symbolGap } ?? spaceWidth(at: charIndex) ?? 0
        return NSRect(x: glyphPosition.x, y: glyphPosition.y, width: width, height: proposedRect.height)
    }
}

extension SearchRuleKind {
    /// The pill's color, dark enough to read on a light field and light enough on a dark one.
    var pillInk: NSColor {
        let color = pillColor
        return NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            var resolved = color
            appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) ?? color }
            return (isDark ? resolved.blended(withFraction: 0.25, of: .white) : resolved.blended(withFraction: 0.32, of: .black)) ?? resolved
        }
    }
}
