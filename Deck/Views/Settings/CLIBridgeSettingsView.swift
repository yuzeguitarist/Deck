// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct CLIBridgeSettingsView: View {
    @State private var cliBridgeEnabled = DeckUserDefaults.cliBridgeEnabled

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .cliBridge,
                subtitle: NSLocalizedString("允许 deckclip 命令行工具与 Deck 通信", comment: "Deck CLI toggle subtitle")
            )

            SettingsSection(NSLocalizedString("服务设置", comment: "Deck CLI settings section")) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用 Deck CLI", comment: "Enable Deck CLI"),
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

            SettingsSection(
                NSLocalizedString("快速上手", comment: "Deck CLI quick start title"),
                footer: NSLocalizedString("更多命令请运行 deckclip -h 查看完整帮助。", comment: "Deck CLI more commands note")
            ) {
                SettingsCommandRow(command: "deckclip health", subtitle: NSLocalizedString("测试连通性", comment: "Deck CLI: health"))
                SettingsCommandRow(command: "deckclip read", subtitle: NSLocalizedString("读取最近一条", comment: "Deck CLI: read"))
                SettingsCommandRow(command: "echo \"hello\" | deckclip write", subtitle: NSLocalizedString("写入剪贴板", comment: "Deck CLI: write"))
                SettingsCommandRow(command: "deckclip mcp setup", subtitle: NSLocalizedString("接入 AI 客户端", comment: "Deck CLI: set up MCP clients"), showDivider: false)
            }

            SettingsSection {
                SettingsLinkRow(title: NSLocalizedString("命令行文档", comment: "Deck CLI: CLI docs"), opensExternally: true) {
                    NSWorkspace.shared.open(DeckSupportLinks.docs("automation/cli"))
                }
                SettingsLinkRow(title: NSLocalizedString("MCP 文档", comment: "Deck CLI: MCP docs"), opensExternally: true, showDivider: false) {
                    NSWorkspace.shared.open(DeckSupportLinks.docs("automation/mcp"))
                }
            }
        }
    }
}
