// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Prevents the legacy NavigationSplitView sidebar from being collapsed or
/// resized away. It only changes the split item containing this bridge and
/// leaves the split view's existing delegate untouched.
struct LegacySidebarSplitViewGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> LegacySidebarSplitViewGuardView {
        LegacySidebarSplitViewGuardView()
    }

    func updateNSView(_ nsView: LegacySidebarSplitViewGuardView, context: Context) {}
}

final class LegacySidebarSplitViewGuardView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        enforceSidebarItem()
    }

    override func layout() {
        super.layout()
        enforceSidebarItem()
    }

    private func enforceSidebarItem() {
        guard window != nil else { return }

        var currentView: NSView? = self
        while let view = currentView {
            if let splitView = view as? NSSplitView,
               let splitViewController = splitView.delegate as? NSSplitViewController {
                configureSidebarItem(in: splitViewController)
                return
            }
            currentView = view.superview
        }
    }

    private func configureSidebarItem(in splitViewController: NSSplitViewController) {
        guard let sidebarItem = splitViewController.splitViewItems.first(where: {
            self.isDescendant(of: $0.viewController.view)
        }) else { return }

        (window as? LegacySettingsWindow)?.keepSidebarExpanded(sidebarItem)

        let width = SettingsMetrics.sidebarWidth
        if sidebarItem.canCollapse {
            sidebarItem.canCollapse = false
        }
        if sidebarItem.isCollapsed {
            sidebarItem.isCollapsed = false
        }
        if sidebarItem.minimumThickness != width {
            sidebarItem.minimumThickness = width
        }
        if sidebarItem.maximumThickness != width {
            sidebarItem.maximumThickness = width
        }
    }

}
