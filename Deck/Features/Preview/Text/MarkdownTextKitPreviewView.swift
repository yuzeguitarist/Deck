// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct MarkdownTextKitPreviewView: NSViewRepresentable {
    let attributedText: NSAttributedString
    let textInset: NSSize
    let ends: ScrollEnds
    var onScroll: ((CGFloat) -> Void)?

    final class TrackingClipView: NSClipView {
        var onGeometryChange: (() -> Void)?

        override func setFrameSize(_ newSize: NSSize) {
            let oldSize = frame.size
            super.setFrameSize(newSize)
            if abs(oldSize.width - newSize.width) > 0.5 || abs(oldSize.height - newSize.height) > 0.5 {
                onGeometryChange?()
            }
        }

        override func setBoundsSize(_ newSize: NSSize) {
            let oldSize = bounds.size
            super.setBoundsSize(newSize)
            if abs(oldSize.width - newSize.width) > 0.5 || abs(oldSize.height - newSize.height) > 0.5 {
                onGeometryChange?()
            }
        }
    }

    final class Coordinator {
        weak var textView: NSTextView?
        var lastAttributedText: NSAttributedString?
        var lastViewportWidth: CGFloat = 0
        var lastViewportHeight: CGFloat = 0
        var lastTextInset: NSSize = .zero
        var ends = ScrollEnds()
        var isApplyingScrollableLayout = false
        var hasPendingGeometryLayout = false
        /// Until another text has been laid out in a window of its real size.
        var startsAtTop = true
        var onScroll: ((CGFloat) -> Void)?
        var scrollObserver: NSObjectProtocol?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = TrackingClipView()
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.wantsLayer = true
        scrollView.layer?.backgroundColor = NSColor.clear.cgColor
        clipView.wantsLayer = true
        clipView.layer?.backgroundColor = NSColor.clear.cgColor

        let textView = NSTextView()
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        // Links keep the color of the text and are underlined.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.selectedTextAttributes = [.backgroundColor: MarkdownPreviewRenderer.dynamicGray(0.13, darkOpacity: 0.22)]
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.textContainerInset = textInset
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.layoutManager?.allowsNonContiguousLayout = true

        scrollView.documentView = textView
        scrollView.verticalScroller?.controlSize = .small
        context.coordinator.textView = textView

        let coordinator = context.coordinator
        clipView.onGeometryChange = { [weak coordinator, weak textView] in
            guard let coordinator, textView != nil else { return }
            guard !coordinator.isApplyingScrollableLayout, !coordinator.hasPendingGeometryLayout else { return }
            coordinator.hasPendingGeometryLayout = true
            DispatchQueue.main.async { [weak coordinator, weak textView] in
                guard let coordinator else { return }
                defer { coordinator.hasPendingGeometryLayout = false }
                guard let textView, coordinator.textView === textView else { return }
                if let scrollView = textView.enclosingScrollView {
                    coordinator.ends.apply(to: scrollView)
                }
                Self.prewarmScrollableLayout(for: textView, coordinator: coordinator)
            }
        }

        clipView.postsBoundsChangedNotifications = true
        coordinator.scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
        ) { [weak coordinator, weak scrollView] _ in
            MainActor.assumeIsolated {
                // The layout moves the text as well.
                guard let coordinator, let scrollView, !coordinator.startsAtTop, !coordinator.isApplyingScrollableLayout else { return }
                coordinator.onScroll?(scrollView.contentView.bounds.minY + scrollView.contentInsets.top)
            }
        }

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.onScroll = onScroll
        guard let textView = context.coordinator.textView else { return }

        if textView.textContainerInset != textInset {
            textView.textContainerInset = textInset
        }
        let endsChanged = context.coordinator.ends != ends
        context.coordinator.ends = ends
        ends.apply(to: nsView)

        let viewportWidth = max(nsView.contentView.bounds.width, 1)
        let viewportHeight = max(nsView.contentView.bounds.height, 1)
        let viewportChanged = abs(context.coordinator.lastViewportWidth - viewportWidth) > 0.5
        let viewportHeightChanged = abs(context.coordinator.lastViewportHeight - viewportHeight) > 0.5
        let insetChanged = context.coordinator.lastTextInset != textInset
        let contentChanged: Bool
        if let lastAttributedText = context.coordinator.lastAttributedText {
            contentChanged = lastAttributedText !== attributedText
        } else {
            contentChanged = true
        }

        guard contentChanged || viewportChanged || viewportHeightChanged || insetChanged || endsChanged else {
            return
        }

        context.coordinator.lastViewportWidth = viewportWidth
        context.coordinator.lastViewportHeight = viewportHeight
        context.coordinator.lastTextInset = textInset

        let isOtherText = contentChanged && textView.string != attributedText.string
        if contentChanged {
            textView.textStorage?.setAttributedString(attributedText)
            context.coordinator.lastAttributedText = attributedText
        }

        if isOtherText { context.coordinator.startsAtTop = true }
        Self.prewarmScrollableLayout(for: textView, coordinator: context.coordinator)
    }

    private static func prewarmScrollableLayout(for textView: NSTextView, coordinator: Coordinator) {
        guard !coordinator.isApplyingScrollableLayout else { return }
        guard let scrollView = textView.enclosingScrollView else { return }
        let viewportSize = scrollView.contentView.bounds.size
        // A provisional viewport must not lay out the document at one-point width.
        guard viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > max(textView.textContainerInset.width * 2, 1),
              viewportSize.height > 0 else { return }

        // Resizing the document tiles NSScrollView and changes the clip geometry.
        // Those changes belong to this layout pass and must not enqueue another.
        coordinator.isApplyingScrollableLayout = true
        defer { coordinator.isApplyingScrollableLayout = false }

        textView.layOutVisibleText()
        if coordinator.startsAtTop {
            coordinator.startsAtTop = false
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        if let clipView = nsView.contentView as? TrackingClipView {
            clipView.onGeometryChange = nil
        }
        coordinator.scrollObserver.map(NotificationCenter.default.removeObserver)
        coordinator.scrollObserver = nil
        coordinator.hasPendingGeometryLayout = false
        coordinator.isApplyingScrollableLayout = false
        if let textView = coordinator.textView {
            textView.delegate = nil
            textView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        }
        nsView.documentView = nil
        coordinator.textView = nil
        coordinator.lastAttributedText = nil
    }
}
