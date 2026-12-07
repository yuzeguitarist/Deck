// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

struct TagChipContextMenuInstaller: NSViewRepresentable {
    let makeMenu: @MainActor () -> NSMenu?

    func makeNSView(context: Context) -> TagChipContextMenuHostView {
        TagChipContextMenuHostView()
    }

    func updateNSView(_ nsView: TagChipContextMenuHostView, context: Context) {
        nsView.updateMenuFactory(makeMenu)
    }
}
