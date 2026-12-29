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
    @State private var reportPreview: String?

    var body: some View {
        SettingsPage {
            SettingsSection(NSLocalizedString("隐私选项", comment: "Settings section: Privacy Options")) {
                SettingsToggleRow(
                    title: NSLocalizedString("允许在屏幕共享中显示", comment: "Allow display during screen sharing"),
                    subtitle: NSLocalizedString("在屏幕共享、录屏和演示时显示 Deck", comment: "Allow display during screen sharing subtitle"),
                    isOn: $showDuringScreenShare
                )
                .onChange(of: showDuringScreenShare) { _, newValue in
                    DeckUserDefaults.showDuringScreenShare = newValue
                    MainWindowController.shared.configureWindowSharing()
                    PreviewWindowController.shared.configureWindowSharing()
                    PasteQueueHUDController.shared.configureWindowSharing()
                    DeckPanelTooltipController.configureWindowSharingIfInitialized(newValue ? .readOnly : .none)
                    CursorAssistantController.shared.configureWindowSharing()
                    QRCodeWindowController.shared.configureWindowSharing()
                    OrbitWindowController.shared.configureWindowSharing()
                    AIChatWindowController.shared.configureWindowSharing()
                    LANSharingAlertController.shared.configureWindowSharing()
                }

                SettingsToggleRow(
                    title: NSLocalizedString("显示链接预览", comment: "Generate link preview"),
                    subtitle: NSLocalizedString("Deck 会打开复制的链接以获取预览。一次性链接可能因此失效。", comment: "Generate link preview subtitle"),
                    isOn: $enableLinkPreview
                )
                .onChange(of: enableLinkPreview) { _, newValue in
                    DeckUserDefaults.enableLinkPreview = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("忽略机密内容", comment: "Ignore secret content"),
                    subtitle: NSLocalizedString("不保存密码和其他机密内容", comment: "Ignore secret content subtitle"),
                    isOn: $ignoreSensitiveContent
                )
                .onChange(of: ignoreSensitiveContent) { _, newValue in
                    DeckUserDefaults.ignoreSensitiveContent = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("忽略敏感窗口", comment: "Smart window title detection"),
                    subtitle: NSLocalizedString("不保存从标题包含“密码”或“登录”等字词的窗口复制的内容", comment: "Smart window title detection subtitle"),
                    isOn: $smartWindowTitleDetection
                )
                .onChange(of: smartWindowTitleDetection) { _, newValue in
                    DeckUserDefaults.smartWindowTitleDetection = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("忽略银行卡号", comment: "Bank card detection"),
                    isOn: $ignoreBankCardNumbers
                )
                .onChange(of: ignoreBankCardNumbers) { _, newValue in
                    DeckUserDefaults.ignoreBankCardNumbers = newValue
                }

                SettingsToggleRow(
                    title: NSLocalizedString("忽略证件号码", comment: "Identity number detection"),
                    subtitle: NSLocalizedString("不保存包含身份证或护照等证件号码的内容", comment: "Identity number detection subtitle"),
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
                attributedFooter: Self.analyticsFooter
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("共享分析数据", comment: "Upload analytics data"),
                    subtitle: DiagnosticsUploadService.isConfigured
                        ? NSLocalizedString("每天自动发送分析数据，帮助改进 Deck 的稳定性", comment: "Auto upload analytics data daily at 3 PM")
                        : NSLocalizedString("此版本未配置分析数据上传。", comment: "Analytics unavailable in this build"),
                    isOn: Binding {
                        diagnosticsUploadEnabled
                    } set: { enabled in
                        DiagnosticsUploadService.shared.setEnabled(enabled)
                        diagnosticsUploadEnabled = DeckUserDefaults.diagnosticsUploadEnabled
                    },
                    showDivider: false
                )
                .disabled(!DiagnosticsUploadService.isConfigured && !diagnosticsUploadEnabled)
            } accessory: {
                if diagnosticsUploadEnabled, let recorder = Diagnostics.current {
                    Button(NSLocalizedString("预览", comment: "Preview analytics reports")) {
                        Task {
                            let preview = await recorder.preview()
                            if Diagnostics.current === recorder { reportPreview = preview }
                        }
                    }
                    .buttonStyle(SettingsQuietButtonStyle())
                }
            }
            .sheet(isPresented: Binding { reportPreview != nil } set: { if !$0 { reportPreview = nil } }) {
                VStack(alignment: .leading, spacing: SettingsMetrics.rowSpacing) {
                    HStack {
                        Text(NSLocalizedString("分析数据", comment: "Settings section: Analytics data"))
                            .font(.headline)
                        Spacer()
                        Button(NSLocalizedString("关闭", comment: "Close")) { reportPreview = nil }
                            .buttonStyle(SettingsButtonStyle())
                            .keyboardShortcut(.cancelAction)
                    }
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: reportPreview ?? "")
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .padding(SettingsMetrics.contentHorizontalPadding)
                .frame(width: 520, height: 420)
            }
        }
    }

    private static let analyticsFooter: AttributedString = {
        var note = AttributedString(NSLocalizedString("按天汇总功能使用次数、结果、耗时、资源用量、异常退出和报错位置。包含辅助功能和输入监控权限、历史加密开关、历史密钥的钥匙串操作结果、版本、处理器架构和随机标识符。不含密钥、剪贴板内容、搜索词、对话或日志正文。关闭后清除待发送报告。", comment: "Footer of the analytics data setting: what the daily report contains."))
        var policy = AttributedString(NSLocalizedString("查看隐私政策…", comment: "Link after the analytics disclosure"))
        policy.link = DeckSupportLinks.legal("privacy")
        note += AttributedString(" ") + policy
        return note
    }()

    private var ignoredAppsSection: some View {
        SettingsSection(
            NSLocalizedString("忽略的 App", comment: "Settings section: Ignored Apps"),
            footer: NSLocalizedString("不保存从这些 App 复制的内容。", comment: "Don't save content copied from these apps.")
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
                SettingsAddRowLabel(title: NSLocalizedString("添加 App", comment: "Add app"))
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
