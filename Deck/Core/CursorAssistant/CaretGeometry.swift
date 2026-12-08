// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Makes sense of what apps say about their insertion point, and finds a place for the list beside it.
///
/// Frames from the accessibility interface have their origin at the top left of the main display and y going down.
nonisolated enum CaretGeometry {
    /// What an app answers about the text around the insertion point, in accessibility coordinates.
    struct Answers {
        /// The bounds of the empty range at the insertion point.
        var caret: CGRect?
        /// The bounds of the character before it, and whether that is a line break.
        var previous: CGRect?
        var isAfterLineBreak = false
        /// The bounds of the character after it.
        var next: CGRect?
        /// The bounds of the first character, where lines begin.
        var first: CGRect?
        /// The text field.
        var field: CGRect?
    }

    /// The insertion point as a line without width, or nil if no answer makes sense.
    ///
    /// Many apps answer an empty range with an empty frame, the frame of the whole character or one on another line.
    /// What they say about a character is reliable.
    static func caret(from answers: Answers) -> CGRect? {
        let caret = plausible(answers.caret, in: answers.field)
        let next = plausible(answers.next, in: answers.field)
        guard let previous = plausible(answers.previous, in: answers.field) else {
            // AppKit answers for an empty text with a line that is above the field.
            return line(atLeftOf: caret ?? next).map { line in
                guard let field = answers.field, field.height >= line.height else { return line }
                return CGRect(x: line.minX, y: max(field.minY, min(line.minY, field.maxY - line.height)), width: 0, height: line.height)
            }
        }
        let derived = answers.isAfterLineBreak
            ? line(atLeftOf: next) ?? CGRect(x: (answers.first ?? answers.field ?? previous).minX, y: previous.maxY, width: 0, height: previous.height)
            : CGRect(x: previous.maxX, y: previous.minY, width: 0, height: previous.height)
        guard let caret, caret.maxY > previous.minY + 1 else { return derived }
        if caret.minY >= previous.maxY - 1 {
            // On a line below: the text wrapped, or a line break is before it.
            return line(atLeftOf: caret)
        }
        return answers.isAfterLineBreak ? derived : CGRect(x: caret.minX, y: previous.minY, width: 0, height: previous.height)
    }

    /// Where typing most likely goes on when an app only says where its text field is: at the start of its last line.
    static func guess(in field: CGRect) -> CGRect {
        let height = min(field.height, 24)
        return CGRect(x: field.minX, y: field.maxY - height, width: 0, height: height)
    }

    private static func line(atLeftOf rect: CGRect?) -> CGRect? {
        rect.map { CGRect(x: $0.minX, y: $0.minY, width: 0, height: $0.height) }
    }

    private static func plausible(_ rect: CGRect?, in field: CGRect?) -> CGRect? {
        guard let rect, rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, (4...200).contains(rect.height) else { return nil }
        guard let field, field.width > 0, field.height > 0 else { return rect }
        return field.insetBy(dx: -24, dy: -24).contains(CGPoint(x: rect.minX, y: rect.midY)) ? rect : nil
    }

    /// From accessibility coordinates to those of AppKit and back. `mainDisplayHeight` is that of the display with the
    /// origin, however the others are arranged.
    static func flipped(_ rect: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: - The list, in AppKit coordinates

    static let gap: CGFloat = 6
    static let margin: CGFloat = 8

    /// Below the insertion point, or above it where there is no room, with its text under the insertion point.
    static func listOrigin(size: CGSize, textInset: CGFloat, caret: CGRect, screens: [CGRect]) -> CGPoint {
        let point = CGPoint(x: caret.midX, y: caret.midY)
        func distance(_ screen: CGRect) -> CGFloat {
            hypot(max(screen.minX - point.x, 0, point.x - screen.maxX), max(screen.minY - point.y, 0, point.y - screen.maxY))
        }
        guard let screen = screens.min(by: { distance($0) < distance($1) })?.insetBy(dx: margin, dy: margin) else { return caret.origin }
        let below = caret.minY - gap - size.height
        let above = caret.maxY + gap
        let isBelow = below >= screen.minY || screen.maxY - above < size.height
        return CGPoint(
            x: max(screen.minX, min(caret.minX - textInset, screen.maxX - size.width)).rounded(),
            y: max(screen.minY, min(isBelow ? below : above, screen.maxY - size.height)).rounded()
        )
    }
}
