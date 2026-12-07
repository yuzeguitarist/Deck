import CoreGraphics
import Foundation
import Testing

@Suite("Place of the chat window")
struct AIChatPlacementTests {
    private let screen = CGRect(x: 0, y: 70, width: 1512, height: 875)
    private let small = CGRect(x: 0, y: 0, width: 640, height: 420)

    @Test("The conversation grows out of the bar without moving the message field")
    func growsUpwards() {
        let place = AIChatPlacement(in: screen)
        let bar = place.bar(height: 56, in: screen)
        let conversation = place.conversation(in: screen)
        #expect(bar.minY == conversation.minY)
        #expect(bar.midX == conversation.midX)
        #expect(bar.width == conversation.width)
        #expect(conversation.height > 400)
    }

    @Test("A wide conversation keeps the field in its middle")
    func wide() {
        let place = AIChatPlacement(anchor: CGPoint(x: 700, y: 200), size: CGSize(width: 1000, height: 500))
        #expect(place.bar(height: 56, in: screen).width == AIChatPlacement.barWidth)
        #expect(place.bar(height: 56, in: screen).midX == place.conversation(in: screen).midX)
    }

    @Test("Every frame is on the screen, wherever the window was left", arguments: [
        CGPoint(x: -4_000, y: -4_000), CGPoint(x: 0, y: 5_000), CGPoint(x: 1512, y: 940), CGPoint(x: 756, y: 800)
    ])
    func staysOnScreen(anchor: CGPoint) {
        for visible in [screen, small, screen.offsetBy(dx: -1512, dy: 300)] {
            for size in [CGSize(width: 680, height: 640), CGSize(width: 3_000, height: 3_000), .zero] {
                let place = AIChatPlacement(anchor: anchor, size: size)
                for frame in [place.bar(height: 220, in: visible), place.conversation(in: visible), place.withHistory(in: visible)] {
                    #expect(visible.contains(frame), "\(frame) in \(visible)")
                }
            }
        }
    }

    @Test("History opens beside the conversation, which stays in place while there is room")
    func history() {
        let place = AIChatPlacement(in: screen)
        let frame = place.withHistory(in: screen)
        #expect(frame.maxX == place.conversation(in: screen).maxX)
        #expect(frame.width == place.size.width + AIChatPlacement.historyWidth)

        let left = AIChatPlacement(anchor: CGPoint(x: 350, y: 200), size: place.size)
        #expect(left.withHistory(in: screen).minX == screen.minX + AIChatPlacement.margin)
        #expect(left.withHistory(in: screen).width == frame.width)
    }

    @Test("On a narrow screen the conversation gives up width, but not below what reads well")
    func historyOnNarrowScreen() {
        let narrow = CGRect(x: 0, y: 0, width: 1024, height: 700)
        let place = AIChatPlacement(anchor: CGPoint(x: 512, y: 100), size: CGSize(width: 900, height: 500))
        let frame = place.withHistory(in: narrow)
        #expect(frame.width == 1024 - AIChatPlacement.margin * 2)
        #expect(frame.width - AIChatPlacement.historyWidth > AIChatPlacement.barWidth)
    }

    @Test("Moving and resizing is remembered, and the history does not count")
    func follows() {
        var place = AIChatPlacement(in: screen)
        let moved = place.withHistory(in: screen).offsetBy(dx: 40, dy: 25)
        place.follow(moved, historyWidth: AIChatPlacement.historyWidth, isConversation: true)
        #expect(place.withHistory(in: screen) == moved)

        let size = place.size
        let bar = place.bar(height: 56, in: screen).offsetBy(dx: -100, dy: 10)
        place.follow(bar, historyWidth: 0, isConversation: false)
        #expect(place.bar(height: 56, in: screen) == bar)
        #expect(place.size == size)
    }

    // MARK: Edges

    @Test("A pulled edge moves and the others stay")
    func pulledEdges() {
        let visible = CGRect(x: 0, y: 0, width: 1_600, height: 1_000)
        let frame = CGRect(x: 400, y: 200, width: 700, height: 600)
        let wider = AIChatPlacement.pulled(frame, at: [.left, .top], by: CGSize(width: -50, height: 40), historyWidth: 0, in: visible)
        #expect(wider == CGRect(x: 350, y: 200, width: 750, height: 640))
        let smaller = AIChatPlacement.pulled(frame, at: [.right, .bottom], by: CGSize(width: -60, height: 80), historyWidth: 0, in: visible)
        #expect(smaller == CGRect(x: 400, y: 280, width: 640, height: 520))
    }

    @Test("The window stays on the screen and large enough for what is in it", arguments: [0, AIChatPlacement.historyWidth])
    func pulledTooFar(historyWidth: CGFloat) {
        let visible = CGRect(x: 0, y: 0, width: 1_600, height: 1_000)
        let frame = CGRect(x: 400, y: 200, width: 900, height: 600)
        let far = AIChatPlacement.pulled(frame, at: [.left, .bottom], by: CGSize(width: -9_000, height: -9_000), historyWidth: historyWidth, in: visible)
        #expect(far == CGRect(x: 8, y: 8, width: 1_292, height: 792))
        let small = AIChatPlacement.pulled(frame, at: [.right, .top], by: CGSize(width: -9_000, height: -9_000), historyWidth: historyWidth, in: visible)
        #expect(small == CGRect(origin: frame.origin, size: CGSize(width: AIChatPlacement.minimumSize.width + historyWidth, height: AIChatPlacement.minimumSize.height)))
    }
}
