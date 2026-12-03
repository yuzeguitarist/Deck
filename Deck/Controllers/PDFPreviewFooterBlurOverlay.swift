// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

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
