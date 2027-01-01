// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The edges of the conversation, to be pulled at. Those of the window itself lie further out, around
/// the shadow.
final class AIChatEdgesView: NSView {
    var isEnabled = false {
        didSet { if isEnabled != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    /// Gets the edges that are pulled at and how far, and nil once they are let go.
    var onPull: ((_ edges: AIChatPlacement.Edges, _ distance: CGSize?) -> Void)?
    /// Where the pointer is on the screen. What an event says is measured from the window, which moves.
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }

    private struct Grip {
        let area: CGRect
        let edges: AIChatPlacement.Edges
    }

    private static let depth: CGFloat = 5
    /// Less than at the other edges, because the window is moved by what is below.
    private static let topDepth: CGFloat = 3
    /// How far around a corner both of its edges are meant.
    private static let reach: CGFloat = 26

    /// Along the round corners there are three small areas each.
    private func grips(depth: CGFloat = depth) -> [Grip] {
        let (width, height, reach) = (bounds.width, bounds.height, Self.reach)
        var grips = [
            Grip(area: CGRect(x: 0, y: reach, width: depth, height: height - reach * 2), edges: .left),
            Grip(area: CGRect(x: width - depth, y: reach, width: depth, height: height - reach * 2), edges: .right),
            Grip(area: CGRect(x: reach, y: 0, width: width - reach * 2, height: depth), edges: .bottom),
            Grip(area: CGRect(x: reach, y: height - Self.topDepth, width: width - reach * 2, height: Self.topDepth), edges: .top)
        ]
        for (isRight, isTop) in [(false, false), (true, false), (false, true), (true, true)] {
            for area in [CGRect(x: 0, y: 10, width: 10, height: reach - 10), CGRect(x: 5, y: 5, width: 10, height: 10), CGRect(x: 10, y: 0, width: reach - 10, height: 10)] {
                let placed = CGRect(x: isRight ? width - area.maxX : area.minX, y: isTop ? height - area.maxY : area.minY, width: area.width, height: area.height)
                grips.append(Grip(area: placed, edges: [isRight ? .right : .left, isTop ? .top : .bottom]))
            }
        }
        return grips
    }

    func edges(at point: CGPoint) -> AIChatPlacement.Edges? {
        isEnabled ? grips().first { $0.area.contains(point) }?.edges : nil
    }

    /// The sides and the bottom can be taken from further inside. The top stays narrow, for the header moves the window.
    func edgesForFinger(at point: CGPoint) -> AIChatPlacement.Edges? {
        isEnabled ? grips(depth: TouchDrag.targetSize / 2).first { $0.area.contains(point) }?.edges : nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        edges(at: convert(point, from: superview)) == nil ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window, let edges = edges(at: convert(event.locationInWindow, from: nil)) else { return }
        let start = pointer()
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let now = pointer()
            onPull?(edges, CGSize(width: now.x - start.x, height: now.y - start.y))
        }
        onPull?(edges, nil)
    }

    override func resetCursorRects() {
        guard isEnabled else { return }
        for grip in grips() { addCursorRect(grip.area, cursor: Self.cursor(for: grip.edges)) }
    }

    private static func cursor(for edges: AIChatPlacement.Edges) -> NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch edges {
            case .left: .left
            case .right: .right
            case .bottom: .bottom
            case .top: .top
            case [.left, .bottom]: .bottomLeft
            case [.right, .bottom]: .bottomRight
            case [.left, .top]: .topLeft
            default: .topRight
            }
            return .frameResize(position: position, directions: .all)
        }
        return edges.isDisjoint(with: [.left, .right]) ? .resizeUpDown : .resizeLeftRight
    }
}
