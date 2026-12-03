// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct ScriptPluginsSettingsView: View {
    @State private var pluginService = ScriptPluginService.shared
    @State private var timeout = DeckUserDefaults.scriptTimeout
    @State private var maxInputLength = DeckUserDefaults.scriptMaxInputLength
    @State private var publishingPluginId: String?
    @State private var publishErrorMessage = ""
    @State private var isShowingPublishError = false
    @AppStorage("scriptPluginStoreBannerDismissed") private var storeBannerDismissed = false
    private let pluginStoreURL = URL(string: "https://apps.deckclip.app")!
    private let manifestExample = """
{
  "name": "URL 清理器",
  "description": "移除常见追踪参数，保留干净链接",
  "author": "YourName",
  "main": "index.js",
  "icon": "link",
  "permissions": { "network": false }
}
"""
    private let scriptExample = """
function transform(input) {
  const text = String(input || "").trim();
  if (!text) return "";

  try {
    const url = new URL(text);
    ["utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "gclid", "fbclid"]
      .forEach((key) => url.searchParams.delete(key));
    url.hash = "";
    return url.toString();
  } catch (_) {
    return text;
  }
}
"""
    private let pluginFolderExample = NSLocalizedString(
        """
my-clean-url/
  manifest.json
  index.js
""",
        comment: "Script plugin folder structure example"
    )
    private let manifestFieldsGuide = NSLocalizedString(
        """
name: 插件显示名（会显示在"已安装插件"里）
description: 一句话说明用途
author: 作者名（建议填你自己，避免和默认示例重名）
main: 入口脚本文件名，通常是 index.js
icon: SF Symbol 图标名，例如 link、doc.text
permissions.network: 是否允许网络请求
  false: 最安全，默认推荐
  true: 还需要在"已安装插件"里手动授权开关
""",
        comment: "Script plugin manifest field guide"
    )
    private let scriptContractGuide = NSLocalizedString(
        """
transform(input) 必须存在，否则会报错
input 是文本，建议先 String(input || "")
return 必须是可转成字符串的结果
可用内置能力：
- Deck.detectURLs(text) 提取 URL（按行返回）
- Deck.detectEmails(text) 提取邮箱（按行返回）
- Deck.shouldStop() / Deck.checkInterrupt() 长循环时可主动中断
- btoa() / atob() Base64 编解码
""",
        comment: "Script plugin contract and built-in API guide"
    )

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                if !storeBannerDismissed {
                    SettingsCard {
                        HStack(spacing: 12) {
                            Image(systemName: "bag.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(SettingsColors.textSecondary)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(NSLocalizedString("Deck 脚本插件商店已上线", comment: "Script plugin store banner title"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(SettingsColors.textPrimary)
                                Text(NSLocalizedString("浏览并下载社区创建的脚本插件，一键安装即可使用。", comment: "Script plugin store banner subtitle"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .lineLimit(2)
                            }

                            Spacer(minLength: 4)

                            Button {
                                NSWorkspace.shared.open(pluginStoreURL)
                            } label: {
                                Text(NSLocalizedString("前往商店", comment: "Script plugin store banner button"))
                            }
                            .buttonStyle(SettingsPrimaryButtonStyle())

                            Button {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    storeBannerDismissed = true
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(SettingsColors.textTertiary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(NSLocalizedString("关闭", comment: "Dismiss"))
                        }
                        .padding(14)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                SettingsSection(NSLocalizedString("已安装插件", comment: "Installed plugins")) {
                    VStack(alignment: .leading, spacing: 0) {
                        if pluginService.plugins.isEmpty {
                            HStack {
                                Spacer()
                                VStack(spacing: 8) {
                                    Image(systemName: "scroll")
                                        .font(.system(size: 24))
                                        .foregroundStyle(SettingsColors.textTertiary)
                                    Text(NSLocalizedString("没有安装脚本插件", comment: "No script plugins installed"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(SettingsColors.textSecondary)
                                }
                                .padding(.vertical, 24)
                                Spacer()
                            }
                        } else {
                            ForEach(Array(pluginService.plugins.enumerated()), id: \.element.id) { index, plugin in
                                PluginRow(
                                    plugin: plugin,
                                    isPublishing: publishingPluginId == plugin.id
                                ) {
                                    openPublishPage(for: plugin)
                                }

                                if index < pluginService.plugins.count - 1 {
                                    SettingsDivider()
                                }
                            }
                        }
                    }
                } accessory: {
                    Text(String(format: NSLocalizedString("%d 个插件", comment: "Plugin count"), pluginService.plugins.count))
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.textTertiary)
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("操作", comment: "Actions")) {
                        SettingsButtonRow(
                            icon: "folder",
                            iconColor: .blue,
                            title: NSLocalizedString("打开脚本目录", comment: "Open scripts directory"),
                            subtitle: pluginService.scriptsPath,
                            buttonTitle: NSLocalizedString("打开", comment: "Open")
                        ) {
                            pluginService.openScriptsDirectory()
                        }

                        SettingsButtonRow(
                            icon: "arrow.clockwise",
                            iconColor: .green,
                            title: NSLocalizedString("刷新插件列表", comment: "Reload plugins"),
                            subtitle: NSLocalizedString("重新扫描脚本目录", comment: "Rescan scripts directory"),
                            buttonTitle: NSLocalizedString("刷新", comment: "Reload"),
                            showDivider: false
                        ) {
                            pluginService.reloadPlugins()
                        }
                    }
                }

                SettingsSection(NSLocalizedString("安全设置", comment: "Security settings")) {
                    VStack(alignment: .leading, spacing: 0) {
                        SettingsRow(title: NSLocalizedString("执行超时", comment: "Execution timeout")) {
                            Stepper(String(format: NSLocalizedString("%d 秒", comment: "Seconds"), timeout), value: $timeout, in: 1...30)
                                .font(.system(size: SettingsMetrics.titleFontSize))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .onChange(of: timeout) { _, newValue in
                                    DeckUserDefaults.scriptTimeout = newValue
                                }
                        }

                        SettingsRow(icon: "arrow.left.arrow.right", iconColor: .purple, title: NSLocalizedString("最大输入/输出长度", comment: "Max input/output length"), showDivider: false) {
                            Text(formatBytes(maxInputLength))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textSecondary)
                        }
                    }
                }

                SettingsCard {
                    SettingsInfoContent(
                        icon: "shield.checkered",
                        iconColor: .green,
                        title: NSLocalizedString("安全说明", comment: "Security notes"),
                        items: [
                            NSLocalizedString("默认脚本只能进行文本转换，无法访问文件", comment: "Scripts can only transform text"),
                            NSLocalizedString("插件可声明网络权限，需用户手动授权", comment: "Plugins can request network permission"),
                            NSLocalizedString("超时后脚本会被强制终止", comment: "Scripts are terminated after timeout"),
                            NSLocalizedString("输入/输出超过限制将被拒绝", comment: "Input/output exceeding limit will be rejected"),
                            NSLocalizedString("建议只安装来自可信来源的脚本", comment: "Only install scripts from trusted sources")
                        ]
                    )
                }

                SettingsSection(NSLocalizedString("创建脚本插件", comment: "Creating script plugins")) {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(NSLocalizedString("1. 在脚本目录里新建一个插件文件夹（建议英文短名）", comment: "1. Create a plugin folder"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textPrimary)

                            CodeBlockView(text: pluginFolderExample)

                            Text(NSLocalizedString("2. 创建 manifest.json 文件：", comment: "2. Create manifest.json file:"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textPrimary)

                            CodeBlockView(text: manifestExample, language: .json)

                            Text(NSLocalizedString("manifest 每一项是什么意思：", comment: "Manifest field meanings"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textSecondary)

                            CodeBlockView(text: manifestFieldsGuide)

                            Text(NSLocalizedString("3. 创建主脚本文件（文件名要和 main 对应，比如 index.js）：", comment: "3. Create main script file (index.js):"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textPrimary)

                            CodeBlockView(text: scriptExample, language: .javascript)

                            Text(NSLocalizedString("脚本函数规则与可用内置能力：", comment: "Script contract and built-ins"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textSecondary)

                            CodeBlockView(text: scriptContractGuide)

                            Text(NSLocalizedString("4. 回到这里点击「刷新插件列表」加载新插件", comment: "4. Reload plugins"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textPrimary)

                            Text(NSLocalizedString("5. 复制一段文本做实测，确认输出符合预期", comment: "5. Copy a text sample and run a real test"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textPrimary)

                            Text(NSLocalizedString("6. 需要联网时，把 permissions.network 设为 true，再到「已安装插件」里打开该插件的网络开关。", comment: "6. Network permission flow"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textPrimary)

                            Text(NSLocalizedString("小建议：先把 permissions.network 设为 false，跑通后再按需开启。", comment: "Tip: keep network permission off first"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textSecondary)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .alert(NSLocalizedString("无法打开发布页", comment: "Script plugin publish alert title"), isPresented: $isShowingPublishError) {
            Button(NSLocalizedString("确定", comment: "Common: OK"), role: .cancel) {}
        } message: {
            Text(publishErrorMessage)
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_000_000 {
            return "\(bytes / 1_000_000) MB"
        } else if bytes >= 1_000 {
            return "\(bytes / 1_000) KB"
        } else {
            return "\(bytes) B"
        }
    }

    private func openPublishPage(for plugin: ScriptPlugin) {
        guard publishingPluginId == nil else { return }
        publishingPluginId = plugin.id

        Task(priority: .userInitiated) {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try ScriptPluginService.shared.publishURL(for: plugin.id)
                }.value
                let opened = await MainActor.run {
                    NSWorkspace.shared.open(url)
                }
                if !opened {
                    throw ScriptPluginPublishError.failedToOpenBrowser
                }
            } catch {
                await MainActor.run {
                    publishErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    isShowingPublishError = true
                }
            }

            await MainActor.run {
                if publishingPluginId == plugin.id {
                    publishingPluginId = nil
                }
            }
        }
    }
}

private enum CodeBlockLanguage {
    case plain
    case json
    case javascript
}

private struct CodeBlockView: View {
    let text: String
    let language: CodeBlockLanguage
    @State private var isHovering = false
    @State private var isCopied = false
    @State private var resetTask: Task<Void, Never>?

    init(text: String, language: CodeBlockLanguage = .plain) {
        self.text = text
        self.language = language
    }

    var body: some View {
        ZStack(alignment: buttonAlignment) {
            Text(highlightedText)
                .padding(10)
                .padding(.trailing, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SettingsColors.surfaceVariant)
                .cornerRadius(6)

            Button {
                handleCopy()
            } label: {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .padding(6)
            .opacity(isHovering ? 1 : 0)
            .animation(.easeInOut(duration: 0.15), value: isHovering)
            .allowsHitTesting(isHovering)
            .help(NSLocalizedString("复制", comment: "Copy command"))
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var buttonAlignment: Alignment {
        isMultiline ? .topTrailing : .trailing
    }

    private var isMultiline: Bool {
        text.contains("\n")
    }

    private func handleCopy() {
        copyToClipboard(text)
        withAnimation(.easeInOut(duration: 0.18)) {
            isCopied = true
        }

        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isCopied = false
                }
            }
        }
    }

    private func copyToClipboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    private var highlightedText: AttributedString {
        let highlighted = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.labelColor
            ]
        )

        switch language {
        case .json:
            apply(pattern: #""(?:\\.|[^"\\])*""#, color: NSColor.systemRed, to: highlighted)
            apply(pattern: #""(?:\\.|[^"\\])*"(?=\s*:)"#, color: NSColor.systemBlue, to: highlighted)
            apply(pattern: #"\b-?\d+(?:\.\d+)?\b"#, color: NSColor.systemPurple, to: highlighted)
            apply(pattern: #"\b(?:true|false|null)\b"#, color: NSColor.systemOrange, to: highlighted)
        case .javascript:
            apply(pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#, color: NSColor.systemRed, to: highlighted)
            apply(pattern: #"\b-?\d+(?:\.\d+)?\b"#, color: NSColor.systemPurple, to: highlighted)
            apply(pattern: #"\b(?:function|return|const|let|var|if|else|for|while|switch|case|break|continue|try|catch|finally|throw|new|class|extends|this|typeof|instanceof|await|async)\b"#, color: NSColor.systemBlue, to: highlighted)
            apply(pattern: #"\b(?:true|false|null|undefined)\b"#, color: NSColor.systemOrange, to: highlighted)
            apply(pattern: #"//.*|/\*[\s\S]*?\*/"#, color: NSColor.systemGreen, to: highlighted)
        case .plain:
            break
        }

        return (try? AttributedString(highlighted, including: \.appKit)) ?? AttributedString(text)
    }

    private func apply(pattern: String, color: NSColor, to attributed: NSMutableAttributedString) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        regex.enumerateMatches(in: text, options: [], range: range) { result, _, _ in
            guard let matchRange = result?.range else { return }
            attributed.addAttribute(.foregroundColor, value: color, range: matchRange)
        }
    }
}


// MARK: - Plugin Row

private struct PluginRow: View {
    let plugin: ScriptPlugin
    let isPublishing: Bool
    let onPublish: () -> Void
    @State private var isNetworkAuthorized: Bool

    init(plugin: ScriptPlugin, isPublishing: Bool, onPublish: @escaping () -> Void) {
        self.plugin = plugin
        self.isPublishing = isPublishing
        self.onPublish = onPublish
        _isNetworkAuthorized = State(initialValue: plugin.isNetworkAuthorized)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: plugin.displayIcon)
                .font(.system(size: 16))
                .foregroundStyle(SettingsColors.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(plugin.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)

                    if plugin.requiresNetwork {
                        HStack(spacing: 2) {
                            Image(systemName: "network")
                                .font(.system(size: 9))
                            Text(NSLocalizedString("网络", comment: "Network"))
                                .font(.system(size: 9))
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(isNetworkAuthorized ? Color.green.opacity(0.15) : Color.orange.opacity(0.15))
                        .foregroundStyle(isNetworkAuthorized ? .green : .orange)
                        .clipShape(Capsule())
                    }
                }

                if let description = plugin.description {
                    Text(description)
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if plugin.requiresNetwork {
                Toggle("", isOn: $isNetworkAuthorized)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: isNetworkAuthorized) { _, newValue in
                        if newValue {
                            ScriptPluginService.shared.authorizeNetworkPermission(for: plugin.id)
                        } else {
                            ScriptPluginService.shared.revokeNetworkPermission(for: plugin.id)
                        }
                    }
                    .help(isNetworkAuthorized ? NSLocalizedString("已授权网络访问", comment: "Network access authorized") : NSLocalizedString("点击授权网络访问", comment: "Click to authorize network access"))
            }

            Button(action: onPublish) {
                if isPublishing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(NSLocalizedString("上传到商店", comment: "Script plugin publish button"))
                        .font(.system(size: 13))
                        .foregroundStyle(SettingsColors.accent)
                }
            }
            .buttonStyle(.plain)
            .disabled(isPublishing)
            .help(NSLocalizedString("在浏览器打开商店发布页并自动填充当前插件", comment: "Script plugin publish button help"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

#Preview {
    ScriptPluginsSettingsView()
        .frame(width: 550, height: 700)
}
