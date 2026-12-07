// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct WithinWindowBlurView: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .withinWindow
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = .withinWindow
        nsView.state = .active
        nsView.isEmphasized = true
    }
}

struct CodeFooterBlurOverlay: View {
    var body: some View {
        ZStack {
            WithinWindowBlurView(material: .headerView)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.02), location: 0.28),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.06), location: 0.58),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.12), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.40), location: 0.22),
                    .init(color: .black, location: 0.54),
                    .init(color: .black, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}
