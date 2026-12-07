// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// The chats of the past beside the conversation.
struct AIChatHistoryView: View {
    let model: AIChatModel

    private static let searchHeight = (AIChatMetrics.fieldRadius - AIChatMetrics.fieldInset) * 2
    /// Where the list begins, below the search field.
    private static let listTop = AIChatMetrics.fieldInset + searchHeight + 10

    var body: some View {
        let history = model.history
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(history.groups) { group in
                        Text(group.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(AIChatColors.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.top, group.id == history.groups.first?.id ? 2 : 14)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.chats) { chat in
                            AIChatHistoryRow(chat: chat, model: model)
                                .id(chat.id)
                                // Gone before the next one is in its place.
                                .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.07))))
                        }
                    }
                    if history.hasMore {
                        Color.clear.frame(height: 1).onAppear(perform: history.loadMore)
                    }
                }
                .padding(.horizontal, AIChatMetrics.fieldInset)
                .padding(.bottom, AIChatMetrics.fieldInset)
            }
            .contentMargins(.top, Self.listTop, for: .scrollContent)
            .scrollIndicators(.never)
            .onChange(of: history.highlighted) { _, highlighted in
                if let highlighted { proxy.scrollTo(highlighted) }
            }
        }
        .mask(fade)
        .overlay {
            if history.groups.isEmpty, !history.isLoading {
                Text(history.query.isEmpty ? NSLocalizedString("暂无对话", comment: "AI chat history: there are no chats")
                     : NSLocalizedString("没有结果", comment: "AI chat history: nothing matches the search"))
                    .font(.system(size: 13))
                    .foregroundStyle(AIChatColors.tertiary)
            }
        }
        .overlay(alignment: .top) { search }
        .overlay(alignment: .bottom) {
            if let deleted = history.deleted { undo(deleted) }
        }
        // Only what is deleted or brought back moves. What a search finds is there at once.
        .animation(AIChatMotion.isReduced ? nil : .spring(response: 0.3, dampingFraction: 0.9), value: history.deleted?.id)
        .clipShape(RoundedRectangle(cornerRadius: AIChatMetrics.fieldRadius, style: .continuous))
        .padding([.leading, .vertical], AIChatMetrics.fieldInset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(NSLocalizedString("历史对话", comment: "AI chat: show the list of chats"))
    }

    /// Chats are gone before they get below the search field: two texts in one place cannot be read.
    private var fade: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: Self.listTop - 12)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
            Color.black
        }
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AIChatColors.secondary)
            AIChatSearchField(model: model)
                .frame(height: 17)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.searchHeight)
        .contentShape(Capsule())
        .onTapGesture(perform: model.search)
        .modifier(AIChatFloatingSurface(shape: Capsule()))
        .padding([.horizontal, .top], AIChatMetrics.fieldInset)
    }

    private func undo(_ chat: AIConversationSummary) -> some View {
        HStack(spacing: 8) {
            Text(NSLocalizedString("已删除", comment: "AI chat history: a chat was deleted"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(AIChatColors.danger)
            Spacer(minLength: 0)
            Button(NSLocalizedString("撤销", comment: "AI chat history: bring a deleted chat back"), action: model.history.undoDeleting)
                .buttonStyle(AIChatTextButtonStyle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(height: 36)
        .modifier(AIChatFloatingSurface(shape: Capsule()))
        .padding(AIChatMetrics.fieldInset)
        .transition(.opacity.combined(with: .offset(y: 10)))
    }
}

private struct AIChatHistoryRow: View {
    let chat: AIConversationSummary
    let model: AIChatModel
    @State private var isHovered = false
    @State private var name = ""
    @FocusState private var isNaming: Bool

    var body: some View {
        let isShown = model.thread.conversation?.id == chat.id
        let isNamed = model.history.renamed == chat.id
        HStack(spacing: 6) {
            if isNamed {
                TextField("", text: $name)
                    .textFieldStyle(.plain)
                    .tint(AIChatColors.text)
                    .focused($isNaming)
                    .onSubmit { finishNaming(saving: true) }
                    .onExitCommand { finishNaming(saving: false) }
                    .onChange(of: isNaming) { _, isNaming in if !isNaming { finishNaming(saving: true) } }
                    .onAppear {
                        name = chat.title
                        isNaming = true
                    }
            } else {
                Text(chat.title)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isHovered {
                    AIChatIconButton(
                        symbol: "pencil", tip: AIChatTip(NSLocalizedString("重命名", comment: "Rename")), size: 24, symbolSize: 11.5
                    ) { model.history.renamed = chat.id }
                    AIChatIconButton(
                        symbol: "trash",
                        tip: AIChatTip(
                            NSLocalizedString("删除", comment: "Delete"), detail: NSLocalizedString("几秒内可以撤销", comment: "AI chat tip: a chat that is deleted can be brought back")
                        ),
                        size: 24, symbolSize: 11.5, isDestructive: true
                    ) { model.delete(chat) }
                } else {
                    switch model.activity(in: chat) {
                    case .answering: AIChatBreathingDot()
                    case .asking: Image(systemName: "hand.raised").font(.system(size: 11.5, weight: .medium)).foregroundStyle(AIChatColors.secondary)
                    case nil: EmptyView()
                    }
                }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(AIChatColors.text)
        .padding(.leading, 10)
        .padding(.trailing, isHovered && !isNamed ? 4 : 10)
        .frame(height: 32)
        .background(
            isShown || model.history.highlighted == chat.id ? AIChatColors.pressed : isHovered ? AIChatColors.hover : .clear,
            in: RoundedRectangle(cornerRadius: AIChatMetrics.fieldRadius - AIChatMetrics.fieldInset, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { if !isNamed { model.open(chat) } }
        .contextMenu {
            Button(NSLocalizedString("重命名", comment: "Rename")) { model.history.renamed = chat.id }
            Button(NSLocalizedString("删除", comment: "Delete"), role: .destructive) { model.delete(chat) }
        }
        .accessibilityElement(children: isNamed ? .contain : .ignore)
        .accessibilityLabel(chat.title)
        .accessibilityValue(status)
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.open(chat) }
        .accessibilityAction(named: NSLocalizedString("重命名", comment: "Rename")) { model.history.renamed = chat.id }
        .accessibilityAction(named: NSLocalizedString("删除", comment: "Delete")) { model.delete(chat) }
    }

    private var status: String {
        switch model.activity(in: chat) {
        case .answering: return NSLocalizedString("正在回答", comment: "AI chat: the answer has not begun, for VoiceOver")
        case .asking: return NSLocalizedString("等你确认", comment: "AI chat: a chat that waits for a yes or no")
        case nil: return ""
        }
    }

    private func finishNaming(saving: Bool) {
        guard model.history.renamed == chat.id else { return }
        model.history.renamed = nil
        if saving { model.history.rename(chat, to: name) }
        model.focusField()
    }
}
