import CoreGraphics
import Testing

/// Settings menus open beside their button, as wide as their content, and never leave the area they are given.
@Suite("Settings menu placement")
struct SettingsMenuLayoutTests {
    private let bounds = CGRect(x: 8, y: 8, width: 584, height: 512)
    private let gap: CGFloat = 4

    private func place(
        _ anchor: CGRect,
        _ content: CGSize,
        alignment: SettingsMenuLayout.Alignment = .leading,
        offset: CGFloat = 0
    ) -> SettingsMenuLayout.Placement {
        SettingsMenuLayout.place(anchor: anchor, content: content, bounds: bounds, gap: gap, alignment: alignment, offset: offset)
    }

    @Test("A menu that fits below its button opens below it")
    func opensBelow() {
        let anchor = CGRect(x: 100, y: 40, width: 120, height: 24)
        let placement = place(anchor, CGSize(width: 180, height: 200))
        #expect(placement.frame == CGRect(x: 100, y: 68, width: 180, height: 200))
        #expect(!placement.opensUpward)
        #expect(!placement.scrolls)
    }

    @Test("A menu that fits only above its button opens above it")
    func opensAbove() {
        let anchor = CGRect(x: 100, y: 400, width: 120, height: 24)
        let placement = place(anchor, CGSize(width: 180, height: 200))
        #expect(placement.frame == CGRect(x: 100, y: 196, width: 180, height: 200))
        #expect(placement.opensUpward)
        #expect(!placement.scrolls)
    }

    @Test("A menu too tall for either side is shown whole, over its button")
    func coversButtonWhenTallerThanEitherSide() {
        let anchor = CGRect(x: 100, y: 300, width: 120, height: 24)
        let placement = place(anchor, CGSize(width: 180, height: 400))
        #expect(placement.frame == CGRect(x: 100, y: bounds.minY, width: 180, height: 400))
        #expect(placement.frame.intersects(anchor))
        #expect(placement.opensUpward)
        #expect(!placement.scrolls)
    }

    @Test("A menu taller than the area fills it and scrolls")
    func scrollsWhenTallerThanArea() {
        let anchor = CGRect(x: 100, y: 300, width: 120, height: 24)
        let placement = place(anchor, CGSize(width: 180, height: 900))
        #expect(placement.frame.minY == bounds.minY)
        #expect(placement.frame.height == bounds.height)
        #expect(placement.scrolls)
    }

    @Test("The width follows the content and stays inside the area")
    func widthFollowsContent() {
        let anchor = CGRect(x: 500, y: 40, width: 60, height: 24)
        let narrow = place(anchor, CGSize(width: 150, height: 100))
        #expect(narrow.frame.width == 150)
        #expect(narrow.frame.maxX == bounds.maxX)

        let wide = place(anchor, CGSize(width: 900, height: 100))
        #expect(wide.frame.width == bounds.width)
        #expect(wide.frame.minX == bounds.minX)
    }

    @Test("A trailing menu lines its right edge up with the button's, less the offset")
    func trailingAlignment() {
        let anchor = CGRect(x: 400, y: 40, width: 28, height: 24)
        #expect(place(anchor, CGSize(width: 160, height: 80), alignment: .trailing).frame.maxX == anchor.maxX)
        #expect(place(anchor, CGSize(width: 160, height: 80), alignment: .trailing, offset: 6).frame.maxX == anchor.maxX - 6)
    }

    @Test("A leading offset moves the menu so its text lines up with the button's")
    func leadingOffset() {
        let anchor = CGRect(x: 200, y: 40, width: 100, height: 24)
        #expect(place(anchor, CGSize(width: 160, height: 80), offset: -6).frame.minX == anchor.minX - 6)
    }

    @Test("A button partly outside the area still gets a menu inside it")
    func anchorOutsideBounds() {
        let below = place(CGRect(x: 486, y: 700, width: 106, height: 24), CGSize(width: 106, height: 94))
        #expect(bounds.contains(below.frame))
        let above = place(CGRect(x: 20, y: -60, width: 106, height: 24), CGSize(width: 106, height: 94))
        #expect(bounds.contains(above.frame))
    }

    @Test("An empty area places nothing")
    func emptyBounds() {
        let placement = SettingsMenuLayout.place(
            anchor: CGRect(x: 0, y: 0, width: 10, height: 10),
            content: CGSize(width: 100, height: 100),
            bounds: CGRect(x: 4, y: 4, width: 0, height: 0),
            gap: gap,
            alignment: .leading
        )
        #expect(placement.frame.size == .zero)
    }

    @Test("Random buttons, menus and areas never give a menu outside the area")
    func neverLeavesBounds() {
        var random = SplitMix64(state: 0x5E77_1265)
        var failure: String?
        for _ in 0..<20_000 where failure == nil {
            let area = CGRect(
                x: .random(in: -50...50, using: &random),
                y: .random(in: -50...50, using: &random),
                width: .random(in: 1...1200, using: &random),
                height: .random(in: 1...1200, using: &random)
            )
            let anchor = CGRect(
                x: .random(in: -200...1400, using: &random),
                y: .random(in: -200...1400, using: &random),
                width: .random(in: 0...300, using: &random),
                height: .random(in: 0...60, using: &random)
            )
            let content = CGSize(width: .random(in: 1...1500, using: &random), height: .random(in: 1...1500, using: &random))
            let placement = SettingsMenuLayout.place(
                anchor: anchor,
                content: content,
                bounds: area,
                gap: .random(in: 0...8, using: &random),
                alignment: Bool.random(using: &random) ? .leading : .trailing,
                offset: .random(in: -24...24, using: &random)
            )
            let frame = placement.frame
            let tolerance: CGFloat = 0.0001
            let inside = frame.minX >= area.minX - tolerance && frame.maxX <= area.maxX + tolerance
                && frame.minY >= area.minY - tolerance && frame.maxY <= area.maxY + tolerance
            let sized = frame.width == min(content.width, area.width) && frame.height == min(content.height, area.height)
            if !inside || !sized || placement.scrolls != (frame.height < content.height) {
                failure = "anchor \(anchor) content \(content) area \(area) gave \(frame)"
            }
        }
        #expect(failure == nil, "\(failure ?? "")")
    }
}
