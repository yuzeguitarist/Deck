// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The buttons at the bottom of the message field.
struct AIChatComposerButtons: View {
    let model: AIChatModel
    let modelWidth: CGFloat
    @ObservedObject var accounts: AIAccountStore

    var body: some View {
        HStack(spacing: 4) {
            AIChatAddButton(model: model)
            Spacer(minLength: 0)
            AIChatHistoryButton(model: model)
            AIChatModelButton(model: model, accounts: accounts, width: modelWidth)
            AIChatSendButton(model: model)
        }
        .padding(AIChatMetrics.buttonInset)
        .background(AIChatPressArea())
    }
}

/// Files, the chats of the past and recent clips. The plus turns into a cross while its menu is open,
/// and on into a plus when it closes.
private struct AIChatAddButton: View {
    let model: AIChatModel
    @State private var menu = AIChatMenu()
    @State private var turns = 0

    var body: some View {
        let tip = AIChatTip(
            NSLocalizedString("添加", comment: "AI chat: add something to the message"),
            detail: NSLocalizedString("附加文件、图片或最近复制的内容", comment: "AI chat tip: what can be added to a message")
        )
        Button {
            menu.toggle(entries)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .medium))
                .rotationEffect(.degrees(Double(turns) * 45))
        }
        .buttonStyle(AIChatRoundButtonStyle(size: AIChatMetrics.buttonSize, isOn: menu.isOpen))
        .background(AIChatMenuAnchor(menu: menu) { menu.toggle(entries) })
        .onHover { if $0 { model.readRecentClips() } }
        .onChange(of: menu.isOpen) {
            withAnimation(AIChatMotion.isReduced ? nil : .spring(response: 0.34, dampingFraction: 0.72)) { turns += 1 }
        }
        .tip(tip)
        .accessibilityLabel(tip.title)
    }

    private var entries: [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = [
            .item(NSLocalizedString("附加文件…", comment: "AI chat: choose files to attach"), icon: .symbol("paperclip")) { model.chooseFiles() },
            .item(
                model.isHistoryShown ? NSLocalizedString("隐藏历史对话", comment: "AI chat: hide the list of chats")
                    : NSLocalizedString("显示历史对话", comment: "AI chat: show the list of chats"),
                icon: .symbol("clock.arrow.circlepath")
            ) { if model.isHistoryShown { model.showHistory(false) } else { model.search() } }
        ]
        guard !model.recentClips.isEmpty else { return entries }
        entries += [.separator, .header(NSLocalizedString("最近复制", comment: "AI chat: recent clips that can be attached"))]
        entries += model.recentClips.map { clip in
            let name = AIChatAttachment.name(of: clip)
            let icon = clip.itemType == .image ? clip.thumbnail().map(SettingsMenuIcon.image) : nil
            return .item(name.count > 40 ? name.prefix(40) + "…" : name, icon: icon ?? .symbol(AIChatAttachment.symbol(of: clip))) { model.attach(clip) }
        }
        return entries
    }
}

/// The way to the chats of the past from the empty bar.
private struct AIChatHistoryButton: View {
    let model: AIChatModel

    var body: some View {
        let isOffered = model.offersHistory
        AIChatIconButton(
            symbol: "clock.arrow.circlepath",
            tip: AIChatTip(
                NSLocalizedString("历史对话", comment: "AI chat: show the list of chats"), keys: "⌘F",
                detail: NSLocalizedString("查找并打开以往的对话", comment: "AI chat tip: what the history is for")
            ),
            size: AIChatMetrics.buttonSize, symbolSize: 13.5
        ) { model.search() }
            .opacity(isOffered ? 1 : 0)
            .allowsHitTesting(isOffered)
            .accessibilityHidden(!isOffered)
            .animation(.easeOut(duration: 0.12), value: isOffered)
    }
}

/// Sends, or stops the answer when there is nothing to send.
private struct AIChatSendButton: View {
    let model: AIChatModel
    @State private var isHovered = false

    var body: some View {
        let isStop = model.thread.isAnswering && !model.canSend
        let isEnabled = isStop || model.canSend
        let tip = isStop ? AIChatTip(NSLocalizedString("停止", comment: "AI chat: stop the answer"), keys: "⌘.") : AIChatTip(
            NSLocalizedString("发送", comment: "AI chat: send the message"), keys: "↩",
            detail: NSLocalizedString("⇧↩ 换行", comment: "AI chat tip: the keys for a new line in a message")
        )
        Button {
            if isStop { model.thread.stop() } else { model.submit() }
        } label: {
            ZStack {
                if isStop {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .frame(width: 11, height: 11)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                } else {
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold))
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .animation(AIChatMotion.isReduced ? nil : .spring(response: 0.26, dampingFraction: 0.76), value: isStop)
            .foregroundStyle(isEnabled ? AIChatColors.primaryText : AIChatColors.tertiary)
            .frame(width: AIChatMetrics.buttonSize, height: AIChatMetrics.buttonSize)
            .background(isEnabled ? AIChatColors.primaryFill : AIChatColors.bubble, in: Circle())
            .opacity(isEnabled && isHovered ? 0.85 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(AIChatFocusRing(shape: Circle()))
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isEnabled)
        .tip(tip)
        .accessibilityLabel(tip.title)
    }
}
