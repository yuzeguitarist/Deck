// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Asks for feedback at the start of the history, or tells of Deck for iPhone and iPad, and looks like the clips
/// beside it.
struct FeedbackSurveyCardView: View {
    private struct Words {
        let label: String
        let title: String
        let subtitle: String
        let action: String
        let symbol: String

        static let survey = Words(
            label: NSLocalizedString("问卷调查", comment: "Survey entry title"),
            title: NSLocalizedString("我们期待您的反馈", comment: "Feedback survey card title"),
            subtitle: NSLocalizedString("分享使用体验，帮助改进 Deck", comment: "About: Survey subtitle"),
            action: NSLocalizedString("打开问卷反馈", comment: "Feedback survey card open button"),
            symbol: "arrow.up.right.square")
        static let phoneApp = Words(
            label: "App Store",
            title: NSLocalizedString("iPhone 和 iPad 版 Deck", comment: "The Deck app for iPhone and iPad"),
            subtitle: NSLocalizedString("在所有设备上使用剪贴板历史", comment: "Deck for iPhone and iPad: what it is good for"),
            action: NSLocalizedString("扫码下载", comment: "Deck for iPhone and iPad: button that shows the QR code of its page in the App Store"),
            symbol: "qrcode")
    }

    let cardSize: CGFloat
    let isHorizontalLayout: Bool
    let onOpenSurvey: () -> Void
    let onHide: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var words: Words { FeedbackSurveyCardController.shared.topic == .survey ? .survey : .phoneApp }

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
        .accessibilityLabel(Text(words.label))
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

                Button(words.action, action: onOpenSurvey)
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
                Text(words.label)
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
        Text(words.title)
            .foregroundStyle(.primary)
    }

    private var subtitle: some View {
        Text(words.subtitle)
            .foregroundStyle(.secondary)
    }

    private var closeButton: some View {
        SettingsIconButton(systemName: "xmark", help: String(localized: "不再显示"), size: 20, action: onHide)
            .focusable(false)
    }

    @ViewBuilder
    private var feedbackMenu: some View {
        Button {
            onOpenSurvey()
        } label: {
            Label(words.action, systemImage: words.symbol)
        }

        Button(role: .destructive) {
            onHide()
        } label: {
            Label(String(localized: "不再显示"), systemImage: "trash")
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
