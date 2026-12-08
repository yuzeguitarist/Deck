import CoreGraphics
import Testing

@Suite("Place of the paste queue's capsule")
struct PasteQueueHUDPlacementTests {
    private let size = CGSize(width: 280, height: 54)
    private let main = CGRect(x: 0, y: 0, width: 1512, height: 949)
    /// Left of the main screen and a little lower, so that places on it are negative.
    private let left = CGRect(x: -1920, y: -39, width: 1920, height: 1050)

    @Test("A place on a screen is kept", arguments: [
        CGPoint(x: 1161, y: 321), CGPoint(x: 0, y: 0), CGPoint(x: 1232, y: 895), CGPoint(x: -300, y: -19), CGPoint(x: -1920, y: 957)
    ])
    func kept(origin: CGPoint) {
        #expect(PasteQueueHUDPlacement.origin(closestTo: origin, size: size, on: [main, left]) == origin)
    }

    @Test("The capsule does not leave the screens", arguments: [
        (CGPoint(x: 5_000, y: 400), CGPoint(x: 1232, y: 400)),
        (CGPoint(x: 700, y: -500), CGPoint(x: 700, y: 0)),
        (CGPoint(x: -5_000, y: 5_000), CGPoint(x: -1920, y: 957))
    ])
    func staysOnScreen(origin: CGPoint, expected: CGPoint) {
        #expect(PasteQueueHUDPlacement.origin(closestTo: origin, size: size, on: [main, left]) == expected)
    }

    @Test("Between two screens it is whole on the closer one")
    func betweenScreens() {
        #expect(PasteQueueHUDPlacement.origin(closestTo: CGPoint(x: -100, y: 300), size: size, on: [main, left]).x == 0)
        #expect(PasteQueueHUDPlacement.origin(closestTo: CGPoint(x: -200, y: 300), size: size, on: [main, left]).x == -280)
    }

    @Test("When its screen is gone, it moves to one that is there")
    func screenGone() {
        #expect(PasteQueueHUDPlacement.origin(closestTo: CGPoint(x: -1_500, y: 600), size: size, on: [main]) == CGPoint(x: 0, y: 600))
        #expect(PasteQueueHUDPlacement.origin(closestTo: CGPoint(x: 10, y: 20), size: size, on: []) == CGPoint(x: 10, y: 20))
    }
}
