// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Bridges the recycled AppKit vertical history strip into SwiftUI.
struct VerticalHistoryStrip: NSViewRepresentable {
    let configuration: VerticalHistoryStripView.Configuration
    let onAppear: (Int) -> Void
    let onVisibleChange: (ClosedRange<Int>?) -> Void
    let onResolve: (VerticalHistoryStripView) -> Void

    static func _layoutOptions(_ provider: VerticalHistoryStripView) -> LayoutOptions {
        LayoutOptions(rawValue: 0)
    }

    func makeNSView(context: Context) -> VerticalHistoryStripView {
        let view = VerticalHistoryStripView(frame: .zero)
        onResolve(view)
        return view
    }

    func updateNSView(_ view: VerticalHistoryStripView, context: Context) {
        onResolve(view)
        view.onAppear = onAppear
        view.onVisibleChange = onVisibleChange
        view.update(configuration)
    }
}
