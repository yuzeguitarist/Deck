// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

nonisolated enum PictureBrightness {
    /// How light an area is on average, from 0 for black to 1 for white, where pictures lie over an even gray
    /// background. The area and the frames of the pictures count from the same top left corner.
    static func average(in area: CGRect, of pictures: [(image: CGImage, frame: CGRect)], over background: CGFloat) -> Double? {
        let width = 32, height = 8
        guard !area.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(srgbRed: background, green: background, blue: background, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        context.interpolationQuality = .medium
        context.scaleBy(x: CGFloat(width) / area.width, y: CGFloat(height) / area.height)
        for (image, frame) in pictures {
            let covered = area.intersection(frame)
            guard !covered.isEmpty else { continue }
            // Only the pixels in the area are read, however large the picture is.
            let pixels = CGSize(width: CGFloat(image.width) / frame.width, height: CGFloat(image.height) / frame.height)
            let part = CGRect(
                x: (covered.minX - frame.minX) * pixels.width, y: (covered.minY - frame.minY) * pixels.height,
                width: covered.width * pixels.width, height: covered.height * pixels.height
            )
            guard let cut = image.cropping(to: part) else { continue }
            context.draw(cut, in: CGRect(
                x: covered.minX - area.minX, y: area.maxY - covered.maxY, width: covered.width, height: covered.height
            ))
        }
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // The weights of Rec. 709 for red, green and blue.
        let sum = (0..<width * height).reduce(0.0) { sum, pixel in
            sum + 0.2126 * Double(bytes[pixel * 4]) + 0.7152 * Double(bytes[pixel * 4 + 1]) + 0.0722 * Double(bytes[pixel * 4 + 2])
        }
        return sum / Double(width * height) / 255
    }
}
