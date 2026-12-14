// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

/// The symbol in the menu bar. A copy makes it bounce the way the system bounces symbols. That bounce was
/// filmed once, frame by frame, into StatusBarBounce-1x.ink and -2x.ink; Core Animation shows the frames in
/// the window server, in the colour of the menu bar. Deck draws nothing for it and keeps nothing afterwards.
final class StatusBarIcon: NSView {
    static let name = "document.on.clipboard"
    static let pointSize: CGFloat = 12
    /// Frames per second of the film.
    private static let rate = 120.0

    /// Paused, the layer behind is fainter.
    var isPaused = false {
        didSet { if isPaused != oldValue { needsDisplay = true } }
    }

    /// Static warm-orange dot shown ONLY while Paste Stack is actively collecting (zero idle redraws).
    var isPasteStackActive = false {
        didSet {
            guard isPasteStackActive != oldValue else { return }
            pasteStackDot.isHidden = !isPasteStackActive
        }
    }

    private let still = CALayer()
    /// The colour of the symbol, cut out by the frames while it bounces.
    private let ink = CALayer()
    private let frames = CALayer()
    private let pasteStackDot = CALayer()

    private static let sharedGrayColorSpace = CGColorSpaceCreateDeviceGray()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for layer in [still, ink, frames, pasteStackDot] {
            layer.actions = ["contents": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        }
        ink.mask = frames
        ink.isHidden = true
        pasteStackDot.cornerRadius = 2.25
        pasteStackDot.frame = CGRect(x: 16.0, y: 2.5, width: 4.5, height: 4.5)
        pasteStackDot.isHidden = true
        updatePasteStackDotColor()
        layer?.addSublayer(still)
        layer?.addSublayer(ink)
        layer?.addSublayer(pasteStackDot)
        needsDisplay = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    override func updateLayer() {
        var picture: CGImage?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            picture = Self.draw(size: bounds.size, scale: scale, isPaused: isPaused)
        }
        for layer in [still, ink, frames] {
            layer.frame = bounds
            layer.contentsScale = scale
        }
        pasteStackDot.contentsScale = scale
        updatePasteStackDotColor()
        still.contents = picture
    }

    private func updatePasteStackDotColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = isDark
            ? NSColor(srgbRed: 1.0, green: 0.624, blue: 0.039, alpha: 1.0) // #FF9F0A
            : NSColor(srgbRed: 0.851, green: 0.384, blue: 0.0, alpha: 1.0) // #D96200 (WCAG contrast on Light menu bar)
        pasteStackDot.backgroundColor = color.cgColor
    }

    func bounce() {
        guard !isPaused, ink.isHidden, window != nil else { return }
        let film = Self.film(scale: scale)
        guard let last = film.last else { return }
        var colour: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance { colour = NSColor.labelColor.cgColor }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self else { return }
            self.still.isHidden = false
            self.ink.isHidden = true
            self.frames.contents = nil
        }
        ink.backgroundColor = colour
        // The last frame is the symbol at rest, which stays until the picture of it is back.
        frames.contents = last
        still.isHidden = true
        ink.isHidden = false
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = film
        animation.calculationMode = .discrete
        animation.duration = Double(film.count) / Self.rate
        frames.add(animation, forKey: "bounce")
        CATransaction.commit()
    }

    static func purgeCachedFilms() {}

    /// The film for the screen's scale. A frame is a square of bytes, row by row from the top, each byte the
    /// ink of one pixel; the frames follow each other, 120 a second.
    private static func film(scale: CGFloat) -> [CGImage] {
        let isRetina = scale > 1
        let side = isRetina ? 44 : 22
        guard let url = Bundle.main.url(forResource: isRetina ? "StatusBarBounce-2x" : "StatusBarBounce-1x", withExtension: "ink"),
              let mapped = try? NSData(contentsOf: url, options: .alwaysMapped) else { return [] }
        let frameBytes = side * side
        let count = mapped.length / frameBytes
        guard count > 0 else { return [] }

        let base = mapped.bytes
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)
        var images: [CGImage] = []
        images.reserveCapacity(count)
        for index in 0..<count {
            let slice = NSData(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: index * frameBytes)),
                length: frameBytes,
                deallocator: { _, _ in
                    // Keep the memory-mapped backing file alive until this frame is released.
                    withExtendedLifetime(mapped) {}
                }
            )
            guard let provider = CGDataProvider(data: slice as CFData),
                  let image = CGImage(
                      width: side,
                      height: side,
                      bitsPerComponent: 8,
                      bitsPerPixel: 8,
                      bytesPerRow: side,
                      space: sharedGrayColorSpace,
                      bitmapInfo: bitmapInfo,
                      provider: provider,
                      decode: nil,
                      shouldInterpolate: false,
                      intent: .defaultIntent
                  ) else {
                continue
            }
            images.append(image)
        }
        return images
    }

    /// The symbol at rest, as SwiftUI draws it: centred by its exact width on a whole pixel, in the label
    /// colour. It is drawn opaque and faded once, because a translucent colour would take its opacity twice.
    static func draw(size: CGSize, scale: CGFloat, isPaused: Bool) -> CGImage? {
        guard let label = NSColor.labelColor.usingColorSpace(.sRGB),
              let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let opaque = label.withAlphaComponent(1)
        let colours = isPaused ? NSImage.SymbolConfiguration(hierarchicalColor: opaque) : .init(paletteColors: [opaque])
        guard let image = symbol.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium).applying(colours)
        ), let context = CGContext(
            data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let layout = CGSize(width: image.alignmentRect.width, height: image.size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(
            x: ((size.width - layout.width) / 2 * scale).rounded() / scale,
            y: ((size.height - layout.height) / 2 * scale).rounded() / scale,
            width: image.size.width, height: image.size.height
        ), from: .zero, operation: .sourceOver, fraction: label.alphaComponent)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
