// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The icon and the version above the notes of an update. They get smaller at the pace of the notes, which so stay
/// right below them, and then move into one line beside the buttons of the window.
struct UpdatePromptHeader: View {
    /// How far the notes are from their first line. Apart from the window, so that scrolling draws only the header.
    @Observable
    final class Scroll {
        /// The way of the notes over which the header gets smaller.
        static let way: CGFloat = 74
        /// From 0 at the first line to 1 at the end of that way.
        private(set) var share: CGFloat = 0

        func move(to distance: CGFloat) {
            let share = min(1, max(0, distance / Self.way))
            if share != self.share { self.share = share }
        }
    }

    let title: String
    let isFix: Bool
    let scroll: Scroll
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func height(isFix: Bool) -> CGFloat { isFix ? 184 : 164 }

    var body: some View {
        let isLine = scroll.share == 1
        IconAndTitle(title: title, isFix: isFix, share: scroll.share, line: isLine ? 1 : 0)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height(isFix: isFix) - Scroll.way * scroll.share)
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isLine)
    }
}

private struct IconAndTitle: View, Animatable {
    let title: String
    let isFix: Bool
    /// How much of the way the notes have scrolled.
    let share: CGFloat
    /// From 0, the icon above the title, to 1, both in one line.
    var line: CGFloat

    var animatableData: CGFloat {
        get { line }
        set { line = newValue }
    }

    /// At the first line of the notes, at the end of the way, and in the line.
    private func size(_ first: CGFloat, _ last: CGFloat, _ inLine: CGFloat) -> CGFloat {
        let inColumn = first + (last - first) * share
        return inColumn + (inLine - inColumn) * line
    }

    var body: some View {
        let icon = size(72, 36, 18)
        IconAndTitleLayout(line: line) {
            AppIconView(size: icon)
            Text(title)
                .font(.system(size: size(20, 15, 13), weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)
                .fixedSize()
            if isFix {
                Label("重要修复，强烈建议升级", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(SettingsColors.danger)
                    .fixedSize()
                    .opacity(1 - line * 3)
            }
        }
    }
}

/// Between a centered column and a centered line in the title bar.
private struct IconAndTitleLayout: Layout {
    let line: CGFloat
    private static let spacing: CGFloat = 6
    /// The middle of the title bar, where the buttons of the window are.
    private static let lineCenter: CGFloat = 16

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let columnHeight = sizes.reduce(0) { $0 + $1.height } + Self.spacing * CGFloat(sizes.count - 1)
        let lineWidth = sizes.prefix(2).reduce(0) { $0 + $1.width } + Self.spacing
        var top = bounds.midY - columnHeight / 2
        var leading = bounds.midX - lineWidth / 2
        for (index, size) in sizes.enumerated() {
            let inColumn = CGPoint(x: bounds.midX, y: top + size.height / 2)
            // What does not fit in the line fades out below it.
            let inLine = index < 2 ? CGPoint(x: leading + size.width / 2, y: bounds.minY + Self.lineCenter) : inColumn
            // The title rises once the icon has made room for it.
            let rise = index == 0 ? line : line * line * line
            subviews[index].place(
                at: CGPoint(x: inColumn.x + (inLine.x - inColumn.x) * line, y: inColumn.y + (inLine.y - inColumn.y) * rise), anchor: .center,
                proposal: .unspecified
            )
            top += size.height + Self.spacing
            leading += size.width + Self.spacing
        }
    }
}
