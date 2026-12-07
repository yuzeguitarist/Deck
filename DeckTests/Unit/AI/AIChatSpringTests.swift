import CoreGraphics
import Foundation
import Testing

@Suite("Motion of the chat window")
struct AIChatSpringTests {
    private let bar = AIChatSpring.Place(frame: CGRect(x: 400, y: 200, width: 680, height: 56), center: 740, field: 56, text: CGPoint(x: 52, y: 17))
    private let conversation = AIChatSpring.Place(frame: CGRect(x: 300, y: 200, width: 880, height: 640), center: 740, field: 56, text: CGPoint(x: 52, y: 17))

    @Test("Is nearly there after a quarter of a second, arrives exactly and never goes past", arguments: [1.0 / 120, 1.0 / 60, 1.0 / 30])
    func arrives(step: TimeInterval) {
        var spring = AIChatSpring(from: bar, to: conversation)
        var time: TimeInterval = 0
        var height = bar.frame.height
        while !spring.advance(by: step), time < 1 {
            time += step
            let frame = spring.place.frame
            #expect(frame.height > height && frame.height < conversation.frame.height)
            // The edge the message field stands on does not move, and neither does its middle.
            #expect(frame.minY == bar.frame.minY)
            #expect(spring.place.center == bar.center)
            #expect(spring.place.field == bar.field && spring.place.text == bar.text)
            height = frame.height
            if time > 0.25 { #expect(height > conversation.frame.height * 0.92) }
        }
        #expect(spring.place == conversation)
        #expect(time < 0.65)
    }

    @Test("Frames do not depend on how often they are asked for")
    func isContinuous() {
        var coarse = AIChatSpring(from: bar, to: conversation)
        var fine = coarse
        for _ in 0..<5 { _ = coarse.advance(by: 1.0 / 60) }
        for _ in 0..<20 { _ = fine.advance(by: 1.0 / 240) }
        #expect(abs(coarse.place.frame.height - fine.place.frame.height) < 0.001)
    }

    @Test("A new target takes over without a jump")
    func bends() {
        var spring = AIChatSpring(from: bar, to: conversation)
        for _ in 0..<6 { _ = spring.advance(by: 1.0 / 60) }
        let before = spring.place.frame.height
        spring.target = bar
        _ = spring.advance(by: 1.0 / 600)
        #expect(spring.place.frame.height > before, "it still moves on before it turns")
        #expect(spring.place.frame.height < before + 6)
        for _ in 0..<60 where !spring.advance(by: 1.0 / 60) {}
        #expect(spring.place == bar)
    }

    @Test("A bar that gets another line is always as high as its field, and is there before the next key")
    func typing() {
        var taller = bar
        taller.frame.size.height = 92
        taller.field = 92
        taller.text = CGPoint(x: 20, y: 16)
        var spring = AIChatSpring(from: bar, to: taller, response: AIChatSpring.typing)
        var time: TimeInterval = 0
        while !spring.advance(by: 1.0 / 120), time < 1 {
            time += 1.0 / 120
            #expect(spring.place.frame.height == spring.place.field)
            if time > 0.12 { #expect(spring.place.field > 86) }
        }
        #expect(spring.place == taller)
        #expect(time < 0.35)
    }
}
