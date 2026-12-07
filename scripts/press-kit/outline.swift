// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Writes the lettering of the press kit as outlines, so that rendering does not need the font.
//
//     swift scripts/press-kit/outline.swift <CueFlip Serif font file>
//
// Writes press/sources/wordmark.svg and press/sources/tagline.svg. CueFlip Serif is proprietary and
// is not part of this repository.

import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
guard CommandLine.arguments.count == 2, let data = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])),
      let descriptor = (CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor])?.first else {
    print("usage: swift scripts/press-kit/outline.swift <CueFlip Serif font file>")
    exit(1)
}
let font = CTFontCreateWithFontDescriptor(descriptor, 1000, nil)

/// The line's outline with its baseline at y = 0, and its width without side bearings.
func outline(_ text: String, tracking: CGFloat) -> CGPath {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .tracking: tracking]))
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &positions)
        for (glyph, position) in zip(glyphs, positions) {
            guard let shape = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
            path.addPath(shape, transform: CGAffineTransform(translationX: position.x, y: position.y))
        }
    }
    return path
}

/// Centred lines, cropped to the letters. SVG's y axis points down.
func write(_ lines: [CGPath], leading: CGFloat, to name: String) throws {
    let all = CGMutablePath()
    for (index, line) in lines.enumerated() {
        let x = -line.boundingBoxOfPath.midX
        all.addPath(line, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: CGFloat(index) * leading))
    }
    let box = all.boundingBoxOfPath
    var d = ""
    func point(_ p: CGPoint) -> String { String(format: "%.1f %.1f", p.x - box.minX, p.y - box.minY) }
    all.applyWithBlock { element in
        let p = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: d += "M" + point(p[0])
        case .addLineToPoint: d += "L" + point(p[0])
        case .addQuadCurveToPoint: d += "Q" + [p[0], p[1]].map(point).joined(separator: " ")
        case .addCurveToPoint: d += "C" + [p[0], p[1], p[2]].map(point).joined(separator: " ")
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    let size = String(format: "%.1f %.1f", box.width, box.height)
    let (width, height) = (String(format: "%.1f", box.width), String(format: "%.1f", box.height))
    let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" viewBox=\"0 0 \(size)\"><path fill=\"#000000\" d=\"\(d)\"/></svg>\n"
    try svg.write(to: root.appending(path: "press/sources/\(name)"), atomically: true, encoding: .utf8)
}

try write([outline("Deck", tracking: 0)], leading: 0, to: "wordmark.svg")
try write([
    outline("The modern, native, privacy-first", tracking: -15), outline("clipboard manager for macOS.", tracking: -15),
], leading: 1200, to: "tagline.svg")
