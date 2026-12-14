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

    @Test("Bottom-anchored upward growth keeps origin.y constant from Ready through 50 items")
    func upwardGrowthBottomAnchorStability() {
        let anchor = PasteQueueHUDPlacement.defaultOrigin(
            for: PasteQueueHUDMetrics.size(for: .emptyReady),
            on: main
        )
        #expect(anchor == CGPoint(x: 1512 - 316 - 20, y: 20))

        let states: [PasteQueueHUDDisplayState] = [
            .emptyReady,
            .items(count: 1),
            .items(count: 3),
            .items(count: 6),
            .items(count: 7),
            .items(count: 50),
            .completedDone
        ]

        for state in states {
            let rect = PasteQueueHUDPlacement.frame(for: state, anchoredAt: anchor, on: [main, left])
            #expect(rect.origin == anchor)
            #expect(rect.size == PasteQueueHUDMetrics.size(for: state))
            #expect(main.contains(rect))
        }
    }

    @Test("Top-edge upward growth clamps below menu bar and restores anchor on shrink")
    func topEdgeClampingAndShrinkRestoration() {
        // User parked a 1-item (102pt) HUD flush against the top edge of `main` (maxY = 949).
        let oneItemHeight = PasteQueueHUDMetrics.height(for: .items(count: 1))
        let maxScrollHeight = PasteQueueHUDMetrics.height(for: .items(count: 7))
        let topAnchor = CGPoint(x: 1512 - 316 - 20, y: 949 - oneItemHeight)

        let oneItem = PasteQueueHUDPlacement.frame(for: .items(count: 1), anchoredAt: topAnchor, on: [main])
        #expect(oneItem.origin == topAnchor)
        #expect(oneItem.maxY == main.maxY)

        // Growing to 7 items (294pt) shifts origin.y downward so header never clips above menu bar.
        let sevenItems = PasteQueueHUDPlacement.frame(for: .items(count: 7), anchoredAt: topAnchor, on: [main])
        #expect(sevenItems.maxY == main.maxY)
        #expect(sevenItems.origin.y == main.maxY - maxScrollHeight)
        #expect(main.contains(sevenItems))

        // 8 and 9 items keep bit-for-bit identical origin at top edge (PasteQueueCheck invariant).
        let eightItems = PasteQueueHUDPlacement.frame(for: .items(count: 8), anchoredAt: topAnchor, on: [main])
        let nineItems = PasteQueueHUDPlacement.frame(for: .items(count: 9), anchoredAt: topAnchor, on: [main])
        #expect(eightItems.origin == sevenItems.origin)
        #expect(nineItems.origin == sevenItems.origin)

        // Shrinking back to 1 item restores the user's preferred top anchor seamlessly.
        let shrunk = PasteQueueHUDPlacement.frame(for: .items(count: 1), anchoredAt: topAnchor, on: [main])
        #expect(shrunk.origin == topAnchor)
    }

    @Test("Multi-monitor clamping keeps upward-growing HUD inside secondary display")
    func multiMonitorUpwardGrowth() {
        let oneItemHeight = PasteQueueHUDMetrics.height(for: .items(count: 1))
        let secondaryTopAnchor = CGPoint(x: -1920 + 20, y: left.maxY - oneItemHeight)
        let grown = PasteQueueHUDPlacement.frame(for: .items(count: 6), anchoredAt: secondaryTopAnchor, on: [main, left])
        #expect(left.contains(grown))
        #expect(grown.maxY == left.maxY)
        #expect(grown.origin.x == secondaryTopAnchor.x)
    }

    @Test("Vertically stacked monitors keep upward-growing HUD on the lower display")
    func verticallyStackedMonitorsStayOnLowerDisplay() {
        let lower = CGRect(x: 0, y: 0, width: 1440, height: 800)
        let upper = CGRect(x: 0, y: 800, width: 1440, height: 800)
        let anchor = CGPoint(x: 680, y: 698) // 102pt below top of lower display (exact 1-row fit)

        let oneRow = PasteQueueHUDPlacement.frame(for: .items(count: 1), anchoredAt: anchor, on: [lower, upper])
        #expect(oneRow.origin == anchor)
        #expect(lower.contains(oneRow))

        let sevenRows = PasteQueueHUDPlacement.frame(for: .items(count: 7), anchoredAt: anchor, on: [lower, upper])
        #expect(lower.contains(sevenRows))
        #expect(sevenRows.origin == CGPoint(x: 680, y: 800 - PasteQueueHUDMetrics.height(for: .items(count: 7))))
        #expect(sevenRows.maxY == lower.maxY)
    }
}
