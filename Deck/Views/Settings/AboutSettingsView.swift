// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

// MARK: - About Settings

struct AboutSettingsView: View {
    private enum UpdateState: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case failed(String)
    }

    @State private var updateState: UpdateState = .idle
    @State private var availableUpdate: UpdateInfo?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                title: "Deck",
                subtitle: NSLocalizedString("A modern, native, privacy-first clipboard OS for macOS", comment: "App description")
            ) {
                AppIconView(size: SettingsMetrics.headerIconSize + 8)
            }
            .overlay(alignment: .bottom) {
                Text(String(format: NSLocalizedString("版本 %@ (%@)", comment: "Version info"), appVersion, buildNumber))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textTertiary)
                    .textSelection(.enabled)
                    .offset(y: 18)
            }
            .padding(.bottom, 14)

            SettingsSection(NSLocalizedString("更新与反馈", comment: "About: Updates & Feedback")) {
                SettingsRow(
                    title: NSLocalizedString("检查更新", comment: "About: Check for updates title"),
                    subtitle: updateSubtitle
                ) {
                    switch updateState {
                    case .checking:
                        ProgressView()
                            .controlSize(.small)
                    case .available:
                        Button(NSLocalizedString("立即更新", comment: "Update: install button")) {
                            if let availableUpdate {
                                UpdatePromptWindowController.shared.show(update: availableUpdate)
                            }
                        }
                        .buttonStyle(SettingsButtonStyle(role: .primary))
                    default:
                        Button(NSLocalizedString("检查", comment: "About: Check button")) {
                            checkForUpdates()
                        }
                        .buttonStyle(SettingsButtonStyle())
                    }
                }

                SettingsLinkRow(
                    title: NSLocalizedString("问卷调查", comment: "About: Survey title"),
                    subtitle: NSLocalizedString("花 1 分钟告诉我们您的使用体验，帮助我们改进服务质量", comment: "About: Survey subtitle"),
                    opensExternally: true
                ) {
                    NSWorkspace.shared.open(DeckSupportLinks.localizedSurveyURL)
                }

                SettingsLinkRow(
                    title: NSLocalizedString("提交反馈", comment: "About: Submit feedback title"),
                    opensExternally: true,
                    showDivider: false
                ) {
                    FeedbackEmailService.shared.composeFeedbackEmail(source: .settings)
                }
            }

            SettingsSection(NSLocalizedString("支持作者", comment: "About: Support author section")) {
                SettingsLinkRow(
                    title: NSLocalizedString("官网支持开发", comment: "About: Support on website title"),
                    subtitle: NSLocalizedString("在官网查看定价与支持选项", comment: "About: Support on website subtitle"),
                    opensExternally: true
                ) {
                    NSWorkspace.shared.open(DeckSupportLinks.localizedSupportDevelopmentURL)
                }

                SettingsLinkRow(
                    title: NSLocalizedString("GitHub", comment: "About: GitHub repository link title"),
                    subtitle: NSLocalizedString("在 GitHub 查看源码并加星", comment: "About: GitHub repository link subtitle"),
                    opensExternally: true,
                    showDivider: false
                ) {
                    NSWorkspace.shared.open(DeckSupportLinks.githubRepositoryURL)
                }
            }

            Text(Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "Copyright © 2024–2026 Yuze Pan. 保留一切权利。")
                .font(.system(size: 11))
                .foregroundStyle(SettingsColors.textTertiary)
                .frame(maxWidth: .infinity)
        }
    }

    private var updateSubtitle: String {
        switch updateState {
        case .idle:
            return NSLocalizedString("每日 20:00 自动检查更新", comment: "About: Auto update schedule")
        case .checking:
            return NSLocalizedString("正在检查更新…", comment: "Update: checking")
        case .upToDate:
            return NSLocalizedString("已是最新版本", comment: "About: up to date title")
        case .available(let version):
            return String(format: NSLocalizedString("发现新版本：%@", comment: "Update: new version found"), version)
        case .failed(let message):
            return message
        }
    }

    private func checkForUpdates() {
        updateState = .checking
        Task { @MainActor in
            if let update = await UpdateService.shared.checkForUpdates(trigger: .settings) {
                availableUpdate = update
                updateState = .available(update.version.description)
            } else if let error = UpdateService.shared.lastError, !error.isEmpty {
                updateState = .failed(error)
            } else {
                updateState = .upToDate
            }
        }
    }
}
