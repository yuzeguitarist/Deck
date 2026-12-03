// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct FileSelectionChip: View {
    let path: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let url = URL(fileURLWithPath: path)
        Button(action: action) {
            HStack(spacing: 6) {
                Image(nsImage: IconCache.shared.icon(forFile: path, size: NSSize(width: 14, height: 14)))
                    .resizable()
                    .frame(width: 14, height: 14)

                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
