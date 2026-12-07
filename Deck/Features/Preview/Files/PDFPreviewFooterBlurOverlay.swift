// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct PDFPreviewFooterBlurOverlay: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            WithinWindowBlurView(material: .headerView)

            Color(nsColor: .windowBackgroundColor)
                .opacity(colorScheme == .dark ? 0.86 : 0.92)
        }
    }
}
