// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension QRCodeViewModel {
    /// The code with the artwork of Deck's icon in the middle, without the plate of the icon. Whole dots make
    /// room for it, so it stands in the code and not on top of it.
    static func addingIcon(to code: CGImage, moduleSize: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: code.width, height: code.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let size = CGSize(width: code.width, height: code.height)
        context.draw(code, in: CGRect(origin: .zero, size: size))

        // About a twentieth of the code, of which a quarter may be missing. The number of dots of a code is odd.
        let modules = code.width / moduleSize
        let room = Int(Double(modules) * 0.24) / 2 * 2 + 1
        let side = CGFloat(room * moduleSize)
        let area = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(area)
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
              let artwork = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        context.interpolationQuality = .high
        context.draw(artwork, in: area.insetBy(dx: CGFloat(moduleSize) * 0.8, dy: CGFloat(moduleSize) * 0.8))
        return context.makeImage()
    }
}
