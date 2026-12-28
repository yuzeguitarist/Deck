// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Blurs what lies behind it, also behind the window, and adds no colour. It goes below glass: a small
/// piece of glass hardly blurs, so text behind it could be read through it.
final class BackdropBlurView: NSView {
    var cornerRadius: CGFloat {
        didSet { needsLayout = true }
    }
    private var backdrop: CALayer?

    init(radius: CGFloat, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        guard let backdrop = BackdropLayer.make(.gaussianBlur, radius: radius) else { return }
        backdrop.cornerCurve = .continuous
        backdrop.masksToBounds = true
        layer?.addSublayer(backdrop)
        self.backdrop = backdrop
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A little smaller than the glass, whose edge it must not show beside.
        backdrop?.frame = bounds.insetBy(dx: 1, dy: 1)
        backdrop?.cornerRadius = max(0, min(cornerRadius, min(bounds.width, bounds.height) / 2) - 1)
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct BackdropBlur: NSViewRepresentable {
    let radius: CGFloat
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> BackdropBlurView {
        BackdropBlurView(radius: radius, cornerRadius: cornerRadius)
    }

    func updateNSView(_ view: BackdropBlurView, context: Context) {}
}
