// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// An answer: its text without a bubble, the tools it used, and what can be done with it.
struct AIChatAnswerView: View {
    let answer: AIChatAnswer
    let isLast: Bool
    /// Whether what stopped the last answer is told below it, with a way to try again.
    let hasFailed: Bool
    let model: AIChatModel
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(answer.parts.enumerated()), id: \.element.id) { index, part in
                Group {
                    switch part {
                    case .text(_, let text): AIChatMarkdownView(text: text)
                    case .tool(let call): AIChatToolView(call: call)
                    }
                }
                .padding(.top, index == 0 ? 0 : spacing(above: index))
            }
            if isWaiting {
                HStack(spacing: 9) {
                    AIChatBreathingDot()
                    if let status = answer.status {
                        Text(status)
                            .font(.system(size: 13))
                            .foregroundStyle(AIChatColors.secondary)
                    }
                }
                .frame(height: AIChatTypesetter.bodyLine)
                .padding(.top, answer.parts.isEmpty ? 0 : 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(answer.status ?? NSLocalizedString("正在回复", comment: "AI chat: the answer has not begun, for VoiceOver"))
            }
            if answer.state != .writing { footer }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHoverOrTouch { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NSLocalizedString("回复", comment: "AI chat: an answer, for VoiceOver"))
    }

    private func spacing(above index: Int) -> CGFloat {
        if case .tool = answer.parts[index], case .tool = answer.parts[index - 1] { return 2 }
        return AIChatMetrics.sectionSpacing
    }

    /// Whether nothing on the screen shows that the model is at work.
    private var isWaiting: Bool {
        guard answer.state == .writing else { return false }
        switch answer.parts.last {
        case nil: return true
        case .text: return answer.status != nil
        case .tool(let call): return AIToolPresentation(call).state != .running
        }
    }

    private var isFailed: Bool { isLast && hasFailed }

    private var footer: some View {
        HStack(spacing: 2) {
            if answer.state == .interrupted, !isFailed {
                Text(NSLocalizedString("已停止", comment: "AI chat: the answer was stopped before its end"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(AIChatColors.tertiary)
                    .padding(.trailing, 8)
            }
            Group {
                if answer.hasText {
                    AIChatCopyButton(
                        tip: AIChatTip(
                            NSLocalizedString("复制", comment: "Copy"), keys: isLast ? "⇧⌘C" : nil,
                            detail: NSLocalizedString("右键点按以选择格式", comment: "AI chat tip: other ways to copy an answer")
                        ),
                        copy: AIChatPasteboard.copyFormatted
                    ) { [answer] in answer.text }
                        .contextMenu {
                            Button(NSLocalizedString("复制为 Markdown", comment: "AI chat: copy an answer as Markdown")) { AIChatPasteboard.copy(answer.text) }
                            Button(NSLocalizedString("复制为纯文本", comment: "AI chat: copy an answer without formatting")) {
                                AIChatPasteboard.copy(MarkdownExport.plainText(answer.text))
                            }
                        }
                    if let app = model.targetApp, let name = app.localizedName { pasteButton(app, name: name) }
                    AIChatSaveButton { model.save(answer.text) }
                }
                if isLast, !isFailed {
                    AIChatIconButton(
                        symbol: "arrow.clockwise",
                        tip: AIChatTip(
                            NSLocalizedString("重新生成", comment: "AI chat: answer again"), keys: "⌘R",
                            detail: NSLocalizedString("生成新回复并替换当前回复", comment: "AI chat tip: what comes of answering again")
                        ),
                        symbolSize: 12, action: model.regenerate
                    )
                }
            }
            .opacity(isLast || isHovered ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .frame(height: 28)
        // The symbols, not their plates, stand under the text.
        .padding(.leading, answer.state == .interrupted && !isFailed ? 0 : -7)
        .padding(.top, 8)
    }

    private func pasteButton(_ app: NSRunningApplication, name: String) -> some View {
        let help = String(format: NSLocalizedString("粘贴到“%@”", comment: "AI chat: paste an answer into the app that was in front"), name)
        return Button { model.paste(answer.text) } label: {
            if let icon = app.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 17, height: 17)
            } else {
                Image(systemName: "doc.on.clipboard").font(.system(size: 12, weight: .medium))
            }
        }
        .buttonStyle(AIChatRoundButtonStyle())
        .tip(AIChatTip(help, detail: NSLocalizedString("粘贴回复并关闭此窗口", comment: "AI chat tip: which app an answer is pasted into")))
        .accessibilityLabel(help)
    }
}

/// Puts an answer into Deck's history and says so.
private struct AIChatSaveButton: View {
    let action: () -> Void
    @State private var isSaved = false

    var body: some View {
        AIChatIconButton(
            symbol: isSaved ? "checkmark" : "tray.and.arrow.down", tip: AIChatTip(NSLocalizedString("保存到剪贴板历史", comment: "AI chat: save an answer as a clip")),
            symbolSize: 12
        ) {
            guard !isSaved else { return }
            action()
            isSaved = true
        }
        .contentTransition(.symbolEffect(.replace))
        .animation(.easeOut(duration: 0.15), value: isSaved)
    }
}
