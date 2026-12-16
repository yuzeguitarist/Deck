// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

final class DeckContextMenu: NSMenu, NSMenuDelegate {
    var retainedTargets: [AnyObject] = []

    nonisolated override init(title: String) {
        super.init(title: title)
        MainActor.assumeIsolated {
            self.delegate = self
        }
    }

    @available(*, unavailable)
    nonisolated required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @MainActor
    func menuWillOpen(_ menu: NSMenu) {
        MainWindowController.shared.beginContextMenuOverlay()
    }

    @MainActor
    func menuDidClose(_ menu: NSMenu) {
        MainWindowController.shared.endContextMenuOverlay()
    }
}
