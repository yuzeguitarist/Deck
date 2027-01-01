// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// What the window can be moved by.
protocol AIChatHandle: NSView {
    var movesWindow: Bool { get }
}

/// Lies behind SwiftUI views and takes the presses nothing in front of it wants. SwiftUI may keep one
/// to itself even where it has no control.
struct AIChatPressArea: NSViewRepresentable {
    /// Whether the window is moved by it.
    var isHandle = false

    func makeNSView(context: Context) -> NSView { Area(isHandle: isHandle) }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Area: NSView, AIChatHandle {
        private let isHandle: Bool

        init(isHandle: Bool) {
            self.isHandle = isHandle
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            return nil
        }

        var movesWindow: Bool { isHandle || (window as? AIChatPanel)?.isBar == true }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let panel = window as? AIChatPanel else { return }
            if isHandle { panel.drag(with: event) } else { panel.press(with: event) }
        }
    }
}
