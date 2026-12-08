// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// What the parts of the window have to know about each other's sizes.
@Observable
final class AIChatLayout {
    /// What the message field, and a question above it, take of the bottom of the conversation.
    var bottomInset = AIChatMetrics.barHeight
}

/// The conversation, from the first message down to the answer being written.
struct AIChatTranscriptView: View {
    let model: AIChatModel
    let layout: AIChatLayout

    var body: some View {
        let id = ObjectIdentifier(model.thread)
        ZStack {
            AIChatThreadView(model: model, thread: model.thread, layout: layout)
                // Another chat starts at its end and with nothing opened.
                .id(id)
                .transition(.opacity)
        }
        // Cross-fading two chats is unreadable. Only a switch to an empty chat is animated.
        .animation(AIChatMotion.isReduced || !model.thread.isEmpty ? nil : .easeOut(duration: 0.14), value: id)
    }
}

private struct AIChatThreadView: View {
    let model: AIChatModel
    let thread: AIChatThread
    let layout: AIChatLayout
    @State private var scroller = AIChatScroller()
    /// How many of the last items are shown; more appear when the top comes near.
    @State private var count = pageSize
    @Environment(\.accessibilityReduceMotion) private var isMotionReduced

    private static let pageSize = 24

    var body: some View {
        let items = thread.items.suffix(count)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(zip(items, [nil] + items.map(Optional.some))), id: \.0.id) { item, previous in
                    Group {
                        switch item {
                        case .message(let message):
                            AIChatMessageView(message: message, model: model)
                        case .answer(let answer):
                            AIChatAnswerView(answer: answer, isLast: item.id == items.last?.id, hasFailed: thread.failure != nil, model: model)
                        case .compaction:
                            AIChatCompactionView()
                        }
                    }
                    .padding(.top, previous.map(spacing(below:)) ?? 0)
                }
                AIChatNoticeView(model: model, thread: thread)
                    .padding(.top, items.last.map(spacing(below:)) ?? 0)
            }
            .padding(.horizontal, AIChatMetrics.textInset)
            .frame(maxWidth: AIChatMetrics.columnWidth)
            .frame(maxWidth: .infinity)
            .padding(.top, AIChatMetrics.headerHeight + 4)
            .padding(.bottom, layout.bottomInset + (items.last.map(spacing(below:)) ?? 0))
            .background(AIChatScrollerAttachment(scroller: scroller))
        }
        .environment(scroller)
        .environment(layout)
        .contentMargins(.top, AIChatMetrics.headerHeight, for: .scrollIndicators)
        .contentMargins(.bottom, layout.bottomInset, for: .scrollIndicators)
        .overlay(alignment: .bottom) {
            if scroller.isAway {
                AIChatIconButton(
                    symbol: "arrow.down", tip: AIChatTip(NSLocalizedString("跳到最新消息", comment: "AI chat: scroll to the end of the conversation")), size: 32,
                    action: scroller.scrollToEnd
                )
                .modifier(AIChatFloatingSurface(shape: Circle()))
                .padding(.bottom, layout.bottomInset + 14)
                .transition(isMotionReduced ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: scroller.isAway)
        .onAppear {
            model.scroller = scroller
            scroller.onNearTop = { [scroller] in
                guard count < thread.items.count else { return }
                scroller.willAddAbove()
                count += Self.pageSize
            }
        }
        // The closure holds the thread and the scroller, which holds the closure.
        .onDisappear { scroller.onNearTop = nil }
        .onChange(of: model.scrollRequest) { scroller.scrollToEnd() }
    }

    /// The symbols below an answer have empty room around them, which is part of the distance.
    private func spacing(below item: AIChatItem) -> CGFloat {
        if case .answer(let answer) = item, answer.state != .writing { AIChatMetrics.itemSpacing - 14 } else { AIChatMetrics.itemSpacing }
    }
}

/// Above this line the model only knows a summary.
private struct AIChatCompactionView: View {
    var body: some View {
        HStack(spacing: 12) {
            AIChatColors.hairline.frame(height: 1)
            Text(NSLocalizedString("已为较早的消息生成摘要", comment: "AI chat: earlier messages were summarized for the model"))
                .font(.system(size: 12))
                .foregroundStyle(AIChatColors.tertiary)
                .fixedSize()
            AIChatColors.hairline.frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What went wrong, with a way on. A message that never got an answer can be asked again.
private struct AIChatNoticeView: View {
    let model: AIChatModel
    let thread: AIChatThread

    var body: some View {
        if let failure = thread.failure {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AIChatColors.danger)
                    .frame(height: AIChatTypesetter.bodyLine)
                VStack(alignment: .leading, spacing: 10) {
                    AIChatProseView(prose: AIChatProse([AIChatTypesetter.plain(failure.text)]))
                        .id(failure.text)
                    HStack(spacing: 8) {
                        if thread.lastMessage != nil { retry }
                        if failure.isAboutAccount {
                            Button(NSLocalizedString("打开设置", comment: "Open settings"), action: model.openAccountSettings)
                                .buttonStyle(AIChatTextButtonStyle())
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
        } else if !thread.isAnswering, case .message? = thread.items.last {
            retry
        }
    }

    private var retry: some View {
        Button(NSLocalizedString("重试", comment: "AI chat: ask the last message again"), action: model.regenerate)
            .buttonStyle(AIChatTextButtonStyle())
    }
}
