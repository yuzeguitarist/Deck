// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Blurs what lies behind it more and more towards one edge, and adds no colour. The radius itself grows
/// from nothing, so there is no line where the blur begins, as there is when an even blur fades in. It grows by
/// the same factor over every part of the way, since the eye judges blur by its ratio: a radius that grows
/// evenly takes a text from sharp to gone within a few points.
struct ProgressiveBlur: NSViewRepresentable {
    let edge: Edge

    func makeNSView(context: Context) -> NSView {
        ProgressiveBlurView(edge: edge)
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private final class ProgressiveBlurView: NSView {
    private let edge: Edge
    private var backdrop: CALayer?
    /// From the edge to where the blur begins.
    private var length: CGFloat = 0

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let length = isAcross ? bounds.width : bounds.height
        if length != self.length {
            self.length = length
            backdrop?.removeFromSuperlayer()
            backdrop = mask().flatMap { BackdropLayer.make(.variableBlur, radius: Self.radius, mask: $0) }
            backdrop.map { layer?.addSublayer($0) }
            updateScale()
        }
        backdrop?.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    /// The part that is hardly blurred stays as sharp as what is beside it.
    private func updateScale() {
        backdrop?.setValue(window?.backingScaleFactor ?? 1, forKey: "scale")
    }

    private var isAcross: Bool { edge == .leading || edge == .trailing }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Enough that a line of text cannot be read any more. A larger radius carries the grey of a text into the
    /// empty margins beside it within a few points, which draws a line across a white page.
    private static let radius: CGFloat = 6
    /// The largest radius in points that nobody notices on text.
    private static let unseenRadius: CGFloat = 0.3
    /// The blur grows over two lines of text, or over most of its length where it is short. From there to the edge
    /// it is even, and what stands on the blur stands there.
    private static let way: CGFloat = 51
    private static let longestShare: CGFloat = 0.75

    /// The share of the radius, as alpha: from the first that shows to all of it.
    private func mask() -> CGImage? {
        guard length > 0 else { return nil }
        let steps = 256
        let growth = Self.radius / Self.unseenRadius
        let share = min(Self.longestShare, Self.way / length)
        // From the left or from the top. Black, with the alpha of the step.
        let pixels = (0..<steps).flatMap { step -> [UInt8] in
            let way = (CGFloat(step) + 0.5) / CGFloat(steps)
            let place = min(1, (edge == .trailing || edge == .bottom ? way : 1 - way) / share)
            return [0, 0, 0, UInt8(((pow(growth, place) - 1) / (growth - 1) * 255).rounded())]
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: isAcross ? steps : 1, height: isAcross ? 1 : steps, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: isAcross ? steps * 4 : 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
