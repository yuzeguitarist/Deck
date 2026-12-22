// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A miniature of the list in System Settings, showing how to add Deck.
struct WelcomePermissionPicture: View {
    private enum Phase: CaseIterable {
        case away, adding, listed, on
    }

    private static let rowHeight: CGFloat = 38
    private let usesAddButton = PastePermission.pane == .protectionOverride

    let isGranted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isGranted || reduceMotion {
                picture(.on)
            } else {
                picture(.on).hidden().overlay {
                    Color.clear.phaseAnimator(Phase.allCases) { _, phase in
                        picture(phase)
                    } animation: { phase in
                        switch phase {
                        case .away: .easeOut(duration: 0.3).delay(1.6)
                        case .adding: .smooth(duration: 0.5).delay(0.3)
                        case .listed: .spring(duration: 0.55, bounce: 0.2).delay(0.25)
                        case .on: .smooth(duration: 0.25).delay(0.35)
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func picture(_ phase: Phase) -> some View {
        let isListed = phase == .listed || phase == .on
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(SettingsColors.controlPressed).frame(width: 8, height: 8)
                }
                Spacer(minLength: 0)
            }
            .overlay {
                let title = Text(AccessibilityPermission.listName)
                ViewThatFits(in: .horizontal) {
                    title.fixedSize().padding(.horizontal, 44)
                    title.lineLimit(1).minimumScaleFactor(0.8).padding(.leading, 44)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(SettingsColors.textSecondary)
            }

            VStack(spacing: 0) {
                otherApp(nameWidth: 84)
                SettingsDivider()
                Color.clear.frame(height: Self.rowHeight)
                SettingsDivider()
                otherApp(nameWidth: 56)
            }
            .background(SettingsColors.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if usesAddButton {
                    if isListed { deck(phase).transition(.opacity.combined(with: .scale(scale: 0.96))) }
                } else {
                    deck(phase)
                        .padding(.horizontal, isListed ? 0 : 24)
                        .offset(y: isListed ? 0 : 62)
                        .opacity(phase == .away ? 0 : 1)
                        .scaleEffect(phase == .away ? 0.94 : 1)
                }
            }
            if usesAddButton { addButtons(pressed: phase == .adding) }
        }
        .padding(14)
        .padding(.bottom, usesAddButton ? 0 : 22)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(SettingsColors.surface).overlay(shape.strokeBorder(SettingsColors.divider, lineWidth: 1))
        }
        .frame(maxWidth: 340)
    }

    private func addButtons(pressed: Bool) -> some View {
        HStack(spacing: 0) {
            Image(systemName: "plus")
                .foregroundStyle(pressed ? Color.white : Color.accentColor)
                .frame(width: 30, height: 22)
                .background(pressed ? Color.accentColor : Color.clear, in: Capsule())
                .scaleEffect(pressed ? 0.9 : 1)
            Image(systemName: "minus")
                .foregroundStyle(SettingsColors.textSecondary.opacity(0.5))
                .frame(width: 30, height: 22)
        }
        .font(.system(size: 12, weight: .semibold))
        .background(SettingsColors.surface, in: Capsule())
    }

    private func deck(_ phase: Phase) -> some View {
        let isListed = phase == .listed || phase == .on
        let shape = RoundedRectangle(cornerRadius: isListed ? 6 : 14, style: .continuous)
        return HStack(spacing: 10) {
            AppIconView(size: 24)
            Text(verbatim: "Deck")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(SettingsColors.textPrimary)
            Spacer(minLength: 0)
            if usesAddButton {
                Image(systemName: "info.circle").foregroundStyle(SettingsColors.textSecondary)
            } else {
                PictureSwitch(isOn: phase == .on)
                    .opacity(isListed ? 1 : 0)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
        .background {
            shape
                .fill(Color(light: "FFFFFF", dark: "3A3A3D"))
                .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                .opacity(isListed ? 0 : 1)
        }
    }

    private func otherApp(nameWidth: CGFloat) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SettingsColors.controlPressed).frame(width: 22, height: 22).padding(1)
            Capsule().fill(SettingsColors.controlPressed).frame(width: nameWidth, height: 7)
            Spacer(minLength: 0)
            if usesAddButton {
                Image(systemName: "info.circle").foregroundStyle(SettingsColors.textSecondary.opacity(0.5))
            } else {
                PictureSwitch(isOn: false).opacity(0.6)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
    }
}

/// A switch that only shows its state.
private struct PictureSwitch: View {
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? Color.accentColor : SettingsColors.controlPressed)
            .frame(width: 30, height: 17)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(.white).frame(width: 18, height: 13).padding(2)
            }
    }
}
