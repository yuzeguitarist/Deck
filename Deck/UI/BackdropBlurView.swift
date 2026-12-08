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
        // The system has this layer for its own materials only. Without it nothing is blurred.
        guard let type = NSClassFromString("CABackdropLayer") as? CALayer.Type, let blur = Self.filter(radius: radius) else { return }
        let backdrop = type.init()
        backdrop.filters = [blur]
        backdrop.cornerCurve = .continuous
        backdrop.masksToBounds = true
        layer?.addSublayer(backdrop)
        self.backdrop = backdrop
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    private static func filter(radius: CGFloat) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject else { return nil }
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        return filter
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
