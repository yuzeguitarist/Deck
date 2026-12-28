// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// The dashed outline in the place of a card or row that is being dragged.
final class DragPlaceholderView: NSView {
    private static let lineWidth: CGFloat = 1.5

    var cornerRadius: CGFloat = 0 {
        didSet { if cornerRadius != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let inset = Self.lineWidth / 2
        let shape = RoundedRectangle(cornerRadius: cornerRadius - inset, style: .continuous).path(in: bounds.insetBy(dx: inset, dy: inset))
        context.addPath(shape.cgPath)
        context.setFillColor(NSColor(Const.adaptiveGray(0.03, darkOpacity: 0.05)).cgColor)
        context.fillPath()
        context.addPath(shape.cgPath)
        context.setLineWidth(Self.lineWidth)
        context.setLineDash(phase: 0, lengths: [6, 5])
        context.setStrokeColor(NSColor(Const.adaptiveGray(0.32, darkOpacity: 0.42)).cgColor)
        context.strokePath()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows `view` instead of the outline in its place again.
    static func bringBack(_ view: NSView) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.16
        view.layer?.add(fade, forKey: "bringBack")
    }
}
