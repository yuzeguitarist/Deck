// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct MarkdownTextKitPreviewView: NSViewRepresentable {
    let attributedText: NSAttributedString
    let textInset: NSSize
    let scrollContentInsets: NSEdgeInsets

    final class Coordinator {
        weak var documentView: ZeroAGXTextDocumentView?
        var observers: [NSObjectProtocol] = []
        var lastAttributedText: NSAttributedString?
        var lastTextInset: NSSize = .zero
        var lastScrollContentInsets: NSEdgeInsets = NSEdgeInsets()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ZeroAGXTextScrollView {
        let scrollView = ZeroAGXTextScrollView()
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.contentInsets = scrollContentInsets
        scrollView.wantsLayer = true
        scrollView.layer?.backgroundColor = NSColor.clear.cgColor
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.backgroundColor = NSColor.clear.cgColor

        let docView = ZeroAGXTextDocumentView(frame: .zero)
        docView.wrapsLines = true
        docView.textInset = textInset
        scrollView.documentView = docView
        scrollView.verticalScroller?.controlSize = .small

        let coordinator = context.coordinator
        coordinator.documentView = docView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            coordinator.observers.append(NotificationCenter.default.addObserver(
                forName: name,
                object: scrollView.contentView,
                queue: .main
            ) { [weak docView] _ in
                MainActor.assumeIsolated {
                    docView?.viewportDidChange()
                }
            })
        }
        return scrollView
    }

    func updateNSView(_ nsView: ZeroAGXTextScrollView, context: Context) {
        guard let docView = context.coordinator.documentView else { return }

        if context.coordinator.lastTextInset != textInset {
            context.coordinator.lastTextInset = textInset
            docView.textInset = textInset
        }
        if !Self.edgeInsetsEqual(context.coordinator.lastScrollContentInsets, scrollContentInsets) {
            context.coordinator.lastScrollContentInsets = scrollContentInsets
            nsView.contentInsets = scrollContentInsets
            docView.updateDocumentGeometry()
        }

        let contentChanged: Bool
        if let last = context.coordinator.lastAttributedText {
            contentChanged = last !== attributedText
        } else {
            contentChanged = true
        }
        if contentChanged {
            context.coordinator.lastAttributedText = attributedText
            docView.setAttributedText(attributedText)
            docView.scrollToBeginning()
        } else {
            docView.viewportDidChange()
        }
    }

    private static func edgeInsetsEqual(_ lhs: NSEdgeInsets, _ rhs: NSEdgeInsets) -> Bool {
        abs(lhs.top - rhs.top) < 0.5 &&
        abs(lhs.left - rhs.left) < 0.5 &&
        abs(lhs.bottom - rhs.bottom) < 0.5 &&
        abs(lhs.right - rhs.right) < 0.5
    }

    static func dismantleNSView(_ nsView: ZeroAGXTextScrollView, coordinator: Coordinator) {
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers = []
        if let docView = coordinator.documentView {
            docView.releaseTiles()
            docView.setAttributedText(NSAttributedString(string: ""))
        }
        nsView.documentView = nil
        coordinator.documentView = nil
        coordinator.lastAttributedText = nil
    }
}
