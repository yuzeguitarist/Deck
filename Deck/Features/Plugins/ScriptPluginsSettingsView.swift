// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct ScriptPluginsSettingsView: View {
    @State private var pluginService = ScriptPluginService.shared
    @State private var timeout = DeckUserDefaults.scriptTimeout
    @State private var publishError: String?
    private let maxInputLength = DeckUserDefaults.scriptMaxInputLength
    private let pluginStoreURL = URL(string: "https://deckclip.app/plugins")!

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .scriptPlugins,
                subtitle: NSLocalizedString("使用 JavaScript 转换文本", comment: "Script plugins description")
            )

            SettingsSection(
                NSLocalizedString("已安装插件", comment: "Installed plugins"),
                footer: NSLocalizedString("仅安装来自可信来源的插件。", comment: "Only install scripts from trusted sources")
            ) {
                if pluginService.plugins.isEmpty {
                    SettingsEmptyRow(title: NSLocalizedString("没有插件", comment: "No script plugins installed"))
                    SettingsDivider()
                }
                ForEach(pluginService.plugins) { plugin in
                    ScriptPluginRow(plugin: plugin) { message in
                        publishError = message
                    }
                }
                SettingsLinkRow(
                    title: NSLocalizedString("浏览插件商店", comment: "Script plugins: browse the store"),
                    icon: SettingsItemIcon(source: .symbol("bag")),
                    opensExternally: true,
                    showDivider: false
                ) {
                    NSWorkspace.shared.open(pluginStoreURL)
                }
            } accessory: {
                SettingsIconButton(systemName: "arrow.clockwise", help: NSLocalizedString("刷新插件列表", comment: "Reload plugins")) {
                    pluginService.reloadPlugins()
                }
            }

            SettingsSection(NSLocalizedString("插件文件夹", comment: "Script plugins: folder section")) {
                SettingsRow(title: NSLocalizedString("打开插件文件夹", comment: "Open scripts directory"), subtitle: pluginService.scriptsPath) {
                    Button(NSLocalizedString("打开", comment: "Open")) {
                        pluginService.openScriptsDirectory()
                    }
                    .buttonStyle(SettingsButtonStyle())
                }
                SettingsLinkRow(
                    title: NSLocalizedString("创建脚本插件", comment: "Creating script plugins"),
                    showDivider: false
                ) {
                    SettingsNavigationState.shared.push(.pluginGuide)
                }
            }

            SettingsSection(NSLocalizedString("安全设置", comment: "Security settings")) {
                SettingsPickerRow(
                    title: NSLocalizedString("运行时限", comment: "Execution timeout"),
                    subtitle: NSLocalizedString("达到时限后停止运行插件", comment: "Scripts are terminated after timeout"),
                    selection: $timeout,
                    options: [1, 2, 3, 5, 10, 15, 30].map { ($0, String.localizedStringWithFormat(NSLocalizedString("%d 秒", comment: "Seconds"), $0)) },
                    unlistedSelectionTitle: String.localizedStringWithFormat(NSLocalizedString("%d 秒", comment: "Seconds"), timeout)
                )
                .onChange(of: timeout) { _, newValue in
                    DeckUserDefaults.scriptTimeout = newValue
                }
                SettingsValueRow(
                    title: NSLocalizedString("文本长度上限", comment: "Max input/output length"),
                    subtitle: NSLocalizedString("不处理超过此长度的文本", comment: "Input/output exceeding limit will be rejected"),
                    value: Self.formatBytes(maxInputLength),
                    showDivider: false
                )
            }
        }
        .alert(
            NSLocalizedString("无法打开发布页", comment: "Script plugin publish alert title"),
            isPresented: Binding(get: { publishError != nil }, set: { if !$0 { publishError = nil } })
        ) {
            Button(NSLocalizedString("确定", comment: "Common: OK"), role: .cancel) {}
        } message: {
            Text(publishError ?? "")
        }
    }

    static func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_000_000 {
            return "\(bytes / 1_000_000) MB"
        } else if bytes >= 1_000 {
            return "\(bytes / 1_000) KB"
        } else {
            return "\(bytes) B"
        }
    }
}

private struct ScriptPluginRow: View {
    let plugin: ScriptPlugin
    let onPublishError: (String) -> Void
    @State private var isNetworkAuthorized: Bool

    init(plugin: ScriptPlugin, onPublishError: @escaping (String) -> Void) {
        self.plugin = plugin
        self.onPublishError = onPublishError
        _isNetworkAuthorized = State(initialValue: plugin.isNetworkAuthorized)
    }

    var body: some View {
        SettingsItemRow(
            icon: SettingsItemIcon(source: .tile(symbol: plugin.displayIcon, top: "FFD45C", bottom: "F2A900")),
            title: plugin.name,
            subtitle: subtitle
        ) {
            SettingsMoreButton(entries: menu)
        }
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let description = plugin.description, !description.isEmpty { parts.append(description) }
        if plugin.requiresNetwork {
            parts.append(isNetworkAuthorized
                ? NSLocalizedString("已允许访问网络", comment: "Network access authorized")
                : NSLocalizedString("需要访问网络", comment: "Script plugins: needs network permission"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func menu() -> [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = []
        if plugin.requiresNetwork {
            entries.append(.item(NSLocalizedString("允许访问网络", comment: "Script plugins: allow network"), icon: .symbol("network"), isChecked: isNetworkAuthorized) {
                isNetworkAuthorized.toggle()
                if isNetworkAuthorized {
                    ScriptPluginService.shared.authorizeNetworkPermission(for: plugin.id)
                } else {
                    ScriptPluginService.shared.revokeNetworkPermission(for: plugin.id)
                }
            })
        }
        entries.append(.item(NSLocalizedString("在 Finder 中显示", comment: "Show in Finder"), icon: .symbol("folder")) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: plugin.scriptPath)])
        })
        entries.append(.item(NSLocalizedString("发布到插件商店", comment: "Script plugins: publish to the store"), icon: .symbol("bag")) {
            Task(priority: .userInitiated) {
                do {
                    try ScriptPluginService.shared.openPublishPage(for: plugin.id)
                } catch {
                    onPublishError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
            }
        })
        return entries
    }
}
