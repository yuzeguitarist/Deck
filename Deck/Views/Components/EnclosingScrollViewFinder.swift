// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

// MARK: - NSScrollView Introspection

/// A tiny AppKit bridge used to capture the underlying `NSScrollView` created by SwiftUI's
/// `ScrollView`.
///
/// We use this to implement a predictable mouse-wheel behavior for a horizontal card list:
///   - Hover anywhere over the list and scroll: it scrolls the list (no "focus" requirement).
///   - Vertical wheel deltas are converted into horizontal scrolling deltas.
struct EnclosingScrollViewFinder: NSViewRepresentable {
    let onResolve: (NSScrollView) -> Void

    func makeNSView(context: Context) -> FinderView {
        FinderView(onResolve: onResolve)
    }

    func updateNSView(_ nsView: FinderView, context: Context) {
        nsView.onResolve = onResolve
        nsView.resolveIfNeeded()
    }

    final class FinderView: NSView {
        var onResolve: (NSScrollView) -> Void
        private weak var lastResolved: NSScrollView?

        init(onResolve: @escaping (NSScrollView) -> Void) {
            self.onResolve = onResolve
            super.init(frame: .zero)
            wantsLayer = false
            isHidden = true
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resolveIfNeeded()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            resolveIfNeeded()
        }

        func resolveIfNeeded() {
            guard let scrollView = enclosingScrollView else { return }
            guard scrollView !== lastResolved else { return }
            lastResolved = scrollView
            onResolve(scrollView)
        }
    }
}
