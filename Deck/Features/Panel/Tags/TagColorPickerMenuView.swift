// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class TagColorPickerMenuView: NSView {
    private static let buttonSize: CGFloat = 20
    private static let horizontalInset: CGFloat = 10
    private static let verticalInset: CGFloat = 6
    private static let spacing: CGFloat = 4
    private static let rowSpacing: CGFloat = 5

    private let onSelect: (Int) -> Void

    init(selectedColorIndex: Int, paletteRows: [[Int]], onSelect: @escaping (Int) -> Void) {
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let rows = paletteRows.filter { !$0.isEmpty }

        let verticalStack = NSStackView()
        verticalStack.orientation = .vertical
        verticalStack.alignment = .leading
        verticalStack.spacing = Self.rowSpacing
        verticalStack.translatesAutoresizingMaskIntoConstraints = false

        for row in rows {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.alignment = .centerY
            rowStack.spacing = Self.spacing
            rowStack.translatesAutoresizingMaskIntoConstraints = false

            for paletteIndex in row where DeckTag.colorPalette.indices.contains(paletteIndex) {
                rowStack.addArrangedSubview(
                    makeColorButton(
                        paletteIndex: paletteIndex,
                        selectedColorIndex: selectedColorIndex
                    )
                )
            }

            verticalStack.addArrangedSubview(rowStack)
        }

        addSubview(verticalStack)
        NSLayoutConstraint.activate([
            verticalStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            verticalStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            verticalStack.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalInset),
            verticalStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalInset)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeColorButton(paletteIndex: Int, selectedColorIndex: Int) -> TagColorDotButton {
        let button = TagColorDotButton(
            paletteIndex: paletteIndex,
            color: NSColor(DeckTag.colorPalette[paletteIndex]),
            isNone: paletteIndex == 0,
            isSelected: paletteIndex == selectedColorIndex,
            size: Self.buttonSize
        )
        button.toolTip = paletteIndex == 0 ? NSLocalizedString("无色（默认）", comment: "Tag color picker: no color tooltip") : nil
        button.target = self
        button.action = #selector(handleColorTap(_:))
        return button
    }

    @objc private func handleColorTap(_ sender: TagColorDotButton) {
        onSelect(sender.paletteIndex)
        enclosingMenuItem?.menu?.cancelTracking()
    }
}
