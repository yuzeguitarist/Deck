// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

struct TriggerWordBadge: View {
    let word: String
    let types: [ClipItemType]
    let isBuiltin: Bool
    var onDelete: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(word)
                .font(.system(size: 12, weight: .medium, design: .monospaced))

            ForEach(types, id: \.self) { type in
                Image(systemName: type.icon)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }

            if !isBuiltin && isHovering {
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
                .fill(isBuiltin ? Color.gray.opacity(0.1) : Color.blue.opacity(0.1))
        }
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

/// Badge for a template-library trigger word
