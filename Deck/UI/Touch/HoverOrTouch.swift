// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

extension View {
    /// Tells whether the pointer is over this view or the last tap was on it, for what shows only meanwhile.
    func onHoverOrTouch(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(HoverOrTouch(action: action))
    }
}

struct HoverOrTouch: ViewModifier {
    let action: (Bool) -> Void
    @State private var isHovered = false
    @State private var isTouched = false

    func body(content: Content) -> some View {
        content
            .onHover { isHovered = $0 }
            .background(TouchArea(isTouched: $isTouched))
            .onChange(of: isHovered || isTouched) { action($1) }
    }
}

private struct TouchArea: NSViewRepresentable {
    @Binding var isTouched: Bool

    func makeNSView(context: Context) -> Area { Area() }

    func updateNSView(_ area: Area, context: Context) {
        area.onTap = { if isTouched != $0 { isTouched = $0 } }
    }

    final class Area: NSView {
        var onTap: (Bool) -> Void = { _ in }
        private var taps: TouchMonitor?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            taps = window?.contentView.map { content in
                TouchMonitor.taps(on: content) { [weak self] in if let self { onTap(shows($0)) } }
            }
        }
    }
}

extension NSView {
    /// Whether a place in the window is on a part of this view that is in sight.
    func shows(_ place: NSPoint) -> Bool {
        bounds.intersection(visibleRect).contains(convert(place, from: nil))
    }
}
