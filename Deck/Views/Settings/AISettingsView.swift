// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct AISettingsView: View {
    @ObservedObject private var store = AIAccountStore.shared
    @State private var configuration = AIProviderConfiguration.fromUserDefaults()
    @State private var rulesChoice: AIModelChoice? = AISettingsView.storedRulesChoice()
    @State private var keyForm: AIKeyForm?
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
            configuration = AIProviderConfiguration.fromUserDefaults()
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
                AIKeyFormRows(form: form) { saved in
                    if saved { configuration = AIProviderConfiguration.fromUserDefaults() }
                    keyForm = nil
                }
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
                    get: { configuration.selectedChoice },
                    set: { choice in
                        guard let choice else { return }
                        configuration.providerType = choice.provider
                        configuration.setModel(choice.model, for: choice.provider)
                        configuration.setEffort(choice.effort, for: choice.provider)
                        configuration.persistToUserDefaults()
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

// MARK: - Account row

private struct AIAccountRow: View {
    let provider: AIProviderType
    @ObservedObject var store: AIAccountStore
    let onEdit: () -> Void

    var body: some View {
        let account = store.account(provider)
        SettingsItemRow(
            icon: SettingsItemIcon(source: provider.iconSource),
            title: provider.settingsTitle,
            subtitle: subtitle(account),
            isDimmed: account.status != .ready && account.status != .checking
        ) {
            HStack(spacing: 6) {
                trailing(account)
                SettingsMoreButton(entries: menuEntries)
            }
        }
    }

    @ViewBuilder
    private func trailing(_ account: AIAccountStore.Account) -> some View {
        if store.signingIn == provider {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Button(NSLocalizedString("取消", comment: "Cancel")) {
                    store.cancelSignIn()
                }
                .buttonStyle(SettingsButtonStyle())
            }
        } else {
            switch account.status {
            case .checking:
                ProgressView()
                    .controlSize(.small)
            case .signedOut:
                if provider.isAPIKey {
                    Button(NSLocalizedString("添加 Key", comment: "AI settings: add API key"), action: onEdit)
                        .buttonStyle(SettingsButtonStyle())
                } else {
                    Button(NSLocalizedString("登录", comment: "AI settings: sign in"), action: { store.signIn(provider) })
                        .buttonStyle(SettingsButtonStyle())
                }
            case .missingTool:
                Button(NSLocalizedString("安装", comment: "AI settings: install tool"), action: install)
                    .buttonStyle(SettingsButtonStyle())
            case .unreachable:
                Button(NSLocalizedString("重试", comment: "Retry"), action: { store.refresh(provider, forceModels: true) })
                    .buttonStyle(SettingsButtonStyle())
            case .ready, .failed:
                if store.refreshingModels.contains(provider) {
                    ProgressView()
                        .controlSize(.small)
                }
                if account.status == .ready, let usage = store.usage[provider] {
                    AIUsageButton(provider: provider, usage: usage, account: account)
                }
            }
        }
    }

    private func subtitle(_ account: AIAccountStore.Account) -> String? {
        if store.signingIn == provider {
            return provider == .chatgpt
                ? NSLocalizedString("正在等待浏览器授权...", comment: "AI settings: waiting browser auth")
                : NSLocalizedString("在终端里完成登录", comment: "AI settings: finish sign-in in Terminal")
        }
        switch account.status {
        case .checking:
            return account.email ?? account.detail
        case .ready:
            let identity = [account.email, account.plan].compactMap { $0 }.joined(separator: " · ")
            return identity.isEmpty ? (account.detail ?? provider.toolName) : identity
        case .signedOut:
            return provider.isAPIKey
                ? NSLocalizedString("未添加 API Key", comment: "AI settings: no API key saved")
                : NSLocalizedString("未登录", comment: "AI settings: not signed in")
        case .missingTool:
            return String(format: NSLocalizedString("未安装 %@", comment: "AI settings: tool not installed"), provider.toolName ?? provider.settingsTitle)
        case .unreachable:
            return String(format: NSLocalizedString("无法连接 %@", comment: "AI settings: server unreachable"), account.detail ?? "")
        case .failed(let message):
            return message
        }
    }

    private func menuEntries() -> [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = [
            .item(NSLocalizedString("刷新", comment: "Reload"), icon: .symbol("arrow.clockwise")) {
                store.refresh(provider, forceModels: true)
            }
        ]
        if provider.isAPIKey || provider == .ollama {
            entries.append(.item(NSLocalizedString("编辑", comment: "Edit"), icon: .symbol("pencil"), action: onEdit))
        }
        if provider.isCommandLine {
            entries.append(.item(NSLocalizedString("在终端中登录", comment: "AI settings: sign in in Terminal"), icon: .symbol("terminal")) {
                store.signIn(provider)
            })
        }
        entries.append(.separator)
        entries.append(.destructive(
            provider == .chatgpt ? NSLocalizedString("退出登录", comment: "AI settings: sign out") : NSLocalizedString("移除", comment: "Settings: remove from list"),
            icon: .symbol(provider == .chatgpt ? "rectangle.portrait.and.arrow.right" : "trash")
        ) {
            store.remove(provider)
        })
        return entries
    }

    private func install() {
        guard let tool = AgentCLITool(provider: provider) else { return }
        do {
            try AgentCLI.openInTerminal(URL(fileURLWithPath: "/bin/zsh"), ["-l", "-c", tool.installCommand])
        } catch {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tool.installCommand, forType: .string)
        }
        store.refresh(provider)
    }
}

// MARK: - Plan usage

/// How full a plan is: a ring at the end of its row, and a card with each window.
private struct AIUsageButton: View {
    let provider: AIProviderType
    let usage: AIPlanUsage
    let account: AIAccountStore.Account

    var body: some View {
        let help = NSLocalizedString("额度", comment: "AI settings: plan usage button")
        SettingsCardTrigger {
            AIUsageCard(provider: provider, usage: usage, account: account)
        } label: { isOpen in
            AIUsageFace(fraction: usage.fullest(at: Date())?.used ?? 0, isOpen: isOpen)
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct AIUsageFace: View {
    let fraction: Double
    let isOpen: Bool
    @State private var isHovered = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(SettingsColors.controlPressed, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(fraction, 0.03))
                .stroke(fraction >= 1 ? SettingsColors.danger : SettingsColors.textPrimary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .frame(width: 28, height: 24)
        .background {
            RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous)
                .fill(isOpen ? SettingsColors.controlPressed : (isHovered ? SettingsColors.controlHover : .clear))
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// The plan, the account, and how much of each window is used.
private struct AIUsageCard: View {
    let provider: AIProviderType
    let usage: AIPlanUsage
    let account: AIAccountStore.Account

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SettingsColors.textPrimary)
            if let email = account.email {
                Text(email)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .padding(.top, 2)
            }
            ForEach(usage.windows(at: now), id: \.span) { window in
                HStack(spacing: 12) {
                    Text(Self.title(of: window.span))
                        .font(.system(size: 12.5))
                        .foregroundStyle(SettingsColors.textPrimary)
                    Spacer(minLength: 0)
                    Text(String(format: NSLocalizedString("已用 %d%%", comment: "AI settings: share of a plan window used"), Int((window.used * 100).rounded())))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(SettingsColors.textSecondary)
                }
                .padding(.top, 12)
                AIUsageBar(fraction: window.used)
                    .padding(.top, 6)
            }
            if let resetsAt = usage.fullest(at: now)?.resetsAt {
                Text(String(format: NSLocalizedString("%@ 重置", comment: "AI settings: when the fullest plan window starts over"), Self.resetTime(resetsAt, now: now)))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .padding(.top, 10)
            }
            Text(Self.readTime(usage.readAt, now: now))
                .font(.system(size: 11.5))
                .foregroundStyle(SettingsColors.textTertiary)
                .padding(.top, 10)
        }
        .padding(14)
        .frame(width: 256, alignment: .leading)
    }

    private var title: String {
        let plan = (provider == .chatgpt ? AIModelCatalog.chatGPTPlanName(usage.plan) : AIModelCatalog.planName(usage.plan)) ?? account.plan
        return [provider.settingsTitle, plan].compactMap { $0 }.joined(separator: " ")
    }

    private static func title(of span: AIPlanUsage.Span) -> String {
        switch span {
        case .fiveHours: return NSLocalizedString("5 小时", comment: "AI settings: five-hour plan window")
        case .weekly: return NSLocalizedString("每周", comment: "AI settings: weekly plan window")
        case .monthly: return NSLocalizedString("每月", comment: "AI settings: monthly plan window")
        }
    }

    /// The time today, the weekday and time within the week, else the date.
    private static func resetTime(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        if Calendar.current.isDate(date, inSameDayAs: now) {
            formatter.setLocalizedDateFormatFromTemplate("jmm")
        } else if date.timeIntervalSince(now) < 6 * 86_400 {
            formatter.setLocalizedDateFormatFromTemplate("EEEjmm")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
        }
        return formatter.string(from: date)
    }

    private static func readTime(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else {
            return NSLocalizedString("刚刚更新", comment: "AI settings: plan usage read just now")
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return String(
            format: NSLocalizedString("%@更新", comment: "AI settings: how long ago plan usage was read"),
            formatter.localizedString(for: date, relativeTo: now)
        )
    }
}

private struct AIUsageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(SettingsColors.controlPressed)
                Capsule()
                    .fill(fraction >= 1 ? SettingsColors.danger : SettingsColors.textPrimary)
                    .frame(width: max(proxy.size.width * fraction, fraction > 0 ? 6 : 0))
            }
        }
        .frame(height: 6)
    }
}

// MARK: - API key form

struct AIKeyForm: Equatable {
    let provider: AIProviderType
    /// For a local server: the app the person picked from the add menu.
    var localClient: LocalAIClient?
}

/// Adding or changing an API key or a local server, inline under the accounts.
private struct AIKeyFormRows: View {
    let form: AIKeyForm
    let onFinish: (_ saved: Bool) -> Void
    @State private var key = ""
    @State private var baseURL = ""
    @State private var localClient = LocalAIClient.configured
    @State private var failed = false

    var body: some View {
        Group {
            SettingsItemRow(
                icon: SettingsItemIcon(source: form.provider == .ollama ? localClient.iconSource : form.provider.iconSource),
                title: form.provider == .ollama ? localClient.title : form.provider.settingsTitle
            )

            if form.provider == .ollama {
                SettingsRow(title: NSLocalizedString("本地客户端", comment: "AI settings: local client")) {
                    SettingsMenuPicker(
                        selection: $localClient,
                        options: LocalAIClient.allCases.map { ($0, $0.title) }
                    )
                }
                .onChange(of: localClient) { _, client in
                    baseURL = client.defaultBaseURL
                }
            }

            if form.provider == .ollama || form.provider == .openaiAPI || form.provider == .anthropic {
                SettingsRow(title: NSLocalizedString("API 接口地址", comment: "AI settings: API base URL")) {
                    SettingsTextField(placeholder: defaultBaseURL, text: $baseURL, monospaced: true)
                        .frame(width: SettingsMetrics.fieldWidth + 40)
                }
            }

            SettingsRow(
                title: form.provider == .ollama
                    ? NSLocalizedString("API Token（可选）", comment: "AI settings: optional token")
                    : NSLocalizedString("API Token", comment: "AI settings: API token"),
                subtitle: failed ? NSLocalizedString("无法保存到钥匙串，请稍后重试。", comment: "AI settings: key save failed") : nil
            ) {
                SettingsSecureField(
                    placeholder: placeholder,
                    text: $key,
                    onSubmit: save
                )
                .frame(width: SettingsMetrics.fieldWidth + 40)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(NSLocalizedString("取消", comment: "Cancel")) {
                    onFinish(false)
                }
                .buttonStyle(SettingsButtonStyle())
                Button(NSLocalizedString("保存", comment: "Save"), action: save)
                    .buttonStyle(SettingsButtonStyle(role: .primary))
                    .disabled(form.provider != .ollama && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 10)

            SettingsDivider()
        }
        .onAppear(perform: load)
    }

    private var defaultBaseURL: String {
        switch form.provider {
        case .anthropic: return "https://api.anthropic.com/v1"
        case .ollama: return localClient.defaultBaseURL
        default: return "https://api.openai.com/v1"
        }
    }

    private var placeholder: String {
        form.provider == .ollama
            ? NSLocalizedString("仅在服务开启认证时填写", comment: "AI settings: local token hint")
            : NSLocalizedString("输入 API Token", comment: "AI settings: enter API token")
    }

    private func load() {
        let configuration = AIProviderConfiguration.fromUserDefaults()
        switch form.provider {
        case .openaiAPI: baseURL = configuration.openAIBaseURL
        case .anthropic: baseURL = configuration.anthropicBaseURL
        case .ollama:
            if let picked = form.localClient, picked != configuration.localAIClient {
                localClient = picked
                baseURL = picked.defaultBaseURL
            } else {
                localClient = configuration.localAIClient
                baseURL = configuration.ollamaBaseURL
            }
        default: baseURL = ""
        }
    }

    private func save() {
        if form.provider == .ollama {
            var configuration = AIProviderConfiguration.fromUserDefaults()
            configuration.localAIClient = localClient
            configuration.persistToUserDefaults()
        }
        let ok = AIAccountStore.shared.saveKey(key, baseURL: baseURL.isEmpty ? defaultBaseURL : baseURL, for: form.provider)
        failed = !ok
        if ok { onFinish(true) }
    }
}

// MARK: - Model choice

private struct AIModelOptionValue: Hashable {
    var provider: AIProviderType?
    var model: String
}

/// A default model: the model, grouped by account, and its effort when the model has one.
private struct AIModelChoiceRow: View {
    let title: String
    let subtitle: String
    @Binding var choice: AIModelChoice?
    @ObservedObject var store: AIAccountStore
    /// When set, the first option leaves the choice empty and follows another default.
    let followTitle: String?
    var showDivider = true

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            HStack(spacing: 8) {
                if let model = selectedModel, !model.efforts.isEmpty, let choice {
                    SettingsMenuPicker(
                        selection: Binding(
                            get: { choice.effort },
                            set: { effort in
                                var updated = choice
                                updated.effort = effort
                                self.choice = updated
                            }
                        ),
                        items: [SettingsMenuOption("", NSLocalizedString("自动", comment: "AI settings: automatic effort"))]
                            + model.efforts.map { SettingsMenuOption($0, AIModelEfforts.title($0)) },
                        style: .field(minimumWidth: 92)
                    )
                    .fixedSize()
                }
                SettingsMenuPicker(
                    selection: Binding(
                        get: { AIModelOptionValue(provider: choice?.provider, model: choice?.model ?? "") },
                        set: { value in
                            guard let provider = value.provider else {
                                choice = nil
                                return
                            }
                            let efforts = store.models(for: provider).first { $0.id == value.model }?.efforts ?? []
                            let keptEffort = choice?.effort ?? ""
                            choice = AIModelChoice(
                                provider: provider,
                                model: value.model,
                                effort: efforts.contains(keptEffort) ? keptEffort : ""
                            )
                        }
                    ),
                    items: options,
                    style: .field(minimumWidth: 200),
                    unlistedSelectionTitle: unlistedTitle
                )
                .frame(maxWidth: 240)
            }
        }
    }

    private var selectedModel: AIModelInfo? {
        guard let choice else { return nil }
        return store.models(for: choice.provider).first { $0.id == choice.model }
    }

    private var unlistedTitle: String? {
        guard let choice else { return followTitle }
        return choice.model.isEmpty ? choice.provider.settingsTitle : choice.model
    }

    private var options: [SettingsMenuOption<AIModelOptionValue>] {
        var result: [SettingsMenuOption<AIModelOptionValue>] = []
        if let followTitle {
            result.append(SettingsMenuOption(AIModelOptionValue(provider: nil, model: ""), followTitle))
        }
        for provider in store.providers {
            var models = store.models(for: provider)
            if models.isEmpty {
                let fallback = AIProviderConfiguration.fromUserDefaults().model(for: provider)
                guard !fallback.isEmpty else { continue }
                models = [AIModelInfo(id: fallback, name: fallback)]
            }
            for (index, model) in models.enumerated() {
                result.append(SettingsMenuOption(
                    AIModelOptionValue(provider: provider, model: model.id),
                    model.name,
                    icon: provider.menuIcon,
                    header: index == 0 ? provider.settingsTitle : nil,
                    isEnabled: store.isUsable(provider)
                ))
            }
        }
        return result
    }
}

enum AIModelEfforts {
    static func title(_ effort: String) -> String {
        switch effort {
        case "minimal": return NSLocalizedString("最少", comment: "AI effort: minimal")
        case "low": return NSLocalizedString("低", comment: "AI effort: low")
        case "medium": return NSLocalizedString("中", comment: "AI effort: medium")
        case "high": return NSLocalizedString("高", comment: "AI effort: high")
        case "xhigh": return NSLocalizedString("超高", comment: "AI effort: extra high")
        case "max": return NSLocalizedString("最高", comment: "AI effort: max")
        case "ultra": return NSLocalizedString("极限", comment: "AI effort: ultra")
        default: return effort
        }
    }
}

// MARK: - Provider presentation

extension AIProviderType {
    /// The account's name in settings.
    var settingsTitle: String {
        switch self {
        case .ollama:
            return LocalAIClient(rawValue: DeckUserDefaults.aiLocalAIClient)?.title ?? displayName
        default:
            return displayName
        }
    }

    var isAPIKey: Bool {
        self == .anthropic || self == .openaiAPI || self == .openRouter
    }

    /// The command-line tool behind a plan, by the name people know it.
    var toolName: String? {
        AgentCLITool(provider: self)?.displayName
    }

    /// The provider's own apps, in the order they are looked for.
    private var appBundleIdentifiers: [String] {
        switch self {
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .chatgpt: return ["com.openai.chat", "com.openai.codex"]
        case .cursor: return ["com.todesktop.230313mzl4w4u92"]
        case .gemini: return ["com.google.GeminiMacOS", "com.google.antigravity"]
        case .ollama: return LocalAIClient.configured.bundleIdentifier.map { [$0] } ?? []
        case .anthropic, .openaiAPI, .openRouter: return []
        }
    }

    var iconSource: SettingsItemIcon.Source {
        switch self {
        case .claude:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .asset("AIProviderAnthropic", background: "D97757"))
        case .chatgpt:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .asset("AIProviderOpenAI", background: "0F0F10"))
        case .cursor:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .tile(symbol: "cube.fill", top: "3A3A3C", bottom: "1C1C1E"))
        case .gemini:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .tile(symbol: "sparkle", top: "6EA8FF", bottom: "7C5CF0"))
        case .anthropic:
            return .tile(symbol: "key.fill", top: "E39A7C", bottom: "C9643F")
        case .openaiAPI:
            return .tile(symbol: "key.fill", top: "4A4A4F", bottom: "1C1C1E")
        case .openRouter:
            return .mark("AIProviderOpenRouter", background: "7624F4")
        case .ollama:
            return LocalAIClient.configured.iconSource
        }
    }

    /// A small icon for menus: the app's icon when installed, else its mark or a symbol.
    var menuIcon: SettingsMenuIcon {
        if let image = appBundleIdentifiers.lazy.compactMap({ SettingsAppIcons.icon(bundleIdentifier: $0, path: nil) }).first {
            return .image(image)
        }
        switch self {
        case .claude, .anthropic: return .asset("AIProviderAnthropic")
        case .chatgpt, .openaiAPI: return .asset("AIProviderOpenAI")
        case .ollama: return LocalAIClient.configured.mark
        case .cursor: return .symbol("cube")
        case .gemini: return .symbol("sparkle")
        case .openRouter: return .asset("AIProviderOpenRouter")
        }
    }
}

extension LocalAIClient {
    /// The local client the settings were saved with.
    static var configured: LocalAIClient {
        LocalAIClient(rawValue: DeckUserDefaults.aiLocalAIClient) ?? .ollama
    }

    var bundleIdentifier: String? {
        switch self {
        case .ollama: return "com.electron.ollama"
        case .lmStudio: return "ai.elementlabs.lmstudio"
        case .openAICompatible: return nil
        }
    }

    /// What stands for the client when its app is not installed.
    var mark: SettingsMenuIcon {
        switch self {
        case .ollama: return .asset("AIProviderOllama")
        case .lmStudio: return .symbol("cpu")
        case .openAICompatible: return .symbol("server.rack")
        }
    }

    var menuIcon: SettingsMenuIcon {
        SettingsAppIcons.icon(bundleIdentifier: bundleIdentifier, path: nil).map { .image($0) } ?? mark
    }

    var iconSource: SettingsItemIcon.Source {
        let apps = bundleIdentifier.map { [$0] } ?? []
        switch self {
        case .ollama:
            return .firstApp(bundleIdentifiers: apps, fallback: .asset("AIProviderOllama", background: "1C1C1E"))
        case .lmStudio:
            return .firstApp(bundleIdentifiers: apps, fallback: .tile(symbol: "cpu", top: "8B7CF8", bottom: "5B4BD8"))
        case .openAICompatible:
            return .tile(symbol: "server.rack", top: "7B8794", bottom: "4B5563")
        }
    }
}
