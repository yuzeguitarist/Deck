// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Something that goes, or went, with a message.
struct AIChatChip: View {
    let attachment: AIChatAttachment
    /// The chat a picture was saved with.
    var chat: UUID?
    /// Whether the model gets the text in a picture instead of the picture.
    var isTextOnly = false
    /// Takes it away again, before it is sent.
    var onRemove: (() -> Void)?

    var body: some View {
        AIChatLimitedWidth(limit: isFailed ? 380 : 240) {
            content
        }
        .tip(tip)
        .accessibilityElement(children: .combine)
    }

    private var picture: AIPicture? { attachment.content?.picture }
    /// There is room for the reason beside the name.
    private var isFailed: Bool { if case .failed = attachment.state { true } else { false } }

    /// The whole name where it is cut off, and why only text is sent.
    private var tip: AIChatTip? {
        let detail = isTextOnly ? NSLocalizedString("这个模型看不了图片，只会收到图里的文字。", comment: "AI chat: the model gets the text in a picture") : nil
        let isCut = (attachment.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5)]).width > 170
        return isCut || detail != nil ? AIChatTip(attachment.name, detail: detail) : nil
    }

    private var content: some View {
        HStack(spacing: 6) {
            Group {
                switch attachment.state {
                case .loading:
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                case .ready:
                    if let picture {
                        AIChatPictureView(picture: picture, chat: chat, size: CGSize(width: 24, height: 24), radius: 7)
                    } else {
                        Image(systemName: attachment.symbol)
                    }
                case .failed:
                    Image(systemName: "exclamationmark.circle").foregroundStyle(AIChatColors.danger)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(AIChatColors.secondary)
            .frame(width: picture == nil ? 16 : 24)
            Text(attachment.name)
                .foregroundStyle(AIChatColors.text)
            if isTextOnly {
                Text(NSLocalizedString("只发文字", comment: "AI chat: only the text in a picture is sent"))
                    .foregroundStyle(AIChatColors.tertiary)
                    .fixedSize()
            }
            if case .failed(let reason) = attachment.state {
                Text(reason)
                    .foregroundStyle(AIChatColors.danger)
                    .fixedSize()
            }
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(AIChatRoundButtonStyle(size: 20))
                .tip(AIChatTip(NSLocalizedString("移除", comment: "Remove")))
                .accessibilityLabel(String(format: NSLocalizedString("移除 %@", comment: "AI chat: remove an attachment"), attachment.name))
            }
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
        .truncationMode(attachment.isFileName ? .middle : .tail)
        .padding(.leading, picture == nil ? 10 : 5)
        .padding(.trailing, onRemove == nil ? 14 : 6)
        .frame(height: 32)
        .background(AIChatColors.bubble, in: Capsule())
    }
}
