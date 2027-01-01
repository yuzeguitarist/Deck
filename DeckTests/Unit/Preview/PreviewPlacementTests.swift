// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

@Suite("Place of a preview beside a window")
nonisolated struct PreviewPlacementTests {
    private static let sizes = [CGSize(width: 480, height: 290), CGSize(width: 520, height: 440), CGSize(width: 640, height: 460)]
    /// The smallest Mac with large text, an ordinary one, and a display on its left that is higher.
    private static let desks: [[CGRect]] = [
        [CGRect(x: 0, y: 60, width: 1024, height: 570)],
        [CGRect(x: 0, y: 0, width: 1512, height: 949)],
        [CGRect(x: 0, y: 0, width: 1512, height: 949), CGRect(x: -2560, y: 200, width: 2560, height: 1415)]
    ]

    @Test("It is whole on the screen of the window and never over the window", arguments: desks, sizes)
    func anywhere(screens: [CGRect], size: CGSize) {
        for screen in screens {
            for height in stride(from: 40.0, through: 294, by: 34) {
                for x in stride(from: screen.minX, through: screen.maxX - 316, by: 24) {
                    for y in stride(from: screen.minY, through: screen.maxY - height, by: 24) {
                        let window = CGRect(x: x, y: y, width: 316, height: height)
                        let frame = PreviewPlacement.frame(for: size, beside: window, on: screens)
                        #expect(screen.insetBy(dx: PreviewPlacement.margin, dy: PreviewPlacement.margin).contains(frame))
                        #expect(!frame.intersects(window.insetBy(dx: -PreviewPlacement.gap + 0.01, dy: 0)))
                        #expect(frame.width <= size.width && frame.height <= size.height && frame.width > 300 && frame.height > 250)
                    }
                }
            }
        }
    }

    @Test("It has the size it would like wherever there is room", arguments: sizes)
    func wholeSize(size: CGSize) {
        let window = CGRect(x: 1176, y: 20, width: 316, height: 102)
        let frame = PreviewPlacement.frame(for: size, beside: window, on: Self.desks[1])
        #expect(frame == CGRect(x: 1166 - size.width, y: 8, width: size.width, height: size.height))
    }

    @Test("It stands on the side with more room, at the height of the window")
    func side() {
        let size = CGSize(width: 480, height: 290)
        let left = CGRect(x: 30, y: 400, width: 316, height: 102), right = CGRect(x: 1100, y: 400, width: 316, height: 102)
        #expect(PreviewPlacement.frame(for: size, beside: left, on: Self.desks[1]) == CGRect(x: 356, y: 306, width: 480, height: 290))
        #expect(PreviewPlacement.frame(for: size, beside: right, on: Self.desks[1]) == CGRect(x: 610, y: 306, width: 480, height: 290))
    }
}
