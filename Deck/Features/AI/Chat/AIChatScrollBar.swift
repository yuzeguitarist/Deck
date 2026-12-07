// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// A scroll bar without a track: a thin capsule close to the edge, which leaves the text beside it alone.
final class AIChatScrollBar: NSScroller {
    private static let thickness: CGFloat = 5
    private static let margin: CGFloat = 3

    /// Which way it goes is decided by the shape it is made with.
    convenience init(isHorizontal: Bool) {
        self.init(frame: isHorizontal ? CGRect(x: 0, y: 0, width: 100, height: 10) : CGRect(x: 0, y: 0, width: 10, height: 100))
    }

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        thickness + margin * 2
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        let (thickness, margin) = (Self.thickness, Self.margin)
        let capsule = bounds.height > bounds.width
            ? CGRect(x: bounds.maxX - margin - thickness, y: knob.minY + 1, width: thickness, height: knob.height - 2)
            : CGRect(x: knob.minX + 1, y: isFlipped ? bounds.maxY - margin - thickness : bounds.minY + margin, width: knob.width - 2, height: thickness)
        AIChatColors.scrollBar.setFill()
        NSBezierPath(roundedRect: capsule, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
}
