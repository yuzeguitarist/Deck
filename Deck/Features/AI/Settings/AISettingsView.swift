// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct AISettingsView: View {
    @ObservedObject private var store = AIAccountStore.shared
    @State private var rulesChoice: AIModelChoice? = AISettingsView.storedRulesChoice()
    @State private var keyForm: AIKeyForm?
    /// The chat window and deckclip change it too.
    @AppStorage(PrefKey.aiPermissionMode.rawValue) private var permissionMode = AIPermissionMode.auto
    @State private var aiChatShortcut: KeyboardShortcut = DeckUserDefaults.aiChatShortcut
    @State private var memoryEnabled = DeckUserDefaults.aiMemoryEnabled
    @State private var memoryActiveCount = 0
    @State private var memoryExpiredCount = 0
    @State private var memoryIsCleaning = false
    @State private var memoryCleanupHint: String?
    @State private var sessionContextEnabled = DeckUserDefaults.aiSessionContextEnabled
    @State private var sessionContextActiveCount = 0
    @State private var sessionContextExpiredCount = 0
    @State private var sessionContextIsCleaning = false
    @State private var sessionContextCleanupHint: String?

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .aiAssistant,
                subtitle: NSLocalizedString("连接你的 AI 订阅或 API Key", comment: "AI settings: page subtitle")
            )

            accountsSection

            if !store.providers.isEmpty {
                modelsSection

                SettingsSection {
                    SettingsPickerRow(
                        title: NSLocalizedString("操作权限", comment: "AI settings: what the AI may do without asking"),
                        subtitle: permissionMode.explanation,
                        selection: $permissionMode,
                        items: AIPermissionMode.allCases.map { SettingsMenuOption($0, $0.title, subtitle: $0.explanation) },
                        showDivider: false
                    )
                }
            }

            SettingsSection(NSLocalizedString("快捷键", comment: "AI settings section: shortcut")) {
                SettingsRow(
                    title: NSLocalizedString("AI 聊天窗口", comment: "AI settings: chat window shortcut"),
                    subtitle: NSLocalizedString("默认 Option + Shift + Space", comment: "AI settings: default shortcut hint"),
                    showDivider: false
                ) {
                    ShortcutRecorderView("ai_chat", binding: $aiChatShortcut) {
                        DeckUserDefaults.aiChatShortcut = aiChatShortcut
                    }
                }
            }

            memorySection

            SettingsFooterText(
                NSLocalizedString("API 密钥通过 macOS Keychain 安全存储，不会上传至任何服务器。", comment: "AI settings: keychain hint improved")
                    + NSLocalizedString("对话记录和 AI 记忆仅保存在本地，不会与第三方共享。", comment: "AI settings: local history and memory hint improved")
            )
            .padding(.top, -12)
        }
        .onAppear {
            store.refreshAll()
            refreshMemoryStats()
            refreshSessionContextStats()
        }
        .onChange(of: memoryEnabled) { _, newValue in
            DeckUserDefaults.aiMemoryEnabled = newValue
            refreshMemoryStats()
        }
        .onChange(of: sessionContextEnabled) { _, newValue in
            DeckUserDefaults.aiSessionContextEnabled = newValue
            refreshSessionContextStats()
        }
        .onReceive(store.$providers) { _ in
            rulesChoice = Self.storedRulesChoice()
        }
    }

    // MARK: - Accounts

    private var accountsSection: some View {
        SettingsSection(NSLocalizedString("账户", comment: "AI settings section: accounts")) {
            ForEach(store.providers, id: \.self) { provider in
                AIAccountRow(provider: provider, store: store) {
                    keyForm = AIKeyForm(provider: provider)
                }
            }

            if let form = keyForm {
                AIKeyFormRows(form: form) { _ in keyForm = nil }
                .id(form.provider)
            }

            SettingsMenuTrigger(
                offset: SettingsMetrics.rowHorizontalPadding + SettingsMetrics.itemIconSize + SettingsMetrics.rowSpacing
                    - SettingsMenuMetrics.textInset - SettingsMenuMetrics.iconSize - SettingsMenuMetrics.iconSpacing,
                searchable: false,
                entries: addAccountEntries
            ) { isOpen in
                SettingsAddRowLabel(title: NSLocalizedString("添加账户", comment: "AI settings: add account"), isOpen: isOpen)
            }
        }
    }

    private func addAccountEntries() -> [SettingsMenuEntry] {
        func entry(_ provider: AIProviderType, subtitle: String? = nil, action: @escaping () -> Void) -> SettingsMenuEntry {
            .item(
                provider.settingsTitle,
                subtitle: subtitle,
                icon: provider.menuIcon,
                isEnabled: !store.providers.contains(provider),
                action: action
            )
        }
        return [
            .header(NSLocalizedString("订阅", comment: "AI settings: subscription accounts")),
            entry(.claude, subtitle: "Claude Code") { store.signIn(.claude) },
            entry(.chatgpt) { store.signIn(.chatgpt) },
            entry(.cursor, subtitle: "Cursor CLI") { store.signIn(.cursor) },
            entry(.gemini, subtitle: "Antigravity CLI") { store.signIn(.gemini) },
            .separator,
            .header(NSLocalizedString("API Key", comment: "AI settings: API key accounts")),
            entry(.anthropic) { keyForm = AIKeyForm(provider: .anthropic) },
            entry(.openaiAPI) { keyForm = AIKeyForm(provider: .openaiAPI) },
            entry(.openRouter) { keyForm = AIKeyForm(provider: .openRouter) },
            .separator,
            .header(NSLocalizedString("本机", comment: "AI settings: local models"))
        ] + LocalAIClient.allCases.map { client in
            .item(client.title, icon: client.menuIcon, isEnabled: !store.providers.contains(.ollama)) {
                keyForm = AIKeyForm(provider: .ollama, localClient: client)
            }
        }
    }

    // MARK: - Default models

    private var modelsSection: some View {
        SettingsSection(NSLocalizedString("默认模型", comment: "AI settings section: default models")) {
            AIModelChoiceRow(
                title: NSLocalizedString("对话", comment: "AI settings: chat model"),
                subtitle: NSLocalizedString("AI 聊天窗口和命令行里的对话", comment: "AI settings: chat model subtitle"),
                choice: Binding(
                    get: { store.selection },
                    set: { choice in
                        guard let choice else { return }
                        store.select(choice)
                        SettingsNavigationState.shared.refreshSearchResults()
                    }
                ),
                store: store,
                followTitle: nil
            )

            AIModelChoiceRow(
                title: NSLocalizedString("智能规则", comment: "Settings tab: Smart Rules"),
                subtitle: NSLocalizedString("规则里的 AI 动作", comment: "AI settings: rules model subtitle"),
                choice: Binding(
                    get: { rulesChoice },
                    set: { choice in
                        rulesChoice = choice
                        DeckUserDefaults.aiRulesProviderType = choice?.provider.rawValue ?? ""
                        DeckUserDefaults.aiRulesModel = choice?.model ?? ""
                        DeckUserDefaults.aiRulesEffort = choice?.effort ?? ""
                    }
                ),
                store: store,
                followTitle: NSLocalizedString("与对话相同", comment: "AI settings: rules use the chat model"),
                showDivider: false
            )
        }
    }

    private static func storedRulesChoice() -> AIModelChoice? {
        guard let provider = AIProviderType(rawValue: DeckUserDefaults.aiRulesProviderType) else { return nil }
        return AIModelChoice(provider: provider, model: DeckUserDefaults.aiRulesModel, effort: DeckUserDefaults.aiRulesEffort)
    }

    // MARK: - Memory

    private var memorySection: some View {
        Group {
            SettingsSection(
                NSLocalizedString("记忆", comment: "AI settings section: memory"),
                footer: memoryCleanupHint ?? NSLocalizedString("记忆内容最多 30 个字，由 AI 主动调用记录工具保存；默认不自动删，需手动整理。", comment: "AI settings: memory hint")
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("跨窗口记忆", comment: "AI settings: cross-window memory title"),
                    subtitle: memoryEnabled
                        ? NSLocalizedString("开启后，AI 可在回复前按需调用记忆工具，每轮最多记录 1 条。", comment: "AI settings: memory enabled subtitle")
                        : NSLocalizedString("关闭后，不再新增记忆，也不会注入到 AI 请求。", comment: "AI settings: memory disabled subtitle"),
                    isOn: $memoryEnabled
                )
                cleanupRow(
                    title: NSLocalizedString("记忆状态", comment: "AI settings: memory stats title"),
                    subtitle: String(
                        format: NSLocalizedString("活跃 %d 条，待整理 %d 条", comment: "AI settings: memory stats subtitle"),
                        memoryActiveCount,
                        memoryExpiredCount
                    ),
                    isCleaning: memoryIsCleaning,
                    action: runMemoryCleanup
                )
            }

            SettingsSection(
                NSLocalizedString("会话长上下文", comment: "AI settings section: session context"),
                footer: sessionContextCleanupHint ?? NSLocalizedString("每条为独立加密文件；标题与来源有长度规则，正文有上限。与「跨窗口记忆」互补：短事实用记忆，长项目态用此处。", comment: "AI settings: session context hint")
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("加密长上下文", comment: "AI settings: session context toggle title"),
                    subtitle: sessionContextEnabled
                        ? NSLocalizedString("开启后，每轮注入摘要索引；正文按需通过工具读取，每轮最多保存 1 条。", comment: "AI settings: session context enabled subtitle")
                        : NSLocalizedString("关闭后，不注入索引，也无法保存新的长上下文。", comment: "AI settings: session context disabled subtitle"),
                    isOn: $sessionContextEnabled
                )
                cleanupRow(
                    title: NSLocalizedString("长上下文状态", comment: "AI settings: session context stats title"),
                    subtitle: String(
                        format: NSLocalizedString("活跃 %d 条，待整理 %d 条", comment: "AI settings: session context stats subtitle"),
                        sessionContextActiveCount,
                        sessionContextExpiredCount
                    ),
                    isCleaning: sessionContextIsCleaning,
                    action: runSessionContextCleanup
                )
            }
        }
    }

    private func cleanupRow(title: String, subtitle: String, isCleaning: Bool, action: @escaping () -> Void) -> some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: false) {
            if isCleaning {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button(NSLocalizedString("一键整理", comment: "AI settings: memory cleanup button"), action: action)
                    .buttonStyle(SettingsButtonStyle())
            }
        }
    }

    private func refreshMemoryStats() {
        Task {
            let stats = await AIMemoryService.shared.memoryStats()
            memoryActiveCount = stats.activeCount
            memoryExpiredCount = stats.expiredCount
        }
    }

    private func runMemoryCleanup() {
        guard !memoryIsCleaning else { return }
        memoryIsCleaning = true
        memoryCleanupHint = nil
        Task {
            let result = await AIMemoryService.shared.cleanupExpiredMemories()
            let stats = await AIMemoryService.shared.memoryStats()
            memoryActiveCount = stats.activeCount
            memoryExpiredCount = stats.expiredCount
            memoryCleanupHint = String(
                format: NSLocalizedString("整理完成：清理 %d 条过期记忆，当前剩余 %d 条。", comment: "AI settings: memory cleanup result"),
                result.removedCount,
                result.remainingCount
            )
            memoryIsCleaning = false
        }
    }

    private func refreshSessionContextStats() {
        Task {
            let stats = await AIContextNoteService.shared.contextNoteStats()
            sessionContextActiveCount = stats.activeCount
            sessionContextExpiredCount = stats.expiredCount
        }
    }

    private func runSessionContextCleanup() {
        guard !sessionContextIsCleaning else { return }
        sessionContextIsCleaning = true
        sessionContextCleanupHint = nil
        Task {
            let result = await AIContextNoteService.shared.cleanupExpiredNotes()
            let stats = await AIContextNoteService.shared.contextNoteStats()
            sessionContextActiveCount = stats.activeCount
            sessionContextExpiredCount = stats.expiredCount
            sessionContextCleanupHint = String(
                format: NSLocalizedString("整理完成：清理 %d 条过期条目，当前活跃 %d 条。", comment: "AI settings: session context cleanup result"),
                result.removedCount,
                result.remainingActive
            )
            sessionContextIsCleaning = false
        }
    }
}
