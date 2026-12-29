// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// How to write a plugin: kept on a page of its own.
struct ScriptPluginGuidePage: View {
    private let manifestExample = """
{
  "name": "URL 清理器",
  "description": "移除常见追踪参数，保留干净链接",
  "author": "YourName",
  "main": "index.js",
  "icon": "link",
  "permissions": { "network": false, "clipboardWrite": false }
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
        SettingsPage {
            SettingsSubpageHeader(title: NSLocalizedString("创建脚本插件", comment: "Creating script plugins"))

            SettingsSection {
                VStack(alignment: .leading, spacing: 10) {
                    guideStep(NSLocalizedString("1. 在脚本目录里新建一个插件文件夹（建议英文短名）", comment: "1. Create a plugin folder"))
                    CodeBlockView(text: pluginFolderExample)

                    guideStep(NSLocalizedString("2. 创建 manifest.json 文件：", comment: "2. Create manifest.json file:"))
                    CodeBlockView(text: manifestExample, language: .json)

                    guideNote(NSLocalizedString("manifest 每一项是什么意思：", comment: "Manifest field meanings"))
                    CodeBlockView(text: manifestFieldsGuide)

                    guideStep(NSLocalizedString("3. 创建主脚本文件（文件名要和 main 对应，比如 index.js）：", comment: "3. Create main script file (index.js):"))
                    CodeBlockView(text: scriptExample, language: .javascript)

                    guideNote(NSLocalizedString("脚本函数规则与可用内置能力：", comment: "Script contract and built-ins"))
                    CodeBlockView(text: scriptContractGuide)

                    guideStep(NSLocalizedString("4. 回到这里点击「刷新插件列表」加载新插件", comment: "4. Reload plugins"))
                    guideStep(NSLocalizedString("5. 复制一段文本做实测，确认输出符合预期", comment: "5. Copy a text sample and run a real test"))
                    guideStep(NSLocalizedString("6. 需要联网时，把 permissions.network 设为 true，再到「已安装插件」里打开该插件的网络开关。", comment: "6. Network permission flow"))
                    guideNote(NSLocalizedString("小建议：先把 permissions.network 设为 false，跑通后再按需开启。", comment: "Tip: keep network permission off first"))
                    guideStep(NSLocalizedString("7. 想直接粘贴智能规则的处理结果，请将 permissions.clipboardWrite 设为 true，按下例修改 transform 并保存。再到「已安装插件」勾选「允许写入剪贴板」。每次修改脚本后都要重新授权。", comment: "Script plugin guide: enable clipboard writes in Smart Rules"))
                    CodeBlockView(text: "return Deck.writeClipboard(text);", language: .javascript)
                }
                .padding(SettingsMetrics.rowHorizontalPadding)
            }
        }
    }

    private func guideStep(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SettingsMetrics.titleFontSize))
            .foregroundStyle(SettingsColors.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func guideNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SettingsMetrics.subtitleFontSize))
            .foregroundStyle(SettingsColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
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
