// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Capsule-shaped input field docked at the bottom of the AI chat panel.

import SwiftUI

struct AIChatInputView: View {
    let viewModel: AIChatViewModel
    let presentation: AIChatPanelPresentation
    @ObservedObject private var composer: AIChatComposerState
    @Environment(\.colorScheme) private var colorScheme
    @State private var sendBounce = false
    @State private var focusToken = 0

    init(viewModel: AIChatViewModel, presentation: AIChatPanelPresentation) {
        self.viewModel = viewModel
        self.presentation = presentation
        _composer = ObservedObject(wrappedValue: viewModel.composer)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Attachment area (above input, separated by a thin line)
            if let attachment = viewModel.attachment {
                VStack(alignment: .leading, spacing: 0) {
                    AIChatAttachmentView(attachment: attachment) {
                        viewModel.removeAttachment()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    Divider()
                        .opacity(0.4)
                }
            }

            // Input row: with no text, the send button is vertically centered with the single-line field; once content grows the field, the button sticks to the bottom instead of floating mid-way.
            HStack(alignment: composer.text.isEmpty ? .center : .bottom, spacing: 10) {
                AIChatComposerTextView(
                    composer: composer,
                    placeholder: String(localized: "有问题，尽管问"),
                    focusToken: focusToken,
                    onSubmit: {
                        guard !viewModel.isGenerating else { return }
                        triggerSendWithBounce()
                    }
                )

                sendOrStopButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.18)
                        : Color.gray.opacity(0.25),
                    lineWidth: 0.5
                )
        )
        .onAppear {
            focusInput()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focusInput()
        }
    }

    // MARK: - Send / Stop Button

    @ViewBuilder
    private var sendOrStopButton: some View {
        Button {
            if viewModel.isGenerating {
                viewModel.stopGenerating()
            } else {
                triggerSendWithBounce()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(sendButtonFill)

                if viewModel.isGenerating {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(sendButtonIconColor)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(sendButtonIconColor)
                }
            }
            .frame(width: 24, height: 24)
            .scaleEffect(sendBounce ? 0.78 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: sendBounce)
            .animation(.spring(response: 0.25, dampingFraction: 0.9), value: viewModel.isGenerating)
            .animation(.spring(response: 0.25, dampingFraction: 0.9), value: canSend)
        }
        .buttonStyle(.plain)
        .disabled(!canSend && !viewModel.isGenerating)
    }

    private var sendButtonFill: Color {
        if viewModel.isGenerating || canSend {
            // Active: white fill in dark mode, black in light mode
            return colorScheme == .dark ? .white : .black
        }
        // Inactive: light-gray solid circle in dark mode, darker gray in light mode
        return colorScheme == .dark ? Color(white: 0.60) : Color(white: 0.65)
    }

    /// Arrow/stop icon color (cutout effect: shows the background color)
    private var sendButtonIconColor: Color {
        if viewModel.isGenerating || canSend {
            // Active: arrow contrasts strongly with the circle
            return colorScheme == .dark ? .black : .white
        }
        // Inactive: simulates a cutout
        // Darker black in dark mode, soft white (not pure white) in light mode
        return colorScheme == .dark ? Color(white: 0.10) : Color(white: 0.95)
    }

    private var canSend: Bool {
        composer.hasSendableText || viewModel.attachment != nil
    }

    private func focusInput() {
        guard presentation.isActive else { return }
        // On first show, window activation and NSTextView mounting may be out of sync; retrying twice reliably gets focus.
        focusToken &+= 1
        DispatchQueue.main.async { [focus = _focusToken, presentation] in
            guard presentation.isActive else { return }
            focus?.wrappedValue &+= 1
        }
    }

    /// Sends and plays the button bounce animation (send is delayed so the animation is visible)
    private func triggerSendWithBounce() {
        guard presentation.isActive, canSend else { return }
        withAnimation(.spring(response: 0.2, dampingFraction: 0.5)) {
            sendBounce = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [bounce = _sendBounce, presentation, weak viewModel] in
            guard presentation.isActive, let viewModel else { return }
            withAnimation(.spring(response: 0.2, dampingFraction: 0.5)) {
                bounce?.wrappedValue = false
            }
            viewModel.sendComposerDraft()
        }
    }
}

// MARK: - Model name footer

struct AIChatModelLabel: View {
    let modelName: String
    var contextUsageSnapshot: AIService.ContextUsageSnapshot? = nil
    var showsContextUsage: Bool = false

    var body: some View {
        HStack {
            Text(modelName)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if showsContextUsage, let snapshot = contextUsageSnapshot {
                AIChatContextUsageIndicatorView(snapshot: snapshot)
                    .padding(.trailing, 2)
            }
        }
        .padding(.horizontal, 5)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

private struct AIChatContextUsageIndicatorView: View {
    let snapshot: AIService.ContextUsageSnapshot

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            ZStack {
                Circle()
                    .stroke(ringColor.opacity(0.16), lineWidth: 1.4)

                Circle()
                    .trim(from: 0, to: snapshot.usageRatio)
                    .stroke(
                        ringColor,
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 9, height: 9)
            .offset(y: 0.3)

            Text(snapshot.usagePercentText)
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .frame(height: 10)
        .help("Estimated chat context usage: \(formattedTokenCount(snapshot.estimatedTokens)) / \(formattedTokenCount(snapshot.contextWindowSize)) tokens")
    }

    private var ringColor: Color {
        switch snapshot.usageRatio {
        case ..<0.75:
            return .secondary
        case ..<0.90:
            return Color.primary.opacity(0.72)
        default:
            return Color.orange.opacity(0.92)
        }
    }

    private func formattedTokenCount(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000)
        }
        return "\(value)"
    }
}
