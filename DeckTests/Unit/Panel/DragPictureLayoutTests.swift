// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

@Suite("Picture of a dragged card")
struct DragPictureLayoutTests {
    private struct Hold: CustomStringConvertible {
        var size: CGSize
        var grip: CGPoint
        var pointer: CGPoint
        var layout: DragPictureLayout { DragPictureLayout(size: size, grip: grip) }
        var description: String { "\(size) held at \(grip), pointer at \(pointer)" }

        func card(isAway: Bool) -> CGRect {
            let placement = layout.placement(at: pointer, isAway: isAway)
            return placement.card.offsetBy(dx: placement.frame.minX, dy: placement.frame.minY)
        }
    }

    /// Cards and rows of many sizes, taken anywhere, edges and corners included.
    private static let holds: [Hold] = {
        var random = SystemRandomNumberGenerator()
        let sizes = [CGSize(width: 200, height: 200), CGSize(width: 315, height: 315), CGSize(width: 364, height: 72), CGSize(width: 364, height: 34)]
        let edges: [CGFloat] = [0, 0.5, 1]
        return sizes.flatMap { size in
            (edges.flatMap { x in edges.map { (x, $0) } } + (0..<40).map { _ in (.random(in: 0...1, using: &random), .random(in: 0...1, using: &random)) })
                .map { part in
                    Hold(
                        size: size, grip: CGPoint(x: part.0 * size.width, y: part.1 * size.height),
                        pointer: CGPoint(x: .random(in: -2000...2000, using: &random), y: .random(in: -1000...1000, using: &random))
                    )
                }
        }
    }()

    private func isNear(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }

    @Test("Over its place the card lies under the pointer as it was taken")
    func atHome() {
        for hold in Self.holds {
            let card = hold.card(isAway: false)
            #expect(isNear(card.width, hold.size.width) && isNear(card.height, hold.size.height), "\(hold)")
            #expect(isNear(hold.pointer.x - card.minX, hold.grip.x) && isNear(hold.pointer.y - card.minY, hold.grip.y), "\(hold)")
        }
    }

    @Test("Away from its place the smaller card leaves the pointer free")
    func away() {
        for hold in Self.holds {
            let card = hold.card(isAway: true)
            #expect(card.width < hold.size.width && isNear(card.width / card.height, hold.size.width / hold.size.height), "\(hold)")
            #expect(isNear(hold.pointer.y, card.maxY), "\(hold)")
            #expect(card.minX <= hold.pointer.x + 0.001 && hold.pointer.x <= card.maxX + 0.001, "\(hold)")
        }
    }

    @Test("The pointer is at the same relative point of both pictures, which hold the whole card")
    func samePoint() {
        for hold in Self.holds {
            let placements = [false, true].map { hold.layout.placement(at: hold.pointer, isAway: $0) }
            let points = placements.map {
                CGPoint(x: (hold.pointer.x - $0.frame.minX) / $0.frame.width, y: (hold.pointer.y - $0.frame.minY) / $0.frame.height)
            }
            #expect(isNear(points[0].x, points[1].x) && isNear(points[0].y, points[1].y), "\(hold)")
            for placement in placements {
                let bounds = CGRect(origin: .zero, size: placement.frame.size).insetBy(dx: -0.001, dy: -0.001)
                #expect(bounds.contains(placement.card), "\(hold)")
            }
        }
    }
}
