// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PrivacySettingsView: View {
    @State private var ignoredApps: [IgnoredAppInfo] = DeckUserDefaults.ignoredApps
    @State private var showDuringScreenShare = DeckUserDefaults.showDuringScreenShare
    @State private var enableLinkPreview = DeckUserDefaults.enableLinkPreview
    @State private var ignoreSensitiveContent = DeckUserDefaults.ignoreSensitiveContent
    @State private var smartWindowTitleDetection = DeckUserDefaults.smartWindowTitleDetection
    @State private var ignoreBankCardNumbers = DeckUserDefaults.ignoreBankCardNumbers
    @State private var ignoreIdentityNumbers = DeckUserDefaults.ignoreIdentityNumbers
    @State private var diagnosticsUploadEnabled = DeckUserDefaults.diagnosticsUploadEnabled

    var body: some View {
        SettingsPage {
            SettingsSection(NSLocalizedString("隐私选项", comment: "Settings section: Privacy Options")) {
                SettingsToggleRow(
                    title: NSLocalizedString("允许在屏幕共享中显示", comment: "Allow display during screen sharing"),
                    subtitle: NSLocalizedString("关闭后，在屏幕共享、录屏或演示时，窗口不会被捕获", comment: "Allow display during screen sharing subtitle"),
                    isOn: $showDuringScreenShare
                )
                .onChange(of: showDuringScreenShare) { _, newValue in
                    DeckUserDefaults.showDuringScreenShare = newValue
                    MainWindowController.shared.configureWindowSharing()
                }

                SettingsToggleRow(
                    title: NSLocalizedString("生成链接预览", comment: "Generate link preview"),
                    subtitle: NSLocalizedString("开启后对链接生成预览，可能会影响一次性和敏感链接", comment: "Generate link preview subtitle"),
                    isOn: $enableLinkPreview
                )
                .onChange(of: enableLinkPreview) { _, newValue in
                    DeckUserDefaults.enableLinkPreview = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("忽略机密内容", comment: "Ignore secret content"),
                    subtitle: NSLocalizedString("检测到密码和敏感数据时不保存", comment: "Ignore secret content subtitle"),
                    isOn: $ignoreSensitiveContent
                )
                .onChange(of: ignoreSensitiveContent) { _, newValue in
                    DeckUserDefaults.ignoreSensitiveContent = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("智能窗口标题检测", comment: "Smart window title detection"),
                    subtitle: NSLocalizedString("检测窗口标题包含「密码」「登录」等敏感关键词时不保存", comment: "Smart window title detection subtitle"),
                    isOn: $smartWindowTitleDetection
                )
                .onChange(of: smartWindowTitleDetection) { _, newValue in
                    DeckUserDefaults.smartWindowTitleDetection = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("银行卡号检测", comment: "Bank card detection"),
                    subtitle: NSLocalizedString("检测到银行卡号时不保存（使用 Luhn 算法校验）", comment: "Bank card detection subtitle"),
                    isOn: $ignoreBankCardNumbers
                )
                .onChange(of: ignoreBankCardNumbers) { _, newValue in
                    DeckUserDefaults.ignoreBankCardNumbers = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("证件号检测", comment: "Identity number detection"),
                    subtitle: NSLocalizedString("检测身份证/护照/SSN 等证件号时不保存", comment: "Identity number detection subtitle"),
                    isOn: $ignoreIdentityNumbers,
                    showDivider: false
                )
                .onChange(of: ignoreIdentityNumbers) { _, newValue in
                    DeckUserDefaults.ignoreIdentityNumbers = newValue
                }
            }

            ignoredAppsSection

            SecuritySettingsSections()

            SettingsSection(
                NSLocalizedString("分析数据", comment: "Settings section: Analytics data"),
                footer: NSLocalizedString("仅上传最近 24 小时内的内存曲线数据及相关报错信息。", comment: "Only upload the last 24 hours of memory curves and related errors.")
                    + NSLocalizedString("所有上传数据均已脱敏处理，不会上传任何其他个人信息。", comment: "All uploaded data is anonymized and no other personal information is uploaded.")
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("上传分析数据", comment: "Upload analytics data"),
                    subtitle: NSLocalizedString("每天 15:00 自动上传分析数据（用于定位稳定性问题）", comment: "Auto upload analytics data daily at 3 PM"),
                    isOn: $diagnosticsUploadEnabled,
                    showDivider: false
                )
                .onChange(of: diagnosticsUploadEnabled) { _, newValue in
                    DiagnosticsUploadService.shared.setEnabled(newValue)
                }
            }
        }
    }

    private var ignoredAppsSection: some View {
        SettingsSection(
            NSLocalizedString("忽略应用程序", comment: "Settings section: Ignored Apps"),
            footer: NSLocalizedString("不要保存从以下应用程序复制的内容。", comment: "Don't save content copied from these apps.")
        ) {
            ForEach(Array(ignoredApps.enumerated()), id: \.element.id) { index, app in
                SettingsItemRow(
                    icon: SettingsItemIcon(source: .app(bundleIdentifier: app.bundleIdentifier, path: app.path, fallbackSymbol: "app.fill")),
                    title: app.name,
                    subtitle: app.bundleIdentifier
                ) {
                    SettingsIconButton(systemName: "minus.circle", help: NSLocalizedString("移除", comment: "Settings: remove from list")) {
                        ignoredApps.removeAll { $0.id == app.id }
                        DeckUserDefaults.ignoredApps = ignoredApps
                    }
                }
            }

            Button {
                addApp()
            } label: {
                SettingsAddRowLabel(title: NSLocalizedString("添加应用", comment: "Add app"))
            }
            .buttonStyle(.plain)
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let bundleIdentifier = Bundle(url: url)?.bundleIdentifier
            let exists = ignoredApps.contains { app in
                app.path == url.path || (bundleIdentifier != nil && app.bundleIdentifier == bundleIdentifier)
            }
            guard !exists else { continue }
            ignoredApps.append(IgnoredAppInfo(
                name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                bundleIdentifier: bundleIdentifier,
                path: url.path
            ))
        }
        DeckUserDefaults.ignoredApps = ignoredApps
    }
}

#Preview {
    PrivacySettingsView()
        .frame(width: 600, height: 700)
}
