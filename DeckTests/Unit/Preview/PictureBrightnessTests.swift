// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

@Suite("Brightness behind a control on a picture")
struct PictureBrightnessTests {
    /// Black above, white below, or clear.
    private func picture(top: CGFloat, bottom: CGFloat, alpha: CGFloat = 1) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for (gray, y) in [(bottom, 0), (top, 50)] {
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: alpha))
            context.fill(CGRect(x: 0, y: y, width: 200, height: 50))
        }
        return try #require(context.makeImage())
    }

    private let frame = CGRect(x: 20, y: 10, width: 400, height: 200)

    @Test("The part under the control counts, not the rest of the picture")
    func partCounts() throws {
        let picture = try picture(top: 0, bottom: 1)
        let above = try #require(PictureBrightness.average(in: CGRect(x: 300, y: 20, width: 96, height: 28), of: [(picture, frame)], over: 0.5))
        let below = try #require(PictureBrightness.average(in: CGRect(x: 300, y: 150, width: 96, height: 28), of: [(picture, frame)], over: 0.5))
        #expect(above < 0.02)
        #expect(below > 0.98)
    }

    @Test("Beside the picture the background counts")
    func besideThePicture() throws {
        let picture = try picture(top: 0, bottom: 0)
        let beside = try #require(PictureBrightness.average(in: CGRect(x: 500, y: 20, width: 96, height: 28), of: [(picture, frame)], over: 0.9))
        #expect(abs(beside - 0.9) < 0.01)
    }

    @Test("Half on the picture is the mean of both")
    func halfOnThePicture() throws {
        let picture = try picture(top: 0, bottom: 0)
        let half = try #require(PictureBrightness.average(in: CGRect(x: 372, y: 20, width: 96, height: 28), of: [(picture, frame)], over: 1))
        #expect(abs(half - 0.5) < 0.03)
    }

    @Test("The background shows through a clear picture")
    func clearPicture() throws {
        let picture = try picture(top: 0, bottom: 0, alpha: 0)
        let through = try #require(PictureBrightness.average(in: CGRect(x: 300, y: 20, width: 96, height: 28), of: [(picture, frame)], over: 0.2))
        #expect(abs(through - 0.2) < 0.01)
    }

    @Test("Two pages and the gap between them count by their share")
    func severalPictures() throws {
        let (dark, light) = (try picture(top: 0, bottom: 0), try picture(top: 1, bottom: 1))
        let pages = [(dark, CGRect(x: 0, y: 0, width: 100, height: 40)), (light, CGRect(x: 0, y: 60, width: 100, height: 40))]
        let mean = try #require(PictureBrightness.average(in: CGRect(x: 0, y: 0, width: 100, height: 100), of: pages, over: 0.5))
        #expect(abs(mean - 0.5) < 0.03)
    }

    @Test("Without a place for the control there is no answer")
    func noPlace() {
        #expect(PictureBrightness.average(in: .zero, of: [], over: 1) == nil)
    }
}
