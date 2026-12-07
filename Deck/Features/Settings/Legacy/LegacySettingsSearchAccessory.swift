// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Register the floating search bar with the native sidebar so AppKit can blur
/// scrolling content behind it, including the area below the titlebar.
@available(macOS 26.0, *)
final class LegacySettingsSearchAccessory: NSSplitViewItemAccessoryViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        automaticallyAppliesContentInsets = false
        if #available(macOS 26.1, *) {
            preferredScrollEdgeEffectStyle = .soft
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let hostingView = NSHostingView(rootView: LegacySettingsSearchBar().environmentObject(SettingsNavigationState.shared))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(x: 0, y: 0, width: SettingsMetrics.sidebarWidth, height: 46)
        view = hostingView
        view.heightAnchor.constraint(equalToConstant: 46).isActive = true
    }
}
