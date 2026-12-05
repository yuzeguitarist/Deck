// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct OrbitSettingsView: View {
    @State private var installedURL = OrbitInstaller.installedAppURL()
    @State private var installProgress: Double?
    @State private var installError: String?

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                title: NSLocalizedString("Deck x Orbit", comment: "Branding: Deck x Orbit"),
                subtitle: NSLocalizedString("长按 option ⌥ 按键，Orbit 圆环弹出后可松开", comment: "Orbit hint: long press option key")
            ) {
                OrbitIcon()
            }

            SettingsSection("Orbit", footer: installError) {
                SettingsRow(
                    title: "Orbit",
                    subtitle: installedURL.map { $0.path },
                    showDivider: false
                ) {
                    if let progress = installProgress {
                        HStack(spacing: 8) {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(width: 120)
                            Text("\(Int(progress * 100))%")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(SettingsColors.textSecondary)
                        }
                    } else if let installedURL {
                        HStack(spacing: 8) {
                            SettingsStatusLabel(state: .on, text: NSLocalizedString("已安装", comment: "Orbit: installed"))
                            Button(NSLocalizedString("打开", comment: "Open")) {
                                NSWorkspace.shared.openApplication(at: installedURL, configuration: NSWorkspace.OpenConfiguration())
                            }
                            .buttonStyle(SettingsButtonStyle())
                        }
                    } else {
                        Button(NSLocalizedString("安装", comment: "AI settings: install tool")) {
                            install()
                        }
                        .buttonStyle(SettingsButtonStyle(role: .primary))
                    }
                }
            }
        }
        .onAppear {
            installedURL = OrbitInstaller.installedAppURL()
        }
    }

    private func install() {
        installError = nil
        installProgress = 0.02
        Task {
            do {
                try await OrbitInstaller.installOrbitApp { value in
                    await MainActor.run { installProgress = value }
                }
                installProgress = nil
                installedURL = OrbitInstaller.installedAppURL()
            } catch {
                installProgress = nil
                installError = error.localizedDescription
            }
        }
    }
}

private struct OrbitIcon: View {
    var body: some View {
        if let image = OrbitResources.iconImage() {
            Image(nsImage: image)
                .resizable()
                .renderingMode(.original)
                .aspectRatio(contentMode: .fit)
        } else {
            SettingsTabIcon(tab: .orbit, size: SettingsMetrics.headerIconSize)
        }
    }
}
