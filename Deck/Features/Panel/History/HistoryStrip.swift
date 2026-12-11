// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Puts the AppKit history strip into the SwiftUI list.
struct HistoryStrip: NSViewRepresentable {
    let configuration: HistoryStripView.ClipboardConfiguration
    let onAppear: (Int) -> Void
    let onVisibleChange: (ClosedRange<Int>?) -> Void
    let onResolve: (HistoryStripView) -> Void

    /// The strip fills what it is offered and never takes its size from the cards inside it. With the
    /// default option, a card that scrolls asks SwiftUI to measure the strip again, and the whole panel was
    /// laid out anew on every frame of scrolling.
    static func _layoutOptions(_ provider: HistoryStripView) -> LayoutOptions {
        LayoutOptions(rawValue: 0)
    }

    func makeNSView(context: Context) -> HistoryStripView {
        let view = HistoryStripView(frame: .zero)
        onResolve(view)
        return view
    }

    func updateNSView(_ view: HistoryStripView, context: Context) {
        onResolve(view)
        view.onAppear = onAppear
        view.onVisibleChange = onVisibleChange
        view.update(configuration, transaction: context.transaction)
    }
}
