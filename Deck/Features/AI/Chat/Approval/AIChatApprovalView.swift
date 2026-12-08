// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Asks whether the model may change something, and shows exactly what. It stands above the message
/// field, so it is in sight however long the conversation is.
struct AIChatApprovalView: View {
    /// The questions that wait; the first is the one to answer.
    let approvals: [AIChatThread.Approval]
    /// The most its lines may take; what is longer scrolls.
    let lineHeightLimit: CGFloat
    let respond: (AIToolApproval, UUID) -> Void

    var body: some View {
        if let approval = approvals.first {
            card(approval.call, waiting: approvals.count - 1) { respond($0, approval.id) }
                .id(approval.id)
        }
    }

    private func card(_ call: AIToolCall, waiting: Int, respond: @escaping (AIToolApproval) -> Void) -> some View {
        let presentation = AIToolPresentation(call)
        let isDeletion = call.tool.hasPrefix("delete_")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: presentation.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isDeletion ? AIChatColors.danger : AIChatColors.secondary)
                Text(presentation.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AIChatColors.text)
                Spacer(minLength: 0)
                if waiting > 0 {
                    Text(String(format: NSLocalizedString("另有 %lld 项", comment: "AI approval: number of further questions"), waiting))
                        .font(.system(size: 12))
                        .foregroundStyle(AIChatColors.tertiary)
                }
            }
            AIChatLimitedHeight(limit: lineHeightLimit) {
                ScrollView(.vertical) {
                    AIChatApprovalText(lines: AIToolApprovalPreview(call).lines, isCode: call.tool.hasSuffix("script_plugin"))
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            // In a narrow window the buttons go without their keys.
            ViewThatFits(in: .horizontal) {
                buttons(isDeletion: isDeletion, showsKeys: true, respond: respond)
                buttons(isDeletion: isDeletion, showsKeys: false, respond: respond)
            }
            // As far from the edges as from the corners.
            .padding(.horizontal, -6)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(AIChatColors.plate, in: RoundedRectangle(cornerRadius: AIChatMetrics.fieldRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AIChatMetrics.fieldRadius, style: .continuous).strokeBorder(AIChatColors.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(presentation.title)
        .onAppear { AccessibilityNotification.Announcement(presentation.title).post() }
    }

    private func buttons(isDeletion: Bool, showsKeys: Bool, respond: @escaping (AIToolApproval) -> Void) -> some View {
        HStack(spacing: 8) {
            button(NSLocalizedString("拒绝", comment: "AI tool approval reject button: reject"), key: showsKeys ? "esc" : nil, kind: .quiet) { respond(.deny) }
            Spacer(minLength: 0)
            button(
                NSLocalizedString("在此对话中始终允许", comment: "AI approval: allow this kind of change for the rest of the chat"),
                key: showsKeys ? "⌥⌘↩" : nil, kind: .quiet
            ) { respond(.allowForChat) }
                .tip(AIChatTip(
                    NSLocalizedString("在此对话中始终允许", comment: "AI approval: allow this kind of change for the rest of the chat"),
                    detail: NSLocalizedString("在此对话中不再询问同类操作", comment: "AI chat tip: what allowing a change for the whole chat means")
                ))
            button(
                isDeletion ? NSLocalizedString("删除", comment: "AI tool approval approve button: delete")
                    : NSLocalizedString("允许", comment: "AI tool approval approve button: allow"),
                key: showsKeys ? "⌘↩" : nil, kind: isDeletion ? .danger : .primary
            ) { respond(.allow) }
        }
    }

    private func button(_ title: String, key: String?, kind: AIChatTextButtonStyle.Kind, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                if let key {
                    Text(key)
                        .font(.system(size: 11.5))
                        .opacity(0.55)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(AIChatTextButtonStyle(kind: kind))
    }
}

/// The lines of an approval. A change that takes something away and adds something shows as a diff.
private struct AIChatApprovalText: View {
    private struct Part: Identifiable {
        let id: Int
        let kind: AIToolApprovalPreview.Kind
        var text: String
    }

    private let parts: [Part]
    private let isDiff: Bool
    private let font: Font

    init(lines: [AIToolApprovalPreview.Line], isCode: Bool) {
        var parts: [Part] = []
        for line in lines {
            if let last = parts.last, last.kind == line.kind, line.kind != .warning {
                parts[parts.count - 1].text += "\n" + line.text
            } else {
                parts.append(Part(id: parts.count, kind: line.kind, text: line.text))
            }
        }
        self.parts = parts
        isDiff = isCode || (lines.contains { $0.kind == .added } && lines.contains { $0.kind == .removed })
        font = isCode ? .system(size: 11.5, design: .monospaced) : .system(size: 13)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isDiff ? 0 : 4) {
            ForEach(parts) { part in
                switch part.kind {
                case .text:
                    text(part, in: AIChatColors.text)
                        .padding(.leading, isDiff ? 10 : 0)
                        .padding(.vertical, isDiff ? 3 : 0)
                case .label:
                    Text(part.text)
                        .font(.system(size: 12))
                        .foregroundStyle(AIChatColors.secondary)
                        .padding(.vertical, 4)
                case .added, .removed:
                    let color = part.kind == .added ? Color.green : AIChatColors.danger
                    if isDiff {
                        text(part, in: AIChatColors.text)
                            .padding(.leading, 10)
                            .padding(.vertical, 3)
                            .background(color.opacity(0.1))
                            .overlay(alignment: .leading) { color.opacity(0.7).frame(width: 2) }
                            .accessibilityLabel(
                                part.kind == .added
                                    ? String(format: NSLocalizedString("已添加：%@", comment: "AI approval: added text, for VoiceOver"), part.text)
                                    : String(format: NSLocalizedString("已删除：%@", comment: "AI approval: removed text, for VoiceOver"), part.text)
                            )
                    } else {
                        text(part, in: AIChatColors.text)
                    }
                case .warning:
                    Label(part.text, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(AIChatColors.secondary)
                        .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func text(_ part: Part, in color: Color) -> some View {
        Text(part.text)
            .font(font)
            .lineSpacing(3)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// As high as its content, up to a limit.
struct AIChatLimitedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(limit, ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
