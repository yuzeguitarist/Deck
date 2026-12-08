// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The list in System Settings as it will be: Deck is put into it and switched on, again and again until it is true.
struct WelcomePermissionPicture: View {
    private enum Phase: CaseIterable {
        case away, above, listed, on
    }

    private static let rowHeight: CGFloat = 38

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
                        case .above: .smooth(duration: 0.5).delay(0.3)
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
                Text(AccessibilityPermission.listName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 44)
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
                deck(phase)
                    .padding(.horizontal, isListed ? 0 : 24)
                    .offset(y: isListed ? 0 : 62)
                    .opacity(phase == .away ? 0 : 1)
                    .scaleEffect(phase == .away ? 0.94 : 1)
            }
        }
        .padding(14)
        .padding(.bottom, 22)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(SettingsColors.surface).overlay(shape.strokeBorder(SettingsColors.divider, lineWidth: 1))
        }
        .frame(maxWidth: 340)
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
            PictureSwitch(isOn: phase == .on)
                .opacity(isListed ? 1 : 0)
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
            PictureSwitch(isOn: false).opacity(0.6)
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
