// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Keeps the native search and field-editor geometry while glass supplies the bezel.
final class LegacyGlassSearchControl: NSSearchField {
    override class var cellClass: AnyClass? {
        get { LegacyGlassSearchCell.self }
        set {}
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        controlSize = .large
        font = .systemFont(ofSize: 13)
        focusRingType = .none
        isBordered = false
        isBezeled = true
        bezelStyle = .roundedBezel
        drawsBackground = false
        placeholderString = NSLocalizedString("搜索设置", comment: "Settings search placeholder")
        sendsSearchStringImmediately = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class LegacyGlassSearchCell: NSSearchFieldCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
    }
}
