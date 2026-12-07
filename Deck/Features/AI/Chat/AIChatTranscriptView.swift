// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Combine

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
