// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct CLIBridgeSettingsView: View {
    @State private var cliBridgeEnabled = DeckUserDefaults.cliBridgeEnabled

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .cliBridge,
                subtitle: NSLocalizedString("在终端中使用剪贴板历史和 AI", comment: "Deck CLI toggle subtitle")
            )

            SettingsSection(NSLocalizedString("服务设置", comment: "Deck CLI settings section")) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用 Deck CLI", comment: "Enable Deck CLI"),
                    isOn: $cliBridgeEnabled,
                    showDivider: false
                )
                .onChange(of: cliBridgeEnabled) { _, newValue in
                    DeckUserDefaults.cliBridgeEnabled = newValue
                    DeckClipSocketService.shared.updateRunning()
                }
            }

            SettingsSection(
                NSLocalizedString("常用命令", comment: "Deck CLI quick start title"),
                footer: NSLocalizedString("若要查看所有命令，请运行 deckclip -h。", comment: "Deck CLI more commands note")
            ) {
                SettingsCommandRow(command: "deckclip", subtitle: NSLocalizedString("与 AI 对话", comment: "Deck CLI: interactive chat"))
                let question = NSLocalizedString("撰写提交信息", comment: "Deck CLI: example of a question for the AI about piped text")
                SettingsCommandRow(command: "git diff | deckclip -p \"\(question)\"", subtitle: NSLocalizedString("提问并输出回复", comment: "Deck CLI: one question"))
                SettingsCommandRow(command: "deckclip search app:Safari", subtitle: NSLocalizedString("搜索剪贴板历史", comment: "Deck CLI: search"))
                SettingsCommandRow(command: "deckclip pick", subtitle: NSLocalizedString("选择一条记录并输出", comment: "Deck CLI: pick"))
                SettingsCommandRow(command: "deckclip mcp", subtitle: NSLocalizedString("将 Deck 连接到其他 AI App", comment: "Deck CLI: set up MCP clients"), showDivider: false)
            }

            SettingsSection {
                SettingsLinkRow(title: NSLocalizedString("命令行使用指南", comment: "Deck CLI: CLI docs"), opensExternally: true) {
                    NSWorkspace.shared.open(DeckSupportLinks.docs("automation/cli"))
                }
                SettingsLinkRow(title: NSLocalizedString("MCP 使用指南", comment: "Deck CLI: MCP docs"), opensExternally: true, showDivider: false) {
                    NSWorkspace.shared.open(DeckSupportLinks.docs("automation/mcp"))
                }
            }
        }
    }
}
