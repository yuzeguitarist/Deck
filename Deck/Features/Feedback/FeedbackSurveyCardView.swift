// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct FeedbackSurveyCardView: View {
    let cardSize: CGFloat
    let isHorizontalLayout: Bool
    let onOpenSurvey: () -> Void
    let onHideForCurrentSession: () -> Void
    let onHidePermanently: () -> Void

    var body: some View {
        Group {
            if isHorizontalLayout {
                horizontalCard
            } else {
                verticalCard
            }
        }
        .contextMenu {
            feedbackMenu
        }
        .focusable(false)
        .accessibilityLabel(Text(NSLocalizedString("问卷调查", comment: "Survey entry title")))
    }

    private var horizontalCard: some View {
        VStack(spacing: 0) {
            horizontalSurveyContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, Const.space12)
                .padding(.vertical, Const.space12)
                .background(feedbackArtworkBackground)

            feedbackBottomBar(height: max(34, min(38, cardSize * 0.18)))
        }
        .frame(width: cardSize, height: cardSize)
        .clipShape(RoundedRectangle(cornerRadius: Const.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Const.radius, style: .continuous)
                .strokeBorder(Const.adaptiveGray(0.12, darkOpacity: 0.16), lineWidth: 0.8)
        }
    }

    private var verticalCard: some View {
        VStack(spacing: 0) {
            verticalSurveyContent
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, Const.space12)
                .padding(.top, Const.space12)
                .padding(.bottom, Const.space12)
                .background(feedbackArtworkBackground)

            feedbackBottomBar(height: 36)
        }
        .frame(maxWidth: .infinity, minHeight: 132)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Const.adaptiveGray(0.12, darkOpacity: 0.16), lineWidth: 0.8)
        }
    }

    private var horizontalSurveyContent: some View {
        VStack(alignment: .leading, spacing: Const.space8) {
            surveyTopRow

            Text(NSLocalizedString("我们期待您的反馈", comment: "Feedback survey card title"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.82)

            Text(NSLocalizedString("花 1 分钟告诉我们您的使用体验，帮助我们改进服务质量", comment: "About: Survey subtitle"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            openSurveyButton
        }
    }

    private var verticalSurveyContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            surveyTopRow

            Text(NSLocalizedString("我们期待您的反馈", comment: "Feedback survey card title"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Text(NSLocalizedString("花 1 分钟告诉我们您的使用体验，帮助我们改进服务质量", comment: "About: Survey subtitle"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            openSurveyButton
                .padding(.top, 2)
        }
    }

    private var surveyTopRow: some View {
        HStack(alignment: .center, spacing: Const.space8) {
            HStack(spacing: 5) {
                Image(systemName: "questionmark.bubble")
                    .font(.system(size: 10, weight: .semibold))

                Text(NSLocalizedString("问卷调查", comment: "Survey entry title"))
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                Capsule(style: .continuous)
                    .fill(FeedbackSurveyCardPalette.chipBackground)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(FeedbackSurveyCardPalette.controlStroke, lineWidth: 0.7)
            }

            Spacer(minLength: Const.space8)

            FeedbackSurveyCloseButton(action: onHidePermanently)
        }
    }

    private var openSurveyButton: some View {
        Button(action: onOpenSurvey) {
            HStack(spacing: 5) {
                Text(NSLocalizedString("打开问卷反馈", comment: "Feedback survey card open button"))
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(FeedbackSurveyCardPalette.buttonForeground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                Capsule(style: .continuous)
                    .fill(FeedbackSurveyCardPalette.buttonBackground)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(FeedbackSurveyCardPalette.controlStroke, lineWidth: 0.7)
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private func feedbackBottomBar(height: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 3) {
            DeckFeedbackLogoView(size: isHorizontalLayout ? 20 : 19)
                .opacity(0.86)

            Text("Deck")
                .font(.system(size: isHorizontalLayout ? 15 : 14, weight: .semibold, design: .serif))
                .foregroundStyle(FeedbackSurveyCardPalette.brandText)

            Spacer(minLength: Const.space8)

            HStack(spacing: 4) {
                Image(systemName: "questionmark.bubble")
                    .font(.system(size: 10, weight: .medium))
                Text(NSLocalizedString("问卷调查", comment: "Survey entry title"))
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(FeedbackSurveyCardPalette.dockBadgeForeground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                Capsule(style: .continuous)
                    .fill(FeedbackSurveyCardPalette.dockBadgeBackground)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(FeedbackSurveyCardPalette.dockBadgeStroke, lineWidth: 0.6)
            }
            .lineLimit(1)
        }
        .padding(.horizontal, Const.space12)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(feedbackBottomBarBackground)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(FeedbackSurveyCardPalette.bottomBarTopLine)
                .frame(height: 0.6)
        }
    }

    private var feedbackBottomBarBackground: Color {
        Const.adaptiveColor(
            light: NSColor(red: 0.93, green: 0.96, blue: 0.98, alpha: 0.96),
            dark: NSColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 0.92)
        )
    }

    private var feedbackArtworkBackground: some View {
        GeometryReader { proxy in
            ZStack {
                Image("welcome_06")
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()

                Rectangle()
                    .fill(feedbackArtworkScrim)

                LinearGradient(
                    colors: [
                        feedbackArtworkHighlight,
                        feedbackArtworkHighlight.opacity(0.55),
                        .clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .clipped()
    }

    private var feedbackArtworkScrim: Color {
        Const.adaptiveColor(
            light: NSColor.white.withAlphaComponent(0.07),
            dark: NSColor.black.withAlphaComponent(0.10)
        )
    }

    private var feedbackArtworkHighlight: Color {
        Const.adaptiveColor(
            light: NSColor.white.withAlphaComponent(0.035),
            dark: NSColor.black.withAlphaComponent(0.08)
        )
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

private enum FeedbackSurveyCardPalette {
    static var chipBackground: Color {
        adaptive(
            dark: NSColor(red: 0.08, green: 0.11, blue: 0.14, alpha: 0.58),
            light: NSColor(red: 0.86, green: 0.96, blue: 1.0, alpha: 0.92)
        )
    }

    static var buttonBackground: Color {
        adaptive(
            dark: NSColor(red: 0.09, green: 0.11, blue: 0.14, alpha: 0.76),
            light: NSColor(red: 0.88, green: 0.97, blue: 1.0, alpha: 0.96)
        )
    }

    static var controlStroke: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.14),
            light: NSColor(red: 0.18, green: 0.38, blue: 0.46, alpha: 0.16)
        )
    }

    static var buttonForeground: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.92),
            light: NSColor(red: 0.04, green: 0.10, blue: 0.13, alpha: 0.92)
        )
    }

    static var closeForeground: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.62),
            light: NSColor(red: 0.04, green: 0.12, blue: 0.16, alpha: 0.66)
        )
    }

    static var closeHoverForeground: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.9),
            light: NSColor(red: 0.02, green: 0.08, blue: 0.10, alpha: 0.9)
        )
    }

    static var closeHoverBackground: Color {
        adaptive(
            dark: NSColor(red: 0.07, green: 0.10, blue: 0.13, alpha: 0.62),
            light: NSColor(red: 0.86, green: 0.96, blue: 1.0, alpha: 0.86)
        )
    }

    static var closeHoverStroke: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.18),
            light: NSColor(red: 0.12, green: 0.30, blue: 0.38, alpha: 0.2)
        )
    }

    static var brandText: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.82),
            light: NSColor(red: 0.06, green: 0.07, blue: 0.08, alpha: 0.88)
        )
    }

    static var dockBadgeForeground: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.64),
            light: NSColor(red: 0.16, green: 0.24, blue: 0.27, alpha: 0.66)
        )
    }

    static var dockBadgeBackground: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.055),
            light: NSColor.white.withAlphaComponent(0.54)
        )
    }

    static var dockBadgeStroke: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.1),
            light: NSColor(red: 0.18, green: 0.35, blue: 0.42, alpha: 0.12)
        )
    }

    static var bottomBarTopLine: Color {
        adaptive(
            dark: NSColor.white.withAlphaComponent(0.06),
            light: NSColor(red: 0.13, green: 0.25, blue: 0.30, alpha: 0.08)
        )
    }

    private nonisolated static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Const.adaptiveColor(light: light, dark: dark)
    }
}

private struct FeedbackSurveyCloseButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isHovered ? FeedbackSurveyCardPalette.closeHoverForeground : FeedbackSurveyCardPalette.closeForeground)
                .frame(width: 22, height: 22)
                .background {
                    Circle()
                        .fill(isHovered ? FeedbackSurveyCardPalette.closeHoverBackground : Color.clear)
                }
                .overlay {
                    Circle()
                        .strokeBorder(
                            isHovered ? FeedbackSurveyCardPalette.closeHoverStroke : Color.clear,
                            lineWidth: 0.6
                        )
                }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(String(localized: "永久删除（从此不再显示该内容）"))
    }
}

private struct DeckFeedbackLogoView: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = appIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .renderingMode(.original)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: "1976D2"), Color(hex: "42A5F5")],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        Image(systemName: "clipboard.fill")
                            .font(.system(size: size * 0.45, weight: .medium))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
    }

    private var appIconImage: NSImage? {
        if let resourcePath = Bundle.main.resourcePath {
            let iconPath = (resourcePath as NSString).appendingPathComponent("AppIconPNG/AppIcon.png")
            if FileManager.default.fileExists(atPath: iconPath),
               let image = NSImage(contentsOfFile: iconPath) {
                image.isTemplate = false
                return image
            }
        }

        if let iconName = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String,
           let iconPath = Bundle.main.path(forResource: iconName, ofType: "icns"),
           let image = NSImage(contentsOfFile: iconPath) {
            image.isTemplate = false
            return image
        }

        guard let appIcon = NSApp.applicationIconImage else { return nil }
        appIcon.isTemplate = false
        return appIcon
    }
}
