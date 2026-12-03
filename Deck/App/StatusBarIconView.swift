// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import Combine

/// Shared state updated by AppDelegate; drives the menu bar icon view.
@MainActor
final class StatusBarIconState: ObservableObject {
    @Published var isPaused = false
    @Published var copyTrigger = 0

    func triggerCopyAnimation() {
        copyTrigger += 1
    }
}

/// Menu bar icon: doc.on.clipboard, monochrome/layered, bounces on copy.
struct StatusBarIconSwiftUIView: View {
    @ObservedObject var state: StatusBarIconState

    var body: some View {
        Image(systemName: "document.on.clipboard")
            .symbolRenderingMode(state.isPaused ? .hierarchical : .monochrome)
            .symbolEffect(.bounce.up.byLayer, options: .nonRepeating, value: state.copyTrigger)
            .font(.system(size: 12, weight: .medium))
    }
}
