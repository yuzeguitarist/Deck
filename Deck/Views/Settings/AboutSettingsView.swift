// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

// MARK: - About Settings

struct AboutSettingsView: View {
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                VStack(spacing: 12) {
                    AppIconView(size: 72)

                    VStack(spacing: 4) {
                        Text("Deck")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(SettingsColors.textPrimary)

                        Text(NSLocalizedString("A modern, native, privacy-first clipboard OS for macOS", comment: "App description"))
                            .font(.system(size: 13))
                            .foregroundStyle(SettingsColors.textSecondary)
                            .multilineTextAlignment(.center)

                        Text(String(format: NSLocalizedString("版本 %@ (%@)", comment: "Version info"), appVersion, buildNumber))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(SettingsColors.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(SettingsColors.surfaceVariant)
                            )
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 4)

                SettingsCard {
                    SettingsSection(NSLocalizedString("功能概览", comment: "About: Features Overview")) {
                        AboutFeatureRow(icon: "doc.on.clipboard", iconColor: .blue, title: NSLocalizedString("剪贴板历史", comment: "Feature: Clipboard History"), description: NSLocalizedString("自动保存文本、图片、文件、颜色等内容", comment: "Clipboard history description"))
                        AboutFeatureRow(icon: "magnifyingglass", iconColor: .purple, title: NSLocalizedString("快速搜索", comment: "Feature: Quick Search"), description: NSLocalizedString("关键词搜索、正则匹配、类型筛选", comment: "Quick search description"))
                        AboutFeatureRow(icon: "tag.fill", iconColor: .orange, title: NSLocalizedString("智能分类", comment: "Feature: Smart Categories"), description: NSLocalizedString("自动识别内容类型，支持自定义标签分组", comment: "Smart categories description"))
                        AboutFeatureRow(icon: "lock.shield.fill", iconColor: .green, title: NSLocalizedString("隐私保护", comment: "Feature: Privacy Protection"), description: NSLocalizedString("Touch ID 验证，数据加密存储", comment: "Privacy protection description"))
                        AboutFeatureRow(icon: "wand.and.stars", iconColor: .pink, title: NSLocalizedString("智能规则", comment: "Feature: Smart Rules"), description: NSLocalizedString("自动化工作流，支持条件匹配和动作执行", comment: "Smart rules description"))
                        AboutFeatureRow(icon: "scroll", iconColor: .indigo, title: NSLocalizedString("脚本插件", comment: "Feature: Script Plugins"), description: NSLocalizedString("JavaScript 自定义文本转换脚本", comment: "Script plugins description"))
                        AboutFeatureRow(icon: "sparkles.rectangle.stack", iconColor: .cyan, title: NSLocalizedString("上下文感知", comment: "Feature: Context Aware"), description: NSLocalizedString("根据当前应用智能排序剪贴板内容", comment: "Context aware description"))
                        AboutFeatureRow(icon: "link.badge.plus", iconColor: .teal, title: NSLocalizedString("链接净化", comment: "Feature: Link Cleaner"), description: NSLocalizedString("自动移除追踪参数，保护隐私", comment: "Link cleaner description"))
                        AboutFeatureRow(icon: "function", iconColor: .yellow, title: NSLocalizedString("即时计算", comment: "Feature: Instant Calculation"), description: NSLocalizedString("复制数学表达式自动显示计算结果", comment: "Instant calculation description"), showDivider: false)
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("快捷键", comment: "About: Shortcuts")) {
                        SettingsShortcutsRow(shortcuts: [
                            ("⌘P", NSLocalizedString("呼出面板", comment: "Shortcut: Show panel")),
                            ("↑↓←→", NSLocalizedString("导航选择", comment: "Shortcut: Navigate")),
                            ("⏎", NSLocalizedString("粘贴", comment: "Shortcut: Paste"))
                        ])
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("支持作者", comment: "About: Support author section")) {
                        SettingsButtonRow(
                            title: NSLocalizedString("官网支持开发", comment: "About: Support on website title"),
                            subtitle: NSLocalizedString("在官网查看定价与支持选项", comment: "About: Support on website subtitle"),
                            buttonTitle: NSLocalizedString("打开", comment: "About: Open feedback email")
                        ) {
                            NSWorkspace.shared.open(DeckSupportLinks.localizedSupportDevelopmentURL)
                        }

                        SettingsButtonRow(
                            title: NSLocalizedString("GitHub", comment: "About: GitHub repository link title"),
                            subtitle: NSLocalizedString("在 GitHub 查看源码并加星", comment: "About: GitHub repository link subtitle"),
                            buttonTitle: NSLocalizedString("打开", comment: "About: Open feedback email"),
                            showDivider: false
                        ) {
                            NSWorkspace.shared.open(DeckSupportLinks.githubRepositoryURL)
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("更新与反馈", comment: "About: Updates & Feedback")) {
                        SettingsButtonRow(
                            icon: "arrow.down.circle",
                            iconColor: SettingsColors.accent,
                            title: NSLocalizedString("检查更新", comment: "About: Check for updates title"),
                            subtitle: NSLocalizedString("每日 20:00 自动检查更新", comment: "About: Auto update schedule"),
                            buttonTitle: NSLocalizedString("检查", comment: "About: Check button")
                        ) {
                            checkForUpdates()
                        }

                        SettingsButtonRow(
                            icon: "questionmark.bubble",
                            iconColor: SettingsColors.accent,
                            title: NSLocalizedString("问卷调查", comment: "About: Survey title"),
                            subtitle: NSLocalizedString("花 1 分钟告诉我们您的使用体验，帮助我们改进服务质量", comment: "About: Survey subtitle"),
                            buttonTitle: NSLocalizedString("打开", comment: "About: Open survey")
                        ) {
                            NSWorkspace.shared.open(DeckSupportLinks.localizedSurveyURL)
                        }

                        SettingsButtonRow(
                            icon: "paperplane",
                            iconColor: SettingsColors.accent,
                            title: NSLocalizedString("提交反馈", comment: "About: Submit feedback title"),
                            buttonTitle: NSLocalizedString("打开", comment: "About: Open feedback email"),
                            showDivider: false
                        ) {
                            FeedbackEmailService.shared.composeFeedbackEmail(source: .settings)
                        }
                    }
                }

                Text(Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "Copyright © 2024–2026 Yuze Pan. 保留一切权利。")
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsColors.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
        }
    }

    private func checkForUpdates() {
        Task { @MainActor in
            if let update = await UpdateService.shared.checkForUpdates(trigger: .settings) {
                UpdatePromptWindowController.shared.show(update: update)
                return
            }

            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = NSLocalizedString("已是最新版本", comment: "About: up to date title")
            alert.informativeText = NSLocalizedString("当前已是最新版本。", comment: "About: up to date message")
            alert.addButton(withTitle: NSLocalizedString("确定", comment: "Common: OK"))
            alert.runModal()
        }
    }
}
