// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

struct TemplateBindingBadge: View {
    let word: String
    let library: TemplateLibrary
    var onDelete: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(word)
                .font(.system(size: 12, weight: .medium, design: .monospaced))

            Circle()
                .fill(library.color)
                .frame(width: 8, height: 8)

            Image(systemName: "tray.2")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)

            if isHovering {
                Button {
                    onDelete?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.purple.opacity(0.1))
        }
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
