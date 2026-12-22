// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct AISettingsView: View {
    @ObservedObject private var store = AIAccountStore.shared
    @State private var rulesChoice: AIModelChoice? = AISettingsView.storedRulesChoice()
    @State private var keyForm: AIKeyForm?
    /// The chat window and deckclip change it too.
    @AppStorage(PrefKey.aiPermissionMode.rawValue, store: DeckUserDefaults.storage) private var permissionMode = AIPermissionMode.auto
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
                subtitle: NSLocalizedString("连接 AI 订阅、API 密钥或本地模型", comment: "AI settings: page subtitle")
            )

            accountsSection

            if !store.providers.isEmpty {
                modelsSection

                SettingsSection {
                    SettingsPickerRow(
                        title: NSLocalizedString("操作权限", comment: "AI settings: what the AI may do without asking"),
                        subtitle: permissionMode.explanation,
                        selection: Binding(get: { permissionMode }, set: { DeckUserDefaults.aiPermissionMode = $0 }),
                        items: AIPermissionMode.allCases.map { SettingsMenuOption($0, $0.title, subtitle: $0.explanation) },
                        showDivider: false
                    )
                }
            }

            SettingsSection(NSLocalizedString("快捷键", comment: "AI settings section: shortcut")) {
                SettingsRow(
                    title: NSLocalizedString("AI 聊天窗口", comment: "AI settings: chat window shortcut"),
                    subtitle: NSLocalizedString("默认快捷键为 ⌥⇧Space", comment: "AI settings: default shortcut hint"),
                    showDivider: false
                ) {
                    ShortcutRecorderView("ai_chat", binding: $aiChatShortcut) {
                        DeckUserDefaults.aiChatShortcut = aiChatShortcut
                    }
                }
            }

            memorySection

            SettingsFooterText(
                NSLocalizedString("API 密钥保存在钥匙串中。", comment: "AI settings: keychain hint improved")
                    + NSLocalizedString("对话、记忆和笔记保存在这台 Mac 上，仅在使用 AI 时发送给所选的服务。", comment: "AI settings: local history and memory hint improved")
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
            .header(NSLocalizedString("API 密钥", comment: "AI settings: API key accounts")),
            entry(.anthropic) { keyForm = AIKeyForm(provider: .anthropic) },
            entry(.openaiAPI) { keyForm = AIKeyForm(provider: .openaiAPI) },
            entry(.openRouter) { keyForm = AIKeyForm(provider: .openRouter) },
            entry(.compatible) { keyForm = AIKeyForm(provider: .compatible) },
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
                subtitle: NSLocalizedString("用于聊天窗口和命令行", comment: "AI settings: chat model subtitle"),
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
                subtitle: NSLocalizedString("用于智能规则中的 AI 动作", comment: "AI settings: rules model subtitle"),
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
                footer: memoryCleanupHint
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用记忆", comment: "AI settings: cross-window memory title"),
                    subtitle: NSLocalizedString("AI 可以记住你的偏好和习惯，并用于以后的对话。", comment: "AI settings: memory enabled subtitle"),
                    isOn: $memoryEnabled
                )
                cleanupRow(
                    title: NSLocalizedString("已保存的记忆", comment: "AI settings: memory stats title"),
                    subtitle: String(
                        format: NSLocalizedString("%d 条有效，%d 条已过期", comment: "AI settings: memory stats subtitle"),
                        memoryActiveCount,
                        memoryExpiredCount
                    ),
                    isCleaning: memoryIsCleaning,
                    action: runMemoryCleanup
                )
            }

            SettingsSection(
                NSLocalizedString("工作笔记", comment: "AI settings section: session context"),
                footer: sessionContextCleanupHint
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用工作笔记", comment: "AI settings: session context toggle title"),
                    subtitle: NSLocalizedString("AI 可以为进行中的工作保存加密笔记，并在以后的对话中继续。", comment: "AI settings: session context enabled subtitle"),
                    isOn: $sessionContextEnabled
                )
                cleanupRow(
                    title: NSLocalizedString("已保存的笔记", comment: "AI settings: session context stats title"),
                    subtitle: String(
                        format: NSLocalizedString("%d 条有效，%d 条已过期", comment: "AI settings: session context stats subtitle"),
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
                Button(NSLocalizedString("移除过期项", comment: "AI settings: remove memories and notes that are no longer used"), action: action)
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
                format: NSLocalizedString("已移除 %d 条过期记忆，剩余 %d 条。", comment: "AI settings: memory cleanup result"),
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
                format: NSLocalizedString("已移除 %d 条过期笔记，剩余 %d 条。", comment: "AI settings: session context cleanup result"),
                result.removedCount,
                result.remainingActive
            )
            sessionContextIsCleaning = false
        }
    }
}
