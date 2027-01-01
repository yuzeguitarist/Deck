// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A message of the person: what was attached, and the text in a quiet bubble.
struct AIChatMessageView: View {
    let message: AIChatSentMessage
    let model: AIChatModel
    @State private var prose: AIChatProse
    @State private var isOpen = false
    @State private var isCut = false
    @State private var isHovered = false

    private static let lineLimit = 12

    init(message: AIChatSentMessage, model: AIChatModel) {
        self.message = message
        self.model = model
        _prose = State(initialValue: AIChatProse([AIChatTypesetter.plain(message.message.content.text)]))
    }

    private var text: String { message.message.content.text }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let attachments = message.message.content.attachments
            let pictures = attachments.compactMap(\.picture)
            if !pictures.isEmpty { AIChatPicturesView(pictures: pictures, chat: model.thread.conversation?.id) }
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                if attachment.picture == nil { AIChatChip(attachment: AIChatAttachment(attachment)) }
            }
            if !text.isEmpty {
                HStack(alignment: .bottom, spacing: 6) {
                    actions
                    bubble
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onHoverOrTouch { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NSLocalizedString("你", comment: "AI chat: who wrote a message, for VoiceOver"))
    }

    private var bubble: some View {
        VStack(alignment: .trailing, spacing: 4) {
            AIChatProseView(prose: prose, isHugging: true, lineLimit: isOpen ? 0 : Self.lineLimit) { isCut = $0 }
            if isCut || isOpen {
                Button(isOpen ? NSLocalizedString("收起", comment: "AI chat: show less of a long message")
                       : NSLocalizedString("展开", comment: "AI chat: show all of a long message")) { isOpen.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(AIChatColors.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(AIChatColors.bubble, in: RoundedRectangle(cornerRadius: AIChatMetrics.blockRadius, style: .continuous))
    }

    private var actions: some View {
        HStack(spacing: 0) {
            AIChatCopyButton(tip: AIChatTip(NSLocalizedString("复制", comment: "Copy"))) { [text] in text }
            AIChatIconButton(
                symbol: "pencil",
                tip: AIChatTip(
                    NSLocalizedString("编辑", comment: "Edit"),
                    detail: NSLocalizedString("重新发送后，此消息之后的内容将被替换", comment: "AI chat tip: what comes of editing a sent message")
                )
            ) { model.edit(message) }
        }
        .opacity(isHovered ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        // Keeps the bubble at a distance from the left edge, also when it is full of text.
        .frame(width: 64, alignment: .trailing)
        .frame(height: 40)
    }
}
