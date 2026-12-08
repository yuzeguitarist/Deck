// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Asks for feedback at the start of the history, and looks like the clips beside it.
struct FeedbackSurveyCardView: View {
    let cardSize: CGFloat
    let isHorizontalLayout: Bool
    let onOpenSurvey: () -> Void
    let onHideForCurrentSession: () -> Void
    let onHidePermanently: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if isHorizontalLayout {
                card
            } else {
                row
            }
        }
        .contextMenu {
            feedbackMenu
        }
        .focusable(false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(NSLocalizedString("问卷调查", comment: "Survey entry title")))
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Const.radius, style: .continuous)
        return VStack(spacing: 0) {
            header

            VStack(alignment: .leading, spacing: 6) {
                title
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
                subtitle
                    .font(.system(size: 12))
                    .lineLimit(3)

                Spacer(minLength: 8)

                Button(NSLocalizedString("打开问卷反馈", comment: "Feedback survey card open button"), action: onOpenSurvey)
                    .buttonStyle(SurveyButtonStyle())
                    .focusable(false)
                    .padding([.horizontal, .bottom], SurveyButtonStyle.inset - Const.space12)
            }
            .minimumScaleFactor(0.85)
            .padding(Const.space12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Const.cardContentBackground)
        }
        .frame(width: cardSize, height: cardSize)
        .clipShape(shape)
        .background {
            ForEach(Array(ClipItemCardView.cardShadows(isDark: colorScheme == .dark).enumerated()), id: \.offset) { _, shadow in
                shape
                    .fill(Const.cardContentBackground)
                    .shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius, x: 0, y: shadow.y)
            }
        }
    }

    private var header: some View {
        HStack(spacing: Const.space8) {
            AppIconView(size: Const.cardAppIconSize)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Deck")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                Text(NSLocalizedString("问卷调查", comment: "Survey entry title"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)

            Spacer(minLength: 0)

            closeButton
        }
        .padding(.leading, Const.space12)
        .padding(.trailing, Const.space8)
        .frame(height: Const.cardHeaderSize)
        .background(Const.cardHeaderBackground)
    }

    private var row: some View {
        HStack(spacing: Const.space8) {
            Button(action: onOpenSurvey) {
                HStack(spacing: Const.space8) {
                    AppIconView(size: Const.verticalRowIconSize)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        title
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        subtitle
                            .font(.system(size: 11))
                            .lineLimit(2)
                    }
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)

            closeButton
        }
        .padding(.horizontal, Const.space12)
        .padding(.vertical, Const.space8)
        .frame(maxWidth: .infinity, minHeight: Const.verticalRowHeight)
        .background(Const.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var title: some View {
        Text(NSLocalizedString("我们期待您的反馈", comment: "Feedback survey card title"))
            .foregroundStyle(.primary)
    }

    private var subtitle: some View {
        Text(NSLocalizedString("分享使用体验，帮助改进 Deck", comment: "About: Survey subtitle"))
            .foregroundStyle(.secondary)
    }

    private var closeButton: some View {
        SettingsIconButton(systemName: "xmark", help: String(localized: "永久删除（从此不再显示该内容）"), size: 20, action: onHidePermanently)
            .focusable(false)
    }

    @ViewBuilder
    private var feedbackMenu: some View {
        Button {
            onOpenSurvey()
        } label: {
            Label(String(localized: "打开问卷反馈"), systemImage: "arrow.up.right.square")
        }

        Button(role: .destructive) {
            onHideForCurrentSession()
        } label: {
            Label(String(localized: "删除（本次隐藏）"), systemImage: "trash")
        }

        Button(role: .destructive) {
            onHidePermanently()
        } label: {
            Label(String(localized: "永久删除（从此不再显示该内容）"), systemImage: "trash.slash")
        }
    }
}

/// As wide as the card lets it, with corners that share their centers with the card's.
private struct SurveyButtonStyle: ButtonStyle {
    static let inset = Const.space8

    func makeBody(configuration: Configuration) -> some View {
        SurveyButtonBody(configuration: configuration)
    }

    private struct SurveyButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Const.radius - SurveyButtonStyle.inset, style: .continuous)
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(isHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant, in: shape)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}
