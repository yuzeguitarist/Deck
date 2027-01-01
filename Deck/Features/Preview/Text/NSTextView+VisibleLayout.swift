// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension NSTextView {
    /// Makes the text as wide as its scroll view and lays out what is seen of it. The layout goes on in the background, and the
    /// text view grows with it: all of a long text at once would hold up the whole app.
    func layOutVisibleText() {
        guard let scrollView = enclosingScrollView, let textContainer, let layoutManager else { return }
        // The insets of the scroll view are room beside the text, not a part of it.
        let viewport = scrollView.contentView.bounds.size, insets = scrollView.contentInsets
        let room = NSSize(width: max(viewport.width, 1), height: max(viewport.height - insets.top - insets.bottom, 1))
        minSize = NSSize(width: 0, height: room.height)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        if abs(frame.width - room.width) > 0.5 {
            setFrameSize(NSSize(width: room.width, height: max(frame.height, room.height)))
        }
        layoutManager.ensureLayout(forBoundingRect: NSRect(origin: .zero, size: viewport), in: textContainer)
        sizeToFit()
    }
}
