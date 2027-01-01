// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct TagChipContextMenuInstaller: NSViewRepresentable {
    let makeEntries: @MainActor () -> [SettingsMenuEntry]

    func makeNSView(context: Context) -> TagChipContextMenuHostView {
        TagChipContextMenuHostView()
    }

    func updateNSView(_ nsView: TagChipContextMenuHostView, context: Context) {
        nsView.updateMenuFactory(makeEntries)
    }
}
