// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Keeps trackpad and Magic Mouse scroll events on the app's event dispatch path so `HistoryListView`'s
/// local `.scrollWheel` monitor can route every vertical event of a gesture horizontally. Plain
/// `NSScrollView` enables responsive scrolling, which consumes events after `.began` internally and
/// bypasses `NSEvent.addLocalMonitorForEvents`.
final class HistoryStripScrollView: NSScrollView {
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = HistoryStripClipView(frame: bounds)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }
}

private final class HistoryStripClipView: NSClipView {
    private var isUpdatingDocumentFrame = false

    override func viewFrameChanged(_ notification: Notification) {
        // A resize only constrains the viewport. Let AppKit update documentRect without rounding the scroll origin.
        isUpdatingDocumentFrame = true
        super.viewFrameChanged(notification)
        isUpdatingDocumentFrame = false
        let origin = constrainBoundsRect(bounds).origin
        if origin != bounds.origin { super.scroll(to: origin) }
    }

    override func scroll(to newOrigin: NSPoint) {
        if !isUpdatingDocumentFrame { super.scroll(to: newOrigin) }
    }
}
