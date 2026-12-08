// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Renders the background of the disk image window, so that packaging needs neither the font nor a
// drawing tool.
//
//     swift scripts/release/dmg/render.swift <CueFlip Serif variable font file>
//
// Writes background.tiff next to this file: the picture at 1x and at 2x, which Finder picks from by
// display. Sizes are points of the window's content, measured from its top left corner; layout.json
// holds those that Finder needs too. CueFlip Serif is proprietary and is not part of this repository.

import AppKit

struct Layout: Decodable {
    struct Point: Decodable { var x: CGFloat, y: CGFloat }
    struct Size: Decodable { var width: CGFloat, height: CGFloat }
    var background: Size
    var app: Point
    var applications: Point
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let root = folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2,
      let fontData = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])),
      let fontDescriptor = (CTFontManagerCreateFontDescriptorsFromData(fontData as CFData) as? [CTFontDescriptor])?.first else {
    fail("usage: swift scripts/release/dmg/render.swift <CueFlip Serif variable font file>")
}
let layout = try JSONDecoder().decode(Layout.self, from: Data(contentsOf: folder.appending(path: "layout.json")))
let size = CGSize(width: layout.background.width, height: layout.background.height)

guard let painting = NSImage(contentsOf: root.appending(path: "press/sources/alaskan-coast-range.jpg"))?
    .cgImage(forProposedRect: nil, context: nil, hints: nil)?
    // The part of the painting the window shows, in its own pixels.
    .cropping(to: CGRect(x: 1077, y: 97, width: 2268, height: 1858)) else {
    fail("press/sources/alaskan-coast-range.jpg is missing")
}

// MARK: - Lettering

/// A line's outline with its baseline at the origin, centred on x = 0 by its ink.
func outline(_ text: String, size: CGFloat, weight: CGFloat, tracking: CGFloat) -> CGPath {
    let variation = [kCTFontVariationAttribute: [0x77676874 /* wght */: weight]] as CFDictionary
    let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(fontDescriptor, variation), size, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(
        string: text, attributes: [.font: font, .tracking: tracking * size]
    ))
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &positions)
        for (glyph, position) in zip(glyphs, positions) {
            guard glyph != 0 else { fail("CueFlip Serif lacks a character of “\(text)”") }
            guard let shape = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
            path.addPath(shape, transform: CGAffineTransform(translationX: position.x, y: position.y))
        }
    }
    var centre = CGAffineTransform(translationX: -path.boundingBoxOfPath.midX, y: 0)
    return path.copy(using: &centre)!
}

/// An arrow centred on the origin, its tip at the right end, with the contrast of the letters: the
/// shaft has the width of their thin strokes, and the head swells to the width of their stems.
func arrow(length: CGFloat, height: CGFloat, thin: CGFloat, thick: CGFloat) -> CGPath {
    let (tip, top, half) = (length / 2, height / 2, thin / 2)
    let back = tip - height * 0.46
    // Where the inside of the head meets the shaft.
    let joint = tip - thin * 2.6
    let path = CGMutablePath()
    path.move(to: CGPoint(x: -length / 2, y: -half))
    path.addLine(to: CGPoint(x: -length / 2, y: half))
    path.addLine(to: CGPoint(x: joint, y: half))
    path.addCurve(
        to: CGPoint(x: back - thick, y: top),
        control1: CGPoint(x: joint - height * 0.15, y: half + height * 0.09),
        control2: CGPoint(x: back - thick * 0.8, y: top - height * 0.24)
    )
    path.addLine(to: CGPoint(x: back, y: top))
    path.addCurve(
        to: CGPoint(x: tip, y: 0),
        control1: CGPoint(x: back + height * 0.06, y: top - height * 0.24),
        control2: CGPoint(x: tip - height * 0.2, y: height * 0.07)
    )
    path.addCurve(
        to: CGPoint(x: back, y: -top),
        control1: CGPoint(x: tip - height * 0.2, y: -height * 0.07),
        control2: CGPoint(x: back + height * 0.06, y: -top + height * 0.24)
    )
    path.addLine(to: CGPoint(x: back - thick, y: -top))
    path.addCurve(
        to: CGPoint(x: joint, y: -half),
        control1: CGPoint(x: back - thick * 0.8, y: -top + height * 0.24),
        control2: CGPoint(x: joint - height * 0.15, y: -half - height * 0.09)
    )
    path.closeSubpath()
    return path
}

/// Everything that is drawn in white, in points with y pointing down.
func lettering() -> CGPath {
    let path = CGMutablePath()
    func place(_ shape: CGPath, x: CGFloat, y: CGFloat) {
        path.addPath(shape, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: y))
    }
    let middle = size.width / 2
    place(outline("Install", size: 92, weight: 400, tracking: -0.012), x: middle, y: 128)
    place(outline("Deck", size: 92, weight: 400, tracking: -0.012), x: middle, y: 210)
    place(arrow(length: 108, height: 64, thin: 4, thick: 9.5), x: (layout.app.x + layout.applications.x) / 2, y: layout.app.y)
    place(outline("Copyright © 2024–2026 Yuze Pan. All rights reserved.", size: 15, weight: 430, tracking: 0.01), x: middle, y: 642)
    place(outline("All content and assets are property of their respective owners.", size: 15, weight: 430, tracking: 0.01), x: middle, y: 664)
    return path
}

// MARK: - Picture

func haze(in context: CGContext, around centre: CGPoint, width: CGFloat, height: CGFloat) {
    let colors = [0.17, 0.14, 0.05, 0].map { CGColor(srgbRed: 0.93, green: 0.88, blue: 0.82, alpha: $0) }
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: [0, 0.35, 0.7, 1])!
    context.saveGState()
    context.translateBy(x: centre.x, y: centre.y)
    context.scaleBy(x: width / height, y: 1)
    context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: height / 2, options: [])
    context.restoreGState()
}

func picture(scale: CGFloat) -> CGImage {
    let context = CGContext(
        data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.interpolationQuality = .high
    context.draw(painting, in: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
    context.translateBy(x: 0, y: size.height * scale)
    context.scaleBy(x: scale, y: -scale)
    // Finder writes the names under the icons itself. The right one falls on the dark mountain; a
    // breath of haze gives black and white text the same contrast there.
    haze(in: context, around: CGPoint(x: layout.applications.x, y: layout.applications.y + 77), width: 280, height: 96)
    // A wide, faint shadow keeps thin strokes readable where the painting is light.
    context.setShadow(offset: .zero, blur: 26 * scale, color: CGColor(srgbRed: 0.16, green: 0.13, blue: 0.17, alpha: 0.5))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.addPath(lettering())
    context.fillPath()
    return context.makeImage()!
}

let output = folder.appending(path: "background.tiff")
guard let destination = CGImageDestinationCreateWithURL(output as CFURL, "public.tiff" as CFString, 2, nil) else {
    fail("cannot write \(output.path)")
}
for scale in [1, 2] as [CGFloat] {
    CGImageDestinationAddImage(destination, picture(scale: scale), [
        kCGImagePropertyDPIWidth: 72 * scale,
        kCGImagePropertyDPIHeight: 72 * scale,
        kCGImageDestinationLossyCompressionQuality: 0.9,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 7 /* JPEG */],
    ] as CFDictionary)
}
guard CGImageDestinationFinalize(destination) else { fail("cannot write \(output.path)") }
print("wrote \(output.path)")
