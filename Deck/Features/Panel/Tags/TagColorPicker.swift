// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The colors of a tag, in the menu of the tag.
struct TagColorPicker: View {
    let selected: Int
    let onSelect: (Int) -> Void

    @State private var hovered: Int?

    /// The last one takes the color away.
    private static let rows = [Array(1...9), Array(10...17) + [0]]
    private static let cell: CGFloat = 21
    private static let dot: CGFloat = 13
    private static let inset: CGFloat = 7
    static let size = CGSize(width: cell * 9 + inset * 2, height: cell * 2 + 6)

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Self.rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(row.filter(DeckTag.colorPalette.indices.contains), id: \.self, content: color)
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    private func color(_ index: Int) -> some View {
        Button {
            onSelect(index)
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(SettingsColors.textPrimary.opacity(index == selected ? 0.85 : 0.28), lineWidth: 1.5)
                    .frame(width: Self.dot + 6, height: Self.dot + 6)
                    .opacity(index == selected || index == hovered ? 1 : 0)
                if index == 0 {
                    Image(systemName: "circle.slash")
                        .font(.system(size: Self.dot - 1))
                        .foregroundStyle(SettingsColors.textTertiary)
                } else {
                    Circle()
                        .fill(DeckTag.colorPalette[index])
                        .frame(width: Self.dot, height: Self.dot)
                }
            }
            .frame(width: Self.cell, height: Self.cell)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? index : (hovered == index ? nil : hovered) }
        .help(index == 0 ? NSLocalizedString("无色（默认）", comment: "Tag color picker: no color tooltip") : "")
        .accessibilityAddTraits(index == selected ? .isSelected : [])
    }
}
