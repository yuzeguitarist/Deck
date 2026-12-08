// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// What stands above the text of the message field: that a sent message is edited, and what goes with it.
struct AIChatComposerExtras: View {
    let model: AIChatModel
    @ObservedObject var accounts: AIAccountStore

    var body: some View {
        VStack(spacing: 0) {
            if model.edited != nil { editing.transition(.opacity) }
            if !model.attachments.isEmpty { attachments.transition(.opacity) }
        }
        .animation(AIChatMotion.isReduced ? nil : .easeOut(duration: 0.12), value: [model.edited == nil, model.attachments.isEmpty])
        .frame(maxHeight: .infinity, alignment: .top)
        .background(AIChatPressArea())
    }

    private var editing: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil")
                .font(.system(size: 11, weight: .medium))
            Text(NSLocalizedString("编辑消息", comment: "AI chat: a sent message is being changed"))
                .font(.system(size: 12.5))
                .allowsHitTesting(false)
            Spacer(minLength: 0)
            Button(NSLocalizedString("取消", comment: "Cancel"), action: model.cancelEditing)
                .buttonStyle(AIChatTextButtonStyle())
        }
        .foregroundStyle(AIChatColors.secondary)
        .padding(.leading, AIChatComposerLayout.textInset)
        .padding(.trailing, AIChatMetrics.buttonInset)
        .padding(.top, AIChatMetrics.buttonInset)
        .frame(height: AIChatComposerLayout.editingHeight, alignment: .top)
    }

    private var attachments: some View {
        AIChatSlidingRow(content: AIChatAttachments(model: model, accounts: accounts))
            // Up to the edges of the plate, which around the bar are those of the window.
            .padding(.horizontal, model.isExpanded ? AIChatMetrics.fieldInset : 0)
            .padding(.top, AIChatMetrics.buttonInset)
            .frame(height: AIChatComposerLayout.attachmentsHeight, alignment: .top)
    }
}

private struct AIChatAttachments: View {
    let model: AIChatModel
    @ObservedObject var accounts: AIAccountStore

    var body: some View {
        let seesPictures = AIModelLimits.seesPictures(accounts.selection.provider, model: accounts.selection.model)
        HStack(spacing: 6) {
            ForEach(model.attachments) { attachment in
                AIChatChip(
                    attachment: attachment, chat: model.thread.conversation?.id, isTextOnly: !seesPictures && attachment.content?.type == .picture
                ) { model.remove(attachment) }
                    // Gone before the next one is in its place.
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.9)),
                        removal: .opacity.combined(with: .scale(scale: 0.9)).animation(.easeOut(duration: 0.07))
                    ))
            }
        }
        .padding(.horizontal, AIChatMetrics.buttonInset - (model.isExpanded ? AIChatMetrics.fieldInset : 0))
        .animation(AIChatMotion.isReduced ? nil : .spring(response: 0.3, dampingFraction: 0.8).delay(0.05), value: model.attachments.map(\.id))
    }
}
