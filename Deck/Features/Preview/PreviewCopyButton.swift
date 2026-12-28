// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Copies a text and says so for a moment.
struct PreviewCopyButton<Label: View>: View {
    let text: String
    let copy: (String) -> Void
    @ViewBuilder let label: (_ isCopied: Bool) -> Label
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        Button {
            copy(text)
            copies += 1
        } label: {
            label(isCopied)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { isCopied = false }
        }
        .animation(.easeOut(duration: 0.15), value: isCopied)
    }
}
