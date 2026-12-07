// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Lies below the message field and the history and sets them apart: a step lighter than the window.
final class AIChatPlateView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = AIChatMetrics.fieldRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor(AIChatColors.plate).cgColor
            layer?.borderColor = NSColor(AIChatColors.hairline).cgColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
