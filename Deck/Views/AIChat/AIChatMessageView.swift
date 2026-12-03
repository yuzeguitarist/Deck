// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Renders a single user or assistant message bubble in the chat.

import SwiftUI
import AppKit
import Combine

private enum AIChatMessageLayout {
    static let horizontalPadding: CGFloat = 12
    static let messageSpacing: CGFloat = 14
    static let userVerticalPadding: CGFloat = 2
    static let assistantVerticalPadding: CGFloat = 6
}

@MainActor
final class AIStreamingRenderState: ObservableObject {
    @Published private(set) var fullText: String = ""

    func replace(with text: String) {
        // Each flush has already appended a nonempty batch to the accumulator.
        fullText = text
    }

    func clear() {
        guard !fullText.isEmpty else { return }
        fullText = ""
    }
}

struct AIChatTranscriptView: View, Equatable {
    let items: [AIChatDisplayItem]
    let showsStreamingMessage: Bool
    let showsPendingAssistant: Bool
    let pendingAssistantText: String?
    let streamingRenderState: AIStreamingRenderState
    let onCopy: (AIMessage) -> Void
    let onRegenerate: () -> Void

    static func == (lhs: AIChatTranscriptView, rhs: AIChatTranscriptView) -> Bool {
        guard lhs.items.count == rhs.items.count else { return false }
        guard lhs.showsStreamingMessage == rhs.showsStreamingMessage else { return false }
        guard lhs.showsPendingAssistant == rhs.showsPendingAssistant else { return false }
        guard lhs.pendingAssistantText == rhs.pendingAssistantText else { return false }

        // Streaming scroll updates normally reuse the same transcript snapshot.
        if lhs.items.withUnsafeBufferPointer({ lhsBuffer in
            rhs.items.withUnsafeBufferPointer { rhsBuffer in
                lhsBuffer.baseAddress == rhsBuffer.baseAddress
            }
        }) {
            return true
        }
        return zip(lhs.items, rhs.items).allSatisfy { $0.id == $1.id }
    }

    var body: some View {
        LazyVStack(spacing: AIChatMessageLayout.messageSpacing) {
            ForEach(items) { item in
                switch item {
                case .message(let message):
                    AIChatMessageView(
                        message: message,
                        isStreaming: false,
                        onCopy: {
                            onCopy(message)
                        },
                        onRegenerate: onRegenerate
                    )
                    .id(message.id)

                case .compactDivider:
                    AIChatCompactDividerView()
                        .id(item.id)
                }
            }

            if showsStreamingMessage {
                AIChatStreamingMessageView(renderState: streamingRenderState)
                    .id("streaming")
            } else if showsPendingAssistant {
                AIChatPendingAssistantView(statusText: pendingAssistantText)
                    .id("breathing")
            }
        }
    }
}

struct AIChatMessageView: View {
    let message: AIMessage
    let isStreaming: Bool
    let onCopy: () -> Void
    let onRegenerate: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showCopied = false

    var body: some View {
        switch message.role {
        case .user:
            userBubble
        case .assistant:
            assistantBubble
        default:
            EmptyView()
        }
    }

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 60)

            VStack(alignment: .trailing, spacing: 4) {
                if let attachment = message.content.attachment {
                    AIChatMessageAttachmentChip(attachment: attachment)
                }

                Text(message.content.text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.08))
                    )
                    .shadow(color: .black.opacity(0.04), radius: 2, y: 1)
            }
        }
        .padding(.horizontal, AIChatMessageLayout.horizontalPadding)
        .padding(.vertical, AIChatMessageLayout.userVerticalPadding)
    }

    // MARK: - Assistant Message (left-aligned, no bubble)

    private var assistantBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            let displayText = message.content.text

            if !displayText.isEmpty {
                Text(verbatim: displayText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(1.0)
            }

            if isStreaming {
                AIChatAssistantActionRowPlaceholder()
            } else {
                assistantActionRow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AIChatMessageLayout.horizontalPadding)
        .padding(.vertical, AIChatMessageLayout.assistantVerticalPadding)
    }

    private var assistantActionRow: some View {
        HStack(spacing: 12) {
            Button {
                onCopy()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                    showCopied = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [copied = _showCopied] in
                    withAnimation(.easeOut(duration: 0.25)) {
                        copied?.wrappedValue = false
                    }
                }
            } label: {
                Image(systemName: showCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(showCopied ? Color.secondary : Color.secondary.opacity(0.5))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(showCopied ? "已复制" : "复制")

            Button(action: onRegenerate) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("重新生成")
        }
        .padding(.top, 2)
    }
}

struct AIChatStreamingMessageView: View {
    @ObservedObject var renderState: AIStreamingRenderState

    var body: some View {
        if !renderState.fullText.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: renderState.fullText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                AIChatAssistantActionRowPlaceholder()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AIChatMessageLayout.horizontalPadding)
            .padding(.vertical, AIChatMessageLayout.assistantVerticalPadding)
        }
    }
}

private struct AIChatPendingAssistantView: View {
    let statusText: String?

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            AIChatBreathingDot()

            if let statusText, !statusText.isEmpty {
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AIChatMessageLayout.horizontalPadding)
        .padding(.vertical, AIChatMessageLayout.assistantVerticalPadding)
    }
}

private struct AIChatAssistantActionRowPlaceholder: View {
    var body: some View {
        HStack(spacing: 12) {
            Button(action: {}) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)

            Button(action: {}) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Inline attachment chip shown inside a user message

struct AIChatMessageAttachmentChip: View {
    let attachment: AIMessageAttachment
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 5) {
            if attachment.type == .imageOCR {
                Image(systemName: "photo")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else {
                if #available(macOS 26.0, *) {
                    Image(systemName: "text.line.3.summary")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "return.right")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            Text(attachment.displayText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.05))
        )
    }
}
