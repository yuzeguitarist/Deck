// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// The part of an app icon that is drawn on. Icon files leave a margin for the icon's shadow, so an icon
/// placed by its file is smaller than its place, and its corners lie elsewhere.
struct AppIconShape {
    /// Where the icon itself is, in a picture one point wide and high.
    let visibleRect: CGRect
    /// Whether it is the rounded square of the system. Older icons can have any shape.
    let isTile: Bool

    private static let full = AppIconShape(visibleRect: CGRect(x: 0, y: 0, width: 1, height: 1), isTile: false)
    private static var known: [String: AppIconShape] = [:]

    /// The shape of `icon`, the icon of the app at `path`.
    static func of(_ icon: CGImage, at path: String) -> AppIconShape {
        if let shape = known[path] { return shape }
        let shape = read(icon) ?? full
        if known.count >= 256 { known.removeAll() }
        known[path] = shape
        return shape
    }

    private static func read(_ icon: CGImage) -> AppIconShape? {
        let side = 64
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return nil }
        context.draw(icon, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let alpha = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // More than its shadow, which is much fainter.
        func isDrawn(_ x: Int, _ y: Int) -> Bool { alpha[y * side + x] > 200 }

        let middle = side / 2
        guard let left = (0..<middle).first(where: { isDrawn($0, middle) }),
              let right = (middle..<side).last(where: { isDrawn($0, middle) }),
              let top = (0..<middle).first(where: { isDrawn(middle, $0) }),
              let bottom = (middle..<side).last(where: { isDrawn(middle, $0) }) else { return nil }
        let (width, height) = (right - left + 1, bottom - top + 1)
        // A rounded square reaches nearly into its corners; a circle or a free shape does not.
        let step = max(1, Int((Double(width) * 0.12).rounded()))
        let isTile = abs(width - height) <= 2 && width * 10 >= side * 7
            && isDrawn(left + step, top + step) && isDrawn(right - step, top + step)
            && isDrawn(left + step, bottom - step) && isDrawn(right - step, bottom - step)
        guard isTile else { return nil }
        let unit = 1 / CGFloat(side)
        return AppIconShape(
            visibleRect: CGRect(x: CGFloat(left) * unit, y: CGFloat(top) * unit, width: CGFloat(width) * unit, height: CGFloat(height) * unit),
            isTile: true
        )
    }
}
