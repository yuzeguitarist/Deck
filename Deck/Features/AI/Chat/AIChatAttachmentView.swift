// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Attachment preview chip displayed above the input field.

import SwiftUI

struct AIChatAttachmentView: View {
    let attachment: AIMessageAttachment
    let onRemove: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            textAttachmentView
        }
    }

    private var textAttachmentView: some View {
        HStack(spacing: 6) {
            attachmentIcon
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            Text(attachment.displayText)
                .font(.system(size: 12))
                .lineLimit(1)
                .foregroundStyle(.primary)

            removeButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var attachmentIcon: some View {
        Group {
            if attachment.type == .imageOCR {
                Image(systemName: "photo")
            } else {
                if #available(macOS 26.0, *) {
                    Image(systemName: "text.line.3.summary")
                } else {
                    Image(systemName: "return.right")
                }
            }
        }
    }

    private var removeButton: some View {
        Button(action: onRemove) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }
}
