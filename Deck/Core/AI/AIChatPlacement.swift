// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// Where the chat window stands. It is held by the middle of its bottom edge, where the message
/// field is: the bar and the conversation that grows out of it share that point, and the history
/// beside the conversation does not move it.
nonisolated struct AIChatPlacement: Codable, Equatable, Sendable {
    /// The middle of the bottom edge of the conversation, in screen coordinates.
    var anchor: CGPoint
    /// The size of the conversation.
    var size: CGSize

    static let minimumSize = CGSize(width: 480, height: 320)
    static let historyWidth: CGFloat = 236
    /// The bar is never wider than this, and neither is the message field in a wide window.
    static let barWidth: CGFloat = 680
    /// Kept free between the window and the edges of the screen.
    static let margin: CGFloat = 8

    /// The place for someone who has not moved the window: low in the middle of the screen.
    init(in visible: CGRect) {
        anchor = CGPoint(x: visible.midX, y: visible.minY + (visible.height * 0.15).rounded())
        size = CGSize(width: Self.barWidth, height: min(640, (visible.height * 0.72).rounded()))
    }

    init(anchor: CGPoint, size: CGSize) {
        self.anchor = anchor
        self.size = size
    }

    /// The bar, for a message field of `height`.
    func bar(height: CGFloat, in visible: CGRect) -> CGRect {
        frame(width: min(size.width, Self.barWidth), height: height, in: visible)
    }

    /// The conversation, without the history beside it.
    func conversation(in visible: CGRect) -> CGRect {
        frame(width: max(size.width, Self.minimumSize.width), height: max(size.height, Self.minimumSize.height), in: visible)
    }

    /// The window with the history on the left of the conversation, which stays where it is while
    /// there is room. On a narrow screen it gives up some of its width.
    func withHistory(in visible: CGRect) -> CGRect {
        let available = visible.insetBy(dx: Self.margin, dy: Self.margin)
        var frame = conversation(in: visible)
        let width = min(frame.width, max(0, available.width - Self.historyWidth))
        frame.origin.x -= Self.historyWidth - (frame.width - width)
        frame.size.width = min(width + Self.historyWidth, available.width)
        return Self.moved(frame, into: available)
    }

    /// Whole points and even widths: the bar and the conversation have the same middle, exactly.
    private func frame(width: CGFloat, height: CGFloat, in visible: CGRect) -> CGRect {
        let available = visible.insetBy(dx: Self.margin, dy: Self.margin)
        let size = CGSize(width: (min(width, available.width) / 2).rounded(.down) * 2, height: min(height, available.height).rounded(.down))
        let frame = CGRect(x: anchor.x.rounded(.down) - size.width / 2, y: anchor.y.rounded(.down), width: size.width, height: size.height)
        return Self.moved(frame, into: available)
    }

    private static func moved(_ frame: CGRect, into available: CGRect) -> CGRect {
        var moved = frame
        moved.origin.x = max(available.minX, min(frame.minX, available.maxX - frame.width))
        moved.origin.y = max(available.minY, min(frame.minY, available.maxY - frame.height))
        return moved
    }

    struct Edges: OptionSet, Sendable {
        let rawValue: Int

        static let left = Edges(rawValue: 1)
        static let right = Edges(rawValue: 2)
        static let bottom = Edges(rawValue: 4)
        static let top = Edges(rawValue: 8)
    }

    /// The window after its edges were pulled. It stays on the screen and large enough for what is in it.
    static func pulled(_ frame: CGRect, at edges: Edges, by distance: CGSize, historyWidth: CGFloat, in visible: CGRect) -> CGRect {
        let available = visible.insetBy(dx: margin, dy: margin)
        let smallest = CGSize(width: minimumSize.width + historyWidth, height: minimumSize.height)
        var (left, right, bottom, top) = (frame.minX, frame.maxX, frame.minY, frame.maxY)
        if edges.contains(.left) { left = min(max(left + distance.width, available.minX), right - smallest.width) }
        if edges.contains(.right) { right = max(min(right + distance.width, available.maxX), left + smallest.width) }
        if edges.contains(.bottom) { bottom = min(max(bottom + distance.height, available.minY), top - smallest.height) }
        if edges.contains(.top) { top = max(min(top + distance.height, available.maxY), bottom + smallest.height) }
        return CGRect(x: left.rounded(), y: bottom.rounded(), width: (right - left).rounded(), height: (top - bottom).rounded())
    }

    /// Follows the window after the person moved or resized it. `historyWidth` is what of the frame
    /// the history takes.
    mutating func follow(_ frame: CGRect, historyWidth: CGFloat, isConversation: Bool) {
        anchor = CGPoint(x: frame.minX + historyWidth + (frame.width - historyWidth) / 2, y: frame.minY)
        if isConversation {
            size = CGSize(width: frame.width - historyWidth, height: frame.height)
        }
    }
}
