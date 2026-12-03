// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct CLIBridgeSettingsView: View {
    @State private var cliBridgeEnabled = DeckUserDefaults.cliBridgeEnabled

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("服务设置", comment: "Deck CLI settings section")) {
                        SettingsToggleRow(
                            icon: "terminal",
                            iconColor: .purple,
                            title: NSLocalizedString("启用 Deck CLI", comment: "Enable Deck CLI"),
                            subtitle: NSLocalizedString("允许 deckclip 命令行工具与 Deck 通信", comment: "Deck CLI toggle subtitle"),
                            isOn: $cliBridgeEnabled,
                            showDivider: false
                        )
                        .onChange(of: cliBridgeEnabled) { _, newValue in
                            DeckUserDefaults.cliBridgeEnabled = newValue
                            if newValue {
                                DeckClipSocketService.shared.start()
                            } else {
                                DeckClipSocketService.shared.stop()
                            }
                        }
                    }
                }

                SettingsSection(NSLocalizedString("快速上手", comment: "Deck CLI quick start title")) {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(NSLocalizedString("查看版本：", comment: "Deck CLI version label"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsColors.textPrimary)
                            codeBlock("deckclip version")

                            Text(NSLocalizedString("查看帮助：", comment: "Deck CLI help label"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsColors.textPrimary)
                            codeBlock("deckclip -h")

                            Text(NSLocalizedString("测试连通性：", comment: "Deck CLI health label"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsColors.textPrimary)
                            codeBlock("deckclip health")

                            Text(NSLocalizedString("写入剪贴板：", comment: "Deck CLI write label"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsColors.textPrimary)
                            codeBlock("echo \"hello\" | deckclip write")

                            Text(NSLocalizedString("读取最近一条：", comment: "Deck CLI read label"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(SettingsColors.textPrimary)
                            codeBlock("deckclip read")

                            Text(NSLocalizedString("更多命令请运行 deckclip -h 查看完整帮助。", comment: "Deck CLI more commands note"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textSecondary)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func codeBlock(_ text: String) -> some View {
        CodeBlockView(text: text, language: .shell)
    }
}

private enum CodeBlockLanguage {
    case plain
    case shell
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
        case .shell:
            apply(pattern: #"(?m)^\s*[a-zA-Z_][a-zA-Z0-9_]*\s*\(\)\s*\{"#, color: NSColor.systemBlue, to: highlighted)
            apply(pattern: #"\b(?:if|then|else|fi|local|function|for|while|do|done|case|esac|in|return)\b"#, color: NSColor.systemBlue, to: highlighted)
            apply(pattern: #"\b(?:curl|echo|deckclip)\b"#, color: NSColor.systemTeal, to: highlighted)
            apply(pattern: #"\$\{[^}]+\}|\$[A-Za-z_][A-Za-z0-9_]*|\$[0-9]+"#, color: NSColor.systemOrange, to: highlighted)
            apply(pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#, color: NSColor.systemRed, to: highlighted)
            apply(pattern: #"\b-?\d+(?:\.\d+)?\b"#, color: NSColor.systemPurple, to: highlighted)
            apply(pattern: #"#[^\n]*"#, color: NSColor.systemGreen, to: highlighted)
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
