// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct PreviewWindowContentWrapper: View {
    @Bindable var viewModel: PreviewContentViewModel

    var body: some View {
        ZStack(alignment: .bottom) {
            if let item = viewModel.item {
                PreviewWindowContent(
                    item: item,
                    heightMode: viewModel.heightMode
                )
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
