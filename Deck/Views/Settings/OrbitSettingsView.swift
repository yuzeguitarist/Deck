// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct OrbitSettingsView: View {
    private enum Stage {
        case intro
        case guide
        case installed
    }

    @AppStorage("orbit.installCompleted") private var installCompleted = false

    @State private var stage: Stage = .intro
    @State private var introVisible = false
    @State private var guideVisible = false

    @State private var isOptionPressed = false
    @State private var hasUnlockedInstall = false
    @State private var hasTriggeredRingForPress = false

    @State private var installProgress: Double? = nil
    @State private var isInstalling = false

    @State private var longPressWorkItem: DispatchWorkItem?
    @State private var ringAutoDismissWorkItem: DispatchWorkItem?
    @State private var ringReleaseWorkItem: DispatchWorkItem?

    var body: some View {
        ZStack {
            OrbitBackdropView()

            content
                .padding(.horizontal, 48)
                .padding(.vertical, 40)

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            refreshInstallState()
        }
        .onDisappear {
            removeOptionMonitor()
            cancelAllTimers()
            Task { @MainActor in
                OrbitWindowController.shared.dismissImmediately()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch stage {
        case .intro:
            introView(isInstalled: false)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
        case .guide:
            guideView
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        case .installed:
            introView(isInstalled: true)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
    }

    private func introView(isInstalled: Bool) -> some View {
        VStack(spacing: 28) {
            OrbitIconView(size: 120)
                .shadow(color: .black.opacity(0.12), radius: 18, x: 0, y: 10)
                .opacity(introVisible ? 1 : 0)
                .offset(y: introVisible ? 0 : 16)

            Text(NSLocalizedString("Deck x Orbit", comment: "Branding: Deck x Orbit"))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)
                .opacity(introVisible ? 1 : 0)
                .offset(y: introVisible ? 0 : 12)

            if isInstalled {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 14, weight: .semibold))

                    Text(NSLocalizedString("感谢安装", comment: "Welcome: thanks for installing"))
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(SettingsColors.textPrimary)
                .opacity(introVisible ? 1 : 0)
                .offset(y: introVisible ? 0 : 10)
            } else {
                Button {
                    transitionToGuide()
                } label: {
                    Text(NSLocalizedString("开始", comment: "Welcome: start"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color(light: "FFFFFF", dark: "1E1E1E"))
                        .padding(.horizontal, 26)
                        .padding(.vertical, 10)
                        .background(
                            Capsule()
                                .fill(SettingsColors.textPrimary)
                        )
                }
                .buttonStyle(.plain)
                .opacity(introVisible ? 1 : 0)
                .offset(y: introVisible ? 0 : 10)
            }
        }
        .frame(maxWidth: 420)
    }

    private var guideView: some View {
        VStack(spacing: 28) {
            VStack(spacing: 12) {
                Text(NSLocalizedString("指尖的惊喜", comment: "Welcome tagline"))
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)

                Text(NSLocalizedString("长按 option ⌥ 按键，Orbit 圆环弹出后可松开", comment: "Orbit hint: long press option key"))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(SettingsColors.textSecondary)
            }
            .opacity(guideVisible ? 1 : 0)
            .offset(y: guideVisible ? 0 : 14)

            OrbitMagicKeyboardSnippetView(
                keySize: 68,
                spacing: 12,
                isOptionActive: isOptionPressed
            )
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(SettingsColors.surfaceVariant)
            )
            .opacity(guideVisible ? 1 : 0)
            .offset(y: guideVisible ? 0 : 10)

            if hasUnlockedInstall {
                OrbitInstallButton(
                    title: NSLocalizedString("欢迎使用", comment: "Orbit: welcome"),
                    progress: installProgress,
                    isEnabled: !isInstalling
                ) {
                    startInstall()
                }
                .padding(.top, -16)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .frame(maxWidth: 520)
        .onAppear {
            withAnimation(.easeOut(duration: 0.6)) {
                guideVisible = true
            }
            installOptionMonitor()
        }
        .onDisappear {
            removeOptionMonitor()
            hideRing()
            cancelAllTimers()
        }
    }

    private func transitionToGuide() {
        withAnimation(.easeInOut(duration: 0.35)) {
            stage = .guide
        }
    }

    private func transitionToIntroInstalled() {
        withAnimation(.easeInOut(duration: 0.35)) {
            stage = .installed
        }
        animateIntroIn()
        triggerConfetti()
    }

    private func refreshInstallState() {
        let installed = OrbitInstaller.isOrbitInstalled()
        installCompleted = installed

        if installed {
            stage = .installed
            guideVisible = false
        } else {
            stage = .intro
            guideVisible = false
            isOptionPressed = false
            hasUnlockedInstall = false
            hasTriggeredRingForPress = false
            installProgress = nil
            isInstalling = false
        }
        animateIntroIn()
    }

    private func animateIntroIn() {
        introVisible = false
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.8)) {
                introVisible = true
            }
        }
    }

    private func triggerConfetti() {
        Task { @MainActor in
            ConfettiWindowController.shared.show(duration: 3.6)
        }
    }
}

// MARK: - Option Key Handling

private extension OrbitSettingsView {
    func installOptionMonitor() {
        EventDispatcher.shared.registerHandler(
            matching: [.flagsChanged],
            key: "orbitOptionMonitor",
            priority: 110
        ) { event in
            return handleFlagsChanged(event)
        }
    }

    func removeOptionMonitor() {
        EventDispatcher.shared.unregisterHandler("orbitOptionMonitor")
    }

    func handleFlagsChanged(_ event: NSEvent) -> NSEvent? {
        guard event.window === SettingsWindowController.shared.window else {
            return event
        }

        let optionDown = event.modifierFlags.contains(.option)
        if optionDown != isOptionPressed {
            isOptionPressed = optionDown
            if optionDown {
                if !hasUnlockedInstall {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                        hasUnlockedInstall = true
                    }
                }
                hasTriggeredRingForPress = false
                scheduleLongPress()
            } else {
                cancelLongPress()
                scheduleReleaseDismiss()
            }
        }

        return event
    }

    func scheduleLongPress() {
        cancelLongPress()
        let workItem = DispatchWorkItem {
            guard isOptionPressed, !hasTriggeredRingForPress else { return }
            hasTriggeredRingForPress = true
            showRing()
            scheduleLongHoldDismiss()
        }
        longPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: workItem)
    }

    func cancelLongPress() {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
    }

    func scheduleLongHoldDismiss() {
        ringAutoDismissWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            guard isOptionPressed else { return }
            hideRing()
        }
        ringAutoDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: workItem)
    }

    func scheduleReleaseDismiss() {
        ringAutoDismissWorkItem?.cancel()
        ringReleaseWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            hideRing()
        }
        ringReleaseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    func showRing() {
        Task { @MainActor in
            OrbitWindowController.shared.show(at: NSEvent.mouseLocation)
        }
    }

    func hideRing() {
        Task { @MainActor in
            OrbitWindowController.shared.hide(activateSelected: false)
        }
    }

    func cancelAllTimers() {
        cancelLongPress()
        ringAutoDismissWorkItem?.cancel()
        ringAutoDismissWorkItem = nil
        ringReleaseWorkItem?.cancel()
        ringReleaseWorkItem = nil
    }
}

private extension OrbitSettingsView {
    func startInstall() {
        guard !isInstalling else { return }
        isInstalling = true
        installProgress = 0.05

        Task {
            do {
                try await OrbitInstaller.installOrbitApp { progress in
                    await MainActor.run {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            installProgress = progress
                        }
                    }
                }
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        installProgress = 1.0
                    }
                    isInstalling = false
                }
                try await Task.sleep(nanoseconds: 450_000_000)
                await MainActor.run {
                    installCompleted = true
                    transitionToIntroInstalled()
                }
            } catch {
                await MainActor.run {
                    isInstalling = false
                    installProgress = nil
                }
            }
        }
    }
}

// MARK: - Supporting Views

private struct OrbitBackdropView: View {
    var body: some View {
        SettingsColors.surface
    }
}

private struct OrbitIconView: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let image = OrbitResources.iconImage() {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(.original)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(hex: "1F1F1F"), Color(hex: "4A4A4A")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .overlay(
                        Text("O")
                            .font(.system(size: size * 0.5, weight: .bold))
                            .foregroundColor(.white)
                    )
            }
        }
        .frame(width: size, height: size)
    }
}

private struct OrbitInstallButton: View {
    let title: String
    let progress: Double?
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        let totalWidth: CGFloat = 200
        let height: CGFloat = 36
        let clamped = min(max(progress ?? 0, 0), 1)
        let fillWidth = totalWidth * CGFloat(clamped)
        let label = progress == nil ? title : "\(Int(clamped * 100))%"
        let baseColor = SettingsColors.surfaceVariant
        let fillColor = SettingsColors.textPrimary
        let labelColor = SettingsColors.textPrimary.opacity(progress == nil ? 0.9 : 0.35)
        let maskTextColor = SettingsColors.surface
        let indicatorColor = SettingsColors.surface.opacity(0.35)

        return Button(action: action) {
            ZStack {
                Capsule()
                    .fill(baseColor)

                if progress != nil {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: fillWidth, height: height)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle()
                        .fill(indicatorColor)
                        .frame(width: 2, height: height * 0.6)
                        .offset(x: max(fillWidth - 1, 0))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(labelColor)

                if progress != nil {
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(maskTextColor)
                        .mask(
                            Rectangle()
                                .frame(width: fillWidth, height: height)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        )
                }
            }
            .frame(width: totalWidth, height: height)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}
