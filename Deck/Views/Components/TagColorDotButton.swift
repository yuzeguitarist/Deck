// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

final class TagColorDotButton: NSButton {
    let paletteIndex: Int
    private let baseColor: NSColor
    private let isNone: Bool
    private let isSelectedColor: Bool
    private let buttonSize: CGFloat
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    init(paletteIndex: Int, color: NSColor, isNone: Bool, isSelected: Bool, size: CGFloat) {
        self.paletteIndex = paletteIndex
        self.baseColor = color
        self.isNone = isNone
        self.isSelectedColor = isSelected
        self.buttonSize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))

        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        imagePosition = .imageOnly
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ringRect = bounds.insetBy(dx: 1.1, dy: 1.1)
        if isSelectedColor || isHovered {
            let ringPath = NSBezierPath(ovalIn: ringRect)
            ringPath.lineWidth = isSelectedColor ? 1.8 : 1.1
            let ringColor = isSelectedColor
                ? (isDark
                    ? NSColor(calibratedWhite: 0.9, alpha: 0.95)
                    : NSColor(calibratedWhite: 0.1, alpha: 0.95))
                : (isDark
                    ? NSColor(calibratedWhite: 0.58, alpha: 0.95)
                    : NSColor(calibratedWhite: 0.78, alpha: 0.95))
            ringColor.setStroke()
            ringPath.stroke()
        }

        let dotInset = max(3.2, buttonSize * 0.17)
        let dotRect = bounds.insetBy(dx: dotInset, dy: dotInset)
        let dotPath = NSBezierPath(ovalIn: dotRect)

        if isNone {
            NSColor.clear.setFill()
            dotPath.fill()

            NSColor.tertiaryLabelColor.withAlphaComponent(0.9).setStroke()
            dotPath.lineWidth = 1
            dotPath.stroke()

            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: dotRect.minX + 1.2, y: dotRect.minY + 1.2))
            slash.line(to: NSPoint(x: dotRect.maxX - 1.2, y: dotRect.maxY - 1.2))
            slash.lineWidth = 1.2
            NSColor.tertiaryLabelColor.withAlphaComponent(0.9).setStroke()
            slash.stroke()
        } else {
            baseColor.setFill()
            dotPath.fill()
        }
    }
}
