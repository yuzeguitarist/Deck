import Foundation
import Testing

@Suite("A row that is pushed sideways")
struct AIChatSlideTests {
    private func slide(width: Double, room: Double = 600) -> AIChatSlide {
        var slide = AIChatSlide()
        slide.fit(width, in: room)
        slide.hold()
        return slide
    }

    @Test("Follows the fingers one to one between its ends")
    func follows() {
        var slide = slide(width: 900)
        for _ in 0..<10 { slide.push(by: 12, in: 1.0 / 60) }
        #expect(abs(slide.offset - 120) < 0.001)
        slide.release()
        #expect(!slide.isSwinging, "there is nothing to swing back to")
    }

    @Test("Resists beyond its ends and never leaves its room", arguments: [-1.0, 1.0])
    func resists(direction: Double) {
        var slide = slide(width: 300)
        var last = 0.0
        for step in 1...200 {
            slide.push(by: direction * 20, in: 1.0 / 60)
            #expect(abs(slide.offset) > last, "it follows, if only a little")
            #expect(abs(slide.offset) < Double(step) * 20)
            last = abs(slide.offset)
        }
        #expect(last < 600)
    }

    @Test("Swings back without a stop on the way, and only a little past its end", arguments: [1.0 / 120, 1.0 / 60])
    func swings(step: TimeInterval) {
        var slide = slide(width: 300)
        for _ in 0..<8 { slide.push(by: 25, in: 1.0 / 60) }
        let pushed = slide.offset
        slide.release()
        #expect(slide.isSwinging)
        var offsets = [pushed]
        while slide.advance(by: step), offsets.count < 400 { offsets.append(slide.offset) }
        #expect(slide.offset == 0 && !slide.isSwinging)
        #expect(Double(offsets.count) * step < 0.9)
        // It goes on with the speed of the fingers, turns once and comes back ever slower.
        #expect(offsets[1] > pushed)
        let turn = offsets.firstIndex(of: offsets.max() ?? 0) ?? 0
        #expect(Double(turn) * step < 0.12)
        #expect((offsets.min() ?? 0) > -pushed * 0.08)
        let way = offsets[turn...].prefix { $0 > 1 }
        for (one, next) in zip(way, way.dropFirst()) { #expect(next < one) }
    }

    @Test("Held still before it is let go, it comes back straight away")
    func rests() {
        var slide = slide(width: 300)
        for _ in 0..<8 { slide.push(by: 25, in: 1.0 / 60) }
        slide.release(after: 0.3)
        let pushed = slide.offset
        _ = slide.advance(by: 1.0 / 60)
        #expect(slide.offset < pushed)
    }

    @Test("Can be taken hold of while it swings, without a jump")
    func holds() {
        var slide = slide(width: 300)
        for _ in 0..<8 { slide.push(by: 25, in: 1.0 / 60) }
        slide.release()
        for _ in 0..<6 { _ = slide.advance(by: 1.0 / 60) }
        let before = slide.offset
        slide.hold()
        slide.push(by: 0, in: 1.0 / 60)
        #expect(abs(slide.offset - before) < 0.001)
        #expect(!slide.isSwinging)
    }

    @Test("Comes back when what was in sight is taken away")
    func fits() {
        var slide = slide(width: 1_000)
        slide.push(by: 400, in: 1.0 / 60)
        slide.fit(700, in: 600)
        slide.release()
        #expect(slide.isSwinging)
        while slide.advance(by: 1.0 / 60) {}
        #expect(slide.offset == 100)
    }
}
