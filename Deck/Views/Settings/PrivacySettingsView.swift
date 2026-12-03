// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import UniformTypeIdentifiers

struct PrivacySettingsView: View {
    @Environment(\.colorScheme) var colorScheme

    @State private var selectedApp: String? = nil
    @State private var ignoredApps: [IgnoredAppInfo] = DeckUserDefaults.ignoredApps
    @State private var showDuringScreenShare = DeckUserDefaults.showDuringScreenShare
    @State private var enableLinkPreview = DeckUserDefaults.enableLinkPreview
    @State private var ignoreSensitiveContent = DeckUserDefaults.ignoreSensitiveContent
    @State private var smartWindowTitleDetection = DeckUserDefaults.smartWindowTitleDetection
    @State private var ignoreBankCardNumbers = DeckUserDefaults.ignoreBankCardNumbers
    @State private var ignoreIdentityNumbers = DeckUserDefaults.ignoreIdentityNumbers
    @State private var diagnosticsUploadEnabled = DeckUserDefaults.diagnosticsUploadEnabled

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("隐私选项", comment: "Settings section: Privacy Options")) {
                        SettingsToggleRow(
                            icon: "rectangle.inset.filled.and.person.filled",
                            iconColor: .blue,
                            title: NSLocalizedString("允许在屏幕共享中显示", comment: "Allow display during screen sharing"),
                            subtitle: NSLocalizedString("关闭后，在屏幕共享、录屏或演示时，窗口不会被捕获", comment: "Allow display during screen sharing subtitle"),
                            isOn: $showDuringScreenShare
                        )
                        .onChange(of: showDuringScreenShare) { _, newValue in
                            DeckUserDefaults.showDuringScreenShare = newValue
                            MainWindowController.shared.configureWindowSharing()
                        }

                        SettingsToggleRow(
                            icon: "link",
                            iconColor: .cyan,
                            title: NSLocalizedString("生成链接预览", comment: "Generate link preview"),
                            subtitle: NSLocalizedString("开启后对链接生成预览，可能会影响一次性和敏感链接", comment: "Generate link preview subtitle"),
                            isOn: $enableLinkPreview
                        )
                        .onChange(of: enableLinkPreview) { _, newValue in
                            DeckUserDefaults.enableLinkPreview = newValue
                        }

                        SettingsToggleRow(
                            icon: "eye.slash",
                            iconColor: .red,
                            title: NSLocalizedString("忽略机密内容", comment: "Ignore secret content"),
                            subtitle: NSLocalizedString("检测到密码和敏感数据时不保存", comment: "Ignore secret content subtitle"),
                            isOn: $ignoreSensitiveContent
                        )
                        .onChange(of: ignoreSensitiveContent) { _, newValue in
                            DeckUserDefaults.ignoreSensitiveContent = newValue
                        }

                        SettingsToggleRow(
                            icon: "text.magnifyingglass",
                            iconColor: .orange,
                            title: NSLocalizedString("智能窗口标题检测", comment: "Smart window title detection"),
                            subtitle: NSLocalizedString("检测窗口标题包含「密码」「登录」等敏感关键词时不保存", comment: "Smart window title detection subtitle"),
                            isOn: $smartWindowTitleDetection
                        )
                        .onChange(of: smartWindowTitleDetection) { _, newValue in
                            DeckUserDefaults.smartWindowTitleDetection = newValue
                        }

                        SettingsToggleRow(
                            icon: "creditcard.trianglebadge.exclamationmark",
                            iconColor: .purple,
                            title: NSLocalizedString("银行卡号检测", comment: "Bank card detection"),
                            subtitle: NSLocalizedString("检测到银行卡号时不保存（使用 Luhn 算法校验）", comment: "Bank card detection subtitle"),
                            isOn: $ignoreBankCardNumbers
                        )
                        .onChange(of: ignoreBankCardNumbers) { _, newValue in
                            DeckUserDefaults.ignoreBankCardNumbers = newValue
                        }

                        SettingsToggleRow(
                            icon: "person.text.rectangle",
                            iconColor: .indigo,
                            title: NSLocalizedString("证件号检测", comment: "Identity number detection"),
                            subtitle: NSLocalizedString("检测身份证/护照/SSN 等证件号时不保存", comment: "Identity number detection subtitle"),
                            isOn: $ignoreIdentityNumbers,
                            showDivider: false
                        )
                        .onChange(of: ignoreIdentityNumbers) { _, newValue in
                            DeckUserDefaults.ignoreIdentityNumbers = newValue
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("分析数据", comment: "Settings section: Analytics data")) {
                        SettingsToggleRow(
                            icon: "chart.line.uptrend.xyaxis",
                            iconColor: .teal,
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

                SettingsCard {
                    SettingsInfoContent(
                        icon: "shield.lefthalf.filled",
                        iconColor: .green,
                        title: NSLocalizedString("上传分析数据说明", comment: "Upload analytics data notes title"),
                        items: [
                            NSLocalizedString("仅上传最近 24 小时内的内存曲线数据及相关报错信息。", comment: "Only upload the last 24 hours of memory curves and related errors."),
                            NSLocalizedString("所有上传数据均已脱敏处理，不会上传任何其他个人信息。", comment: "All uploaded data is anonymized and no other personal information is uploaded.")
                        ]
                    )
                }

                SettingsSection(
                    NSLocalizedString("忽略应用程序", comment: "Settings section: Ignored Apps"),
                    subtitle: NSLocalizedString("不要保存从以下应用程序复制的内容。", comment: "Don't save content copied from these apps.")
                ) {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(spacing: 0) {
                            if ignoredApps.isEmpty {
                                HStack {
                                    Spacer()
                                    VStack(spacing: 8) {
                                        Image(systemName: "app.dashed")
                                            .font(.system(size: 24))
                                            .foregroundStyle(SettingsColors.textTertiary)
                                        Text(NSLocalizedString("暂无忽略的应用", comment: "No ignored apps"))
                                            .font(.system(size: 13))
                                            .foregroundStyle(SettingsColors.textSecondary)
                                    }
                                    .padding(.vertical, 24)
                                    Spacer()
                                }
                            } else {
                                ForEach(ignoredApps) { app in
                                    IgnoredAppRow(
                                        appInfo: app,
                                        isSelected: selectedApp == app.id,
                                        onSelect: { selectedApp = app.id },
                                        onDelete: {
                                            ignoredApps.removeAll { $0.id == app.id }
                                            DeckUserDefaults.ignoredApps = ignoredApps
                                        }
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                    }
                } accessory: {
                    SettingsIconButton(systemName: "plus", help: NSLocalizedString("添加应用", comment: "Add app")) {
                        addApp()
                    }
                }
            }
        }
    }

    // MARK: - Add App

    private func addApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        if panel.runModal() == .OK, let url = panel.url {
            let appName = url.deletingPathExtension().lastPathComponent
            let appPath = url.path

            var bundleIdentifier: String? = nil
            if let bundle = Bundle(url: url) {
                bundleIdentifier = bundle.bundleIdentifier
            }

            let exists = ignoredApps.contains { app in
                app.path == appPath || (bundleIdentifier != nil && app.bundleIdentifier == bundleIdentifier)
            }

            if !exists {
                let appInfo = IgnoredAppInfo(
                    name: appName,
                    bundleIdentifier: bundleIdentifier,
                    path: appPath
                )
                ignoredApps.insert(appInfo, at: 0)
                DeckUserDefaults.ignoredApps = ignoredApps
            }
        }
    }

}

// MARK: - Ignored App Row

struct IgnoredAppRow: View {
    let appInfo: IgnoredAppInfo
    let isSelected: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            if let appIcon = getAppIcon(for: appInfo) {
                Image(nsImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: getFallbackIcon(for: appInfo.name))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .foregroundStyle(SettingsColors.textSecondary)
            }

            Text(appInfo.name)
                .font(.system(size: 13))
                .foregroundStyle(SettingsColors.textPrimary)

            Spacer()

            if isHovering {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(SettingsColors.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? SettingsColors.sidebarSelected : (isHovering ? SettingsColors.sidebarHover : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private func getAppIcon(for appInfo: IgnoredAppInfo) -> NSImage? {
        if FileManager.default.fileExists(atPath: appInfo.path) {
            let icon = IconCache.shared.icon(forFile: appInfo.path)
            if icon.size.width > 0 {
                return icon
            }
        }

        if let bundleId = appInfo.bundleIdentifier,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            return IconCache.shared.icon(forFile: appURL.path)
        }

        return nil
    }

    private func getFallbackIcon(for appName: String) -> String {
        if appName.contains("密码") || appName.lowercased().contains("password") {
            return "key.fill"
        } else if appName.contains("钥匙串") || appName.lowercased().contains("keychain") {
            return "key.icloud.fill"
        }
        return "app.fill"
    }
}

#Preview {
    PrivacySettingsView()
        .frame(width: 450, height: 600)
}
