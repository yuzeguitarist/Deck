// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The top of the conversation: the history, the chat's name, a new chat and closing the window. The
/// window is moved by it.
struct AIChatHeaderView: View {
    let model: AIChatModel

    var body: some View {
        HStack(spacing: 2) {
            button("sidebar.left", AIChatTip(
                model.isHistoryShown ? NSLocalizedString("隐藏历史对话", comment: "AI chat: hide the list of chats")
                    : NSLocalizedString("显示历史对话", comment: "AI chat: show the list of chats"), keys: "⌃⌘S"
            )) { model.showHistory(!model.isHistoryShown) }
                .overlay(alignment: .topTrailing) {
                    // Another chat waits for a yes or no; which one, the list says.
                    if model.isAskedElsewhere, !model.isHistoryShown {
                        Circle().fill(AIChatColors.text).frame(width: 6, height: 6).padding(5)
                            .accessibilityLabel(NSLocalizedString("等待确认", comment: "AI chat: a chat that waits for a yes or no"))
                    }
                }
            Spacer(minLength: 0)
            button("square.and.pencil", AIChatTip(
                NSLocalizedString("新对话", comment: "Default AI conversation title"), keys: "⌘N",
                detail: NSLocalizedString("当前对话保留在历史对话中", comment: "AI chat tip: what becomes of the chat when a new one begins")
            ), action: model.startNew)
            button("xmark", AIChatTip(
                NSLocalizedString("关闭", comment: "Close"), keys: "⌘W",
                detail: NSLocalizedString("保留对话，并在后台继续生成回复", comment: "AI chat tip: what becomes of the chat when its window is closed")
            )) { model.onClose?(true) }
        }
        .padding(.horizontal, AIChatMetrics.buttonInset)
        .frame(height: AIChatMetrics.headerHeight)
        .background(AIChatPressArea(isHandle: true))
        .overlay {
            if let title = model.thread.name {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AIChatColors.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 320)
                    .padding(.horizontal, AIChatMetrics.buttonInset + AIChatMetrics.buttonSize * 2 + 14)
                    .accessibilityAddTraits(.isHeader)
                    .allowsHitTesting(false)
            }
        }
    }

    private func button(_ symbol: String, _ tip: AIChatTip, action: @escaping () -> Void) -> some View {
        AIChatIconButton(symbol: symbol, tip: tip, isTipBelow: true, size: AIChatMetrics.buttonSize, symbolSize: 14, action: action)
    }
}
