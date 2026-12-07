// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct HistoryFileIcon<Placeholder: View>: View {
    let path: String
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var resolved: (path: String, image: NSImage)?

    private var image: NSImage? {
        if let resolved, resolved.path == path { return resolved.image }
        return IconCache.shared.cachedIcon(forFile: path)
    }

    var body: some View {
        if let image {
            Image(nsImage: image).resizable()
        } else {
            placeholder()
                .task(id: path, priority: .utility) {
                    guard let icon = await IconCache.shared.loadIcon(forFile: path), !Task.isCancelled else { return }
                    resolved = (path, icon)
                }
        }
    }
}
