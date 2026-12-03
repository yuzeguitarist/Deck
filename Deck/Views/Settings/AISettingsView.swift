// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

private extension AIProviderType {
    /// `Assets.xcassets` asset name; ChatGPT subscription and OpenAI API share the OpenAI icon.
    var settingsIconAssetName: String {
        switch self {
        case .chatgpt: return "AIProviderOpenAI"
        case .openaiAPI: return "AIProviderOpenAI"
        case .anthropic: return "AIProviderAnthropic"
        case .ollama: return "AIProviderOllama"
        }
    }

    var title: String {
        switch self {
        case .chatgpt: return NSLocalizedString("ChatGPT 订阅", comment: "AI provider: ChatGPT subscription")
        case .openaiAPI: return NSLocalizedString("OpenAI API", comment: "AI provider: OpenAI API")
        case .anthropic: return NSLocalizedString("Anthropic API", comment: "AI provider: Anthropic API")
        case .ollama: return displayName
        }
    }
}

struct AISettingsView: View {
    @State private var selectedProvider: AIProviderType = .openaiAPI

    @State private var chatGPTLoggedIn = false
    @State private var chatGPTAccount = ""
    @State private var chatGPTModel = AIProviderType.chatgpt.defaultModel
    @State private var chatGPTLoginInProgress = false
    @State private var chatGPTLoginError = ""
    @State private var chatGPTLoginTask: Task<Void, Never>?

    @State private var openAIBaseURL = "https://api.openai.com/v1"
    @State private var openAIAPIKey = ""
    @State private var openAIModel = AIProviderType.openaiAPI.defaultModel

    @State private var anthropicBaseURL = "https://api.anthropic.com/v1"
    @State private var anthropicAPIKey = ""
    @State private var anthropicModel = AIProviderType.anthropic.defaultModel

    @State private var ollamaBaseURL = "http://localhost:11434"
    @State private var ollamaModel = AIProviderType.ollama.defaultModel
    @State private var localAIClient: LocalAIClient = .ollama
    @State private var localAPIKey = ""
    @State private var pendingLocalAIClient: LocalAIClient?
    @State private var showingLocalClientSwitchAlert = false
    @State private var showingLocalClientSwitchError = false
    @State private var discoveredModels: [String]?
    @State private var discoveryError = ""
    @State private var discoveryInProgress = false
    @State private var discoveryRevision = 0
    @State private var modelTestTask: Task<Void, Never>?
    @State private var modelTestInProgress = false
    @State private var modelTestResult = ""

    @State private var aiChatShortcut: KeyboardShortcut = .empty
    @State private var memoryEnabled = DeckUserDefaults.aiMemoryEnabled
    @State private var memoryActiveCount = 0
    @State private var memoryExpiredCount = 0
    @State private var memoryIsCleaning = false
    @State private var memoryCleanupHint = ""
    @State private var sessionContextEnabled = DeckUserDefaults.aiSessionContextEnabled
    @State private var sessionContextActiveCount = 0
    @State private var sessionContextExpiredCount = 0
    @State private var sessionContextIsCleaning = false
    @State private var sessionContextCleanupHint = ""
    @State private var hasLoaded = false

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                providerPickerCard
                providerConfigCard
                if selectedProvider != .chatgpt { modelDiscoveryCard }
                shortcutCard
                memoryCard
                securityHintCard
                disclaimerCard
            }
        }
        .task {
            loadSettingsIfNeeded()
        }
        .task(id: discoveryIdentity) {
            resetModelTest()
            await discoverModels()
        }
        .onChange(of: selectedModelID) { resetModelTest() }
        .onDisappear { resetModelTest() }
        .onChange(of: selectedProvider) {
            persistConfigurationIfNeeded()
            if hasLoaded {
                SettingsNavigationState.shared.refreshSearchResults()
            }
        }
        .onChange(of: chatGPTModel) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: openAIBaseURL) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: openAIModel) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: anthropicBaseURL) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: anthropicModel) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: ollamaBaseURL) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: localAIClient) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: localAPIKey) {
            guard hasLoaded else { return }
            _ = AIKeychainService.shared.setAPIKey(localAPIKey, for: .ollama)
        }
        .onChange(of: ollamaModel) {
            persistConfigurationIfNeeded()
        }
        .onChange(of: openAIAPIKey) {
            guard hasLoaded else { return }
            _ = AIKeychainService.shared.setAPIKey(openAIAPIKey, for: .openaiAPI)
        }
        .onChange(of: anthropicAPIKey) {
            guard hasLoaded else { return }
            _ = AIKeychainService.shared.setAPIKey(anthropicAPIKey, for: .anthropic)
        }
        .onChange(of: memoryEnabled) {
            guard hasLoaded else { return }
            DeckUserDefaults.aiMemoryEnabled = memoryEnabled
            refreshMemoryStats()
        }
        .onChange(of: sessionContextEnabled) {
            guard hasLoaded else { return }
            DeckUserDefaults.aiSessionContextEnabled = sessionContextEnabled
            refreshSessionContextStats()
        }
        .alert(
            NSLocalizedString("切换本地客户端？", comment: "AI settings: confirm changing local client"),
            isPresented: $showingLocalClientSwitchAlert
        ) {
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {
                pendingLocalAIClient = nil
            }
            Button(NSLocalizedString("切换并清除", comment: "AI settings: confirm clearing local client settings"), role: .destructive) {
                guard let client = pendingLocalAIClient else { return }
                pendingLocalAIClient = nil
                guard AIKeychainService.shared.setAPIKey("", for: .ollama) else {
                    DispatchQueue.main.async { showingLocalClientSwitchError = true }
                    return
                }
                localAPIKey = ""
                ollamaModel = ""
                ollamaBaseURL = client.defaultBaseURL
                localAIClient = client
            }
        } message: {
            Text(NSLocalizedString("切换后，当前客户端的地址、模型和 API Token 会被清除，且无法自动恢复。", comment: "AI settings: local client settings are cleared when switching"))
        }
        .alert(
            NSLocalizedString("无法切换本地客户端", comment: "AI settings: local client switch failed"),
            isPresented: $showingLocalClientSwitchError
        ) {
            Button(NSLocalizedString("好", comment: "OK"), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("无法清除已保存的 API Token。请解锁钥匙串后重试。", comment: "AI settings: failed to clear local token"))
        }
    }

    private func aiProviderPickerIcon(for provider: AIProviderType) -> some View {
        Image(provider.settingsIconAssetName)
            .resizable()
            .renderingMode(.template)
            .aspectRatio(contentMode: .fit)
            .frame(width: 16, height: 16)
    }

    private var providerPickerCard: some View {
        SettingsSection(NSLocalizedString("提供商", comment: "AI settings section: Providers")) {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(AIProviderType.allCases) { provider in
                        Button {
                            selectedProvider = provider
                        } label: {
                            HStack(spacing: 8) {
                                aiProviderPickerIcon(for: provider)
                                Text(provider.title)
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                if selectedProvider == provider {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(SettingsColors.accent)
                                }
                            }
                            .foregroundStyle(selectedProvider == provider ? SettingsColors.textPrimary : SettingsColors.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(selectedProvider == provider ? SettingsColors.sidebarSelected : SettingsColors.surfaceVariant)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }
    }

    private var providerConfigCard: some View {
        SettingsCard {
            SettingsSection(NSLocalizedString("配置项", comment: "AI settings section: Configuration")) {
                switch selectedProvider {
                case .chatgpt:
                    chatGPTSection
                case .openaiAPI:
                    openAISection
                case .anthropic:
                    anthropicSection
                case .ollama:
                    ollamaSection
                }
            }
        }
    }

    private var chatGPTSection: some View {
        Group {
            SettingsRow(
                icon: "person.crop.circle",
                iconColor: .green,
                title: NSLocalizedString("账户状态", comment: "AI settings: account status"),
                subtitle: chatGPTLoginInProgress
                    ? NSLocalizedString("正在等待浏览器授权...", comment: "AI settings: waiting browser auth")
                    : chatGPTLoggedIn
                    ? String(format: NSLocalizedString("已登录：%@", comment: "AI settings: signed in as"), chatGPTAccount)
                    : NSLocalizedString("未登录", comment: "AI settings: not signed in")
            ) {
                if chatGPTLoginInProgress {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Button(NSLocalizedString("取消登录", comment: "AI settings: cancel ChatGPT login")) {
                            cancelChatGPTLogin()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(SettingsColors.surfaceVariant)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(SettingsColors.divider, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .buttonStyle(.plain)
                    }
                } else {
                    Button(chatGPTLoggedIn ? NSLocalizedString("退出登录", comment: "AI settings: sign out") : NSLocalizedString("登录 ChatGPT", comment: "AI settings: sign in ChatGPT")) {
                        handleChatGPTLoginButtonTapped()
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(chatGPTLoggedIn ? .red : SettingsColors.accent)
                    .buttonStyle(.plain)
                }
            }

            AIConfigRow(
                icon: "cpu",
                iconColor: .purple,
                title: NSLocalizedString("默认模型", comment: "AI settings: default model"),
                subtitle: NSLocalizedString("模型可用性取决于当前 ChatGPT 账户。也可手动输入模型 ID。", comment: "AI settings: ChatGPT model availability"),
                showDivider: false
            ) {
                modelField($chatGPTModel, suggestions: openAIModels)
            }

            if !chatGPTLoginError.isEmpty {
                AIConfigRow(
                    icon: "exclamationmark.triangle",
                    iconColor: .red,
                    title: NSLocalizedString("登录错误", comment: "AI settings: login error title"),
                    subtitle: chatGPTLoginError,
                    showDivider: false,
                    trailingAlignment: .trailing
                ) {
                    EmptyView()
                }
            }
        }
    }

    private var openAISection: some View {
        Group {
            AIConfigRow(
                icon: "link",
                iconColor: .blue,
                title: NSLocalizedString("API 接口地址", comment: "AI settings: API base URL"),
                showDivider: true
            ) {
                AIInlineTextField(
                    placeholder: "https://api.openai.com/v1",
                    text: $openAIBaseURL
                )
            }

            AIConfigRow(
                icon: "key",
                iconColor: .orange,
                title: NSLocalizedString("API Token", comment: "AI settings: API token"),
                showDivider: true
            ) {
                AIInlineSecureField(
                    placeholder: NSLocalizedString("输入 API Token", comment: "AI settings: enter API token"),
                    text: $openAIAPIKey
                )
            }

            AIConfigRow(
                icon: "cube.box",
                iconColor: .mint,
                title: NSLocalizedString("模型名称", comment: "AI settings: model name"),
                showDivider: true
            ) {
                modelField($openAIModel, suggestions: AIProviderConfiguration.isOfficialOpenAIBaseURL(openAIBaseURL) ? openAIModels : [])
            }

            SettingsHintRow(
                NSLocalizedString("兼容 OpenAI 协议格式的第三方服务（如 DeepSeek、Groq、Together）。", comment: "AI settings: OpenAI compatible hint"),
                showDivider: false
            )
        }
    }

    private var anthropicSection: some View {
        Group {
            AIConfigRow(
                icon: "link",
                iconColor: .blue,
                title: NSLocalizedString("API 接口地址", comment: "AI settings: API base URL"),
                showDivider: true
            ) {
                AIInlineTextField(
                    placeholder: "https://api.anthropic.com/v1",
                    text: $anthropicBaseURL
                )
            }

            AIConfigRow(
                icon: "key",
                iconColor: .orange,
                title: NSLocalizedString("API Token", comment: "AI settings: API token"),
                showDivider: true
            ) {
                AIInlineSecureField(
                    placeholder: NSLocalizedString("输入 API Token", comment: "AI settings: enter API token"),
                    text: $anthropicAPIKey
                )
            }

            AIConfigRow(
                icon: "cube.box",
                iconColor: .mint,
                title: NSLocalizedString("模型名称", comment: "AI settings: model name"),
                showDivider: true
            ) {
                modelField($anthropicModel, suggestions: ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5", "claude-fable-5-1"])
            }

            SettingsHintRow(
                NSLocalizedString("第三方 Anthropic 兼容服务（如 MiniMax）：若文档中的基址不含 `/v1`，可直接粘贴；Deck 会自动补全 Messages 路径。", comment: "AI settings: Anthropic compatible third-party hint"),
                showDivider: false
            )
        }
    }

    private var ollamaSection: some View {
        Group {
            AIConfigRow(
                icon: "desktopcomputer", iconColor: .purple,
                title: NSLocalizedString("本地客户端", comment: "AI settings: local client")
            ) {
                Picker(NSLocalizedString("本地客户端", comment: "AI settings: local client"), selection: Binding(
                    get: { localAIClient },
                    set: { client in
                        guard client != localAIClient else { return }
                        pendingLocalAIClient = client
                        showingLocalClientSwitchAlert = true
                    }
                )) {
                    ForEach(LocalAIClient.allCases) { client in
                        Text(client.title).tag(client)
                    }
                }
                .labelsHidden()
            }

            AIConfigRow(
                icon: "link", iconColor: .blue,
                title: NSLocalizedString("本地 API 地址", comment: "AI settings: local API URL")
            ) {
                AIInlineTextField(placeholder: localAIClient.defaultBaseURL, text: $ollamaBaseURL)
            }

            AIConfigRow(
                icon: "key", iconColor: .orange,
                title: NSLocalizedString("API Token（可选）", comment: "AI settings: optional token")
            ) {
                AIInlineSecureField(
                    placeholder: NSLocalizedString("仅在服务开启认证时填写", comment: "AI settings: local token hint"),
                    text: $localAPIKey
                )
            }

            AIConfigRow(
                icon: "cube.box", iconColor: .mint,
                title: NSLocalizedString("模型名称", comment: "AI settings: model name")
            ) {
                modelField($ollamaModel, suggestions: [])
            }

            SettingsHintRow(
                localAIClient == .ollama
                    ? NSLocalizedString("请启动 Ollama 并下载模型，然后检测模型列表。", comment: "AI settings: Ollama setup")
                    : NSLocalizedString("请启动客户端的 OpenAI 兼容 API 服务。支持 LM Studio、llama.cpp、MLX、vLLM 等；端口与地址以客户端设置为准。", comment: "AI settings: compatible local setup"),
                showDivider: false
            )
        }
    }

    private var openAIModels: [String] {
        ["gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-astra", "gpt-6-luna"]
    }

    private func modelField(_ model: Binding<String>, suggestions: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AIInlineTextField(
                placeholder: selectedProvider == .ollama
                    ? NSLocalizedString("检测后选择，或输入模型 ID", comment: "AI settings: local model placeholder")
                    : selectedProvider.defaultModel,
                text: model
            )
            if !suggestions.isEmpty || !(discoveredModels ?? []).isEmpty {
                Menu(NSLocalizedString("选择模型", comment: "AI settings: choose model")) {
                    if selectedProvider != .chatgpt, let models = discoveredModels, !models.isEmpty {
                        Section(NSLocalizedString("服务返回的模型", comment: "AI settings: detected models")) {
                            ForEach(models, id: \.self) { id in
                                Button(id) { model.wrappedValue = id }
                            }
                        }
                    }
                    if !suggestions.isEmpty {
                        Section(NSLocalizedString("常用模型（以账户权限为准）", comment: "AI settings: suggested models")) {
                            ForEach(suggestions, id: \.self) { id in
                                Button(id) { model.wrappedValue = id }
                            }
                        }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var modelDiscoveryCard: some View {
        SettingsCard {
            AIConfigRow(
                icon: "dot.radiowaves.left.and.right", iconColor: .blue,
                title: NSLocalizedString("模型探测", comment: "AI settings: model discovery"),
                subtitle: discoveryStatus,
                showDivider: false
            ) {
                HStack(spacing: 8) {
                    if discoveryInProgress { ProgressView().controlSize(.small) }
                    Button(NSLocalizedString("检测模型", comment: "AI settings: detect models")) {
                        discoveryRevision += 1
                    }
                    .disabled(discoveryInProgress)
                    .buttonStyle(.bordered)
                    Button(NSLocalizedString("测试模型", comment: "AI settings: test model")) {
                        testSelectedModel()
                    }
                    .disabled(modelTestInProgress || selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.bordered)
                    if modelTestInProgress { ProgressView().controlSize(.small) }
                }
                Text(NSLocalizedString("测试会发送一条简短消息，云端服务可能产生少量费用。", comment: "AI settings: model test hint"))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                if !modelTestResult.isEmpty {
                    Text(modelTestResult)
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func resetModelTest() {
        modelTestTask?.cancel()
        modelTestTask = nil
        modelTestInProgress = false
        modelTestResult = ""
    }

    private func testSelectedModel() {
        resetModelTest()
        persistConfigurationIfNeeded()
        let provider: AIProviderProtocol
        switch selectedProvider {
        case .chatgpt: provider = ChatGPTProvider()
        case .openaiAPI: provider = OpenAIAPIProvider()
        case .anthropic: provider = AnthropicProvider()
        case .ollama:
            provider = localAIClient == .ollama ? OllamaProvider() : OpenAIAPIProvider(localMode: true)
        }
        modelTestInProgress = true
        modelTestTask = Task { @MainActor in
            defer { if !Task.isCancelled { modelTestInProgress = false } }
            do {
                var receivedText = false
                for try await event in provider.sendMessage(messages: [.user(text: "Reply with OK only.", attachments: [])], tools: [], stream: false) {
                    try Task.checkCancellation()
                    if case .done(let message) = event {
                        receivedText = !message.content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                }
                guard !Task.isCancelled else { return }
                modelTestResult = receivedText
                    ? NSLocalizedString("模型已成功生成回复。工具调用能力需由模型与服务支持。", comment: "AI settings: model test succeeded")
                    : NSLocalizedString("服务未返回文本回复，请检查模型与接口配置。", comment: "AI settings: model test empty")
            } catch {
                guard !Task.isCancelled else { return }
                modelTestResult = error.localizedDescription
            }
        }
    }

    private var selectedModelID: String {
        switch selectedProvider {
        case .chatgpt: return chatGPTModel
        case .openaiAPI: return openAIModel
        case .anthropic: return anthropicModel
        case .ollama: return ollamaModel
        }
    }

    private var discoveryStatus: String {
        if discoveryInProgress {
            return NSLocalizedString("正在读取服务的真实模型列表…", comment: "AI settings: discovering models")
        }
        if !discoveryError.isEmpty { return discoveryError }
        guard let models = discoveredModels else {
            return NSLocalizedString("填写接口地址后检测；也可手动输入模型 ID。", comment: "AI settings: discovery idle")
        }
        if models.isEmpty {
            return NSLocalizedString("服务已连接，但未返回模型。请先下载或加载模型，再重新检测。", comment: "AI settings: no models")
        }
        let selected = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selected.isEmpty && !models.contains(selected)
            && !(selectedProvider == .ollama && localAIClient == .ollama && models.contains(selected + ":latest")) {
            return NSLocalizedString("已读取模型列表，但当前模型未在列表中。请选择返回的模型，或确认手动输入的 ID。", comment: "AI settings: selected model missing")
        }
        return String(format: NSLocalizedString("已读取 %d 个模型。列表表示服务可见模型；实际生成与工具调用取决于模型和服务能力。", comment: "AI settings: model list result"), models.count)
    }

    private var discoveryBaseURL: String {
        switch selectedProvider {
        case .chatgpt: return ""
        case .openaiAPI: return openAIBaseURL
        case .anthropic: return anthropicBaseURL
        case .ollama: return ollamaBaseURL
        }
    }

    private var discoveryAPIKey: String {
        switch selectedProvider {
        case .chatgpt: return ""
        case .openaiAPI: return openAIAPIKey
        case .anthropic: return anthropicAPIKey
        case .ollama: return localAPIKey
        }
    }

    private var discoveryIdentity: String {
        [String(hasLoaded), selectedProvider.rawValue, discoveryBaseURL, discoveryAPIKey,
         localAIClient.rawValue, String(discoveryRevision)].joined(separator: "\n")
    }

    @MainActor
    private func discoverModels() async {
        discoveredModels = nil
        discoveryError = ""
        discoveryInProgress = false
        guard hasLoaded, selectedProvider != .chatgpt else { return }
        let identity = discoveryIdentity
        let provider = selectedProvider
        let baseURL = discoveryBaseURL
        let apiKey = discoveryAPIKey
        let client = localAIClient
        discoveryInProgress = true
        do {
            try await Task.sleep(for: .milliseconds(450))
            if provider != .ollama && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discoveryError = NSLocalizedString("请先填写 API Token，再检测模型。", comment: "AI settings: discovery needs token")
                discoveryInProgress = false
                return
            }
            let models = try await AIModelDiscovery().models(provider: provider, baseURL: baseURL, apiKey: apiKey, localClient: client)
            guard !Task.isCancelled, identity == discoveryIdentity else { return }
            discoveredModels = models
            discoveryInProgress = false
            if provider == .ollama && ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && models.count == 1 {
                ollamaModel = models[0]
            }
        } catch {
            guard !Task.isCancelled, identity == discoveryIdentity else { return }
            discoveryInProgress = false
            if let error = error as? URLError, [.cannotConnectToHost, .cannotFindHost, .timedOut].contains(error.code) {
                discoveryError = NSLocalizedString("无法连接服务。请确认服务已启动、API 已开启，且地址与端口正确。", comment: "AI settings: discovery unreachable")
            } else {
                discoveryError = NSLocalizedString("模型探测失败：", comment: "AI settings: discovery failed") + error.localizedDescription
            }
        }
    }

    private var shortcutCard: some View {
        SettingsCard {
            SettingsSection(NSLocalizedString("快捷键", comment: "AI settings section: shortcut")) {
                SettingsRow(
                    icon: "keyboard",
                    iconColor: .indigo,
                    title: NSLocalizedString("AI 聊天窗口", comment: "AI settings: chat window shortcut"),
                    subtitle: NSLocalizedString("默认 Option + Shift + Space", comment: "AI settings: default shortcut hint"),
                    showDivider: false
                ) {
                    ShortcutRecorderView("ai_chat", binding: $aiChatShortcut) {
                        DeckUserDefaults.aiChatShortcut = aiChatShortcut
                    }
                }
            }
        }
    }

    private var memoryCard: some View {
        SettingsCard {
            SettingsSection(NSLocalizedString("记忆", comment: "AI settings section: memory")) {
                SettingsRow(
                    icon: "brain.head.profile",
                    iconColor: .teal,
                    title: NSLocalizedString("跨窗口记忆", comment: "AI settings: cross-window memory title"),
                    subtitle: memoryEnabled
                        ? NSLocalizedString("开启后，AI 可在回复前按需调用记忆工具，每轮最多记录 1 条。", comment: "AI settings: memory enabled subtitle")
                        : NSLocalizedString("关闭后，不再新增记忆，也不会注入到 AI 请求。", comment: "AI settings: memory disabled subtitle"),
                    showDivider: true
                ) {
                    Toggle("", isOn: $memoryEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                SettingsRow(
                    icon: "tray.full",
                    iconColor: .indigo,
                    title: NSLocalizedString("记忆状态", comment: "AI settings: memory stats title"),
                    subtitle: String(
                        format: NSLocalizedString("活跃 %d 条，待整理 %d 条", comment: "AI settings: memory stats subtitle"),
                        memoryActiveCount,
                        memoryExpiredCount
                    ),
                    showDivider: true
                ) {
                    HStack(spacing: 10) {
                        if memoryIsCleaning {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Button(memoryIsCleaning
                               ? NSLocalizedString("整理中...", comment: "AI settings: memory cleanup in progress")
                               : NSLocalizedString("一键整理", comment: "AI settings: memory cleanup button")) {
                            runMemoryCleanup()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(SettingsColors.surfaceVariant)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(SettingsColors.divider, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .buttonStyle(.plain)
                        .disabled(memoryIsCleaning)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                SettingsHintRow(
                    memoryCleanupHint.isEmpty
                        ? NSLocalizedString("记忆内容最多 30 个字，由 AI 主动调用记录工具保存；默认不自动删，需手动整理。", comment: "AI settings: memory hint")
                        : memoryCleanupHint,
                    showDivider: true
                )
            }

            SettingsSection(NSLocalizedString("会话长上下文", comment: "AI settings section: session context")) {
                SettingsRow(
                    icon: "doc.text.fill",
                    iconColor: .cyan,
                    title: NSLocalizedString("加密长上下文", comment: "AI settings: session context toggle title"),
                    subtitle: sessionContextEnabled
                        ? NSLocalizedString("开启后，每轮注入摘要索引；正文按需通过工具读取，每轮最多保存 1 条。", comment: "AI settings: session context enabled subtitle")
                        : NSLocalizedString("关闭后，不注入索引，也无法保存新的长上下文。", comment: "AI settings: session context disabled subtitle"),
                    showDivider: true
                ) {
                    Toggle("", isOn: $sessionContextEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                SettingsRow(
                    icon: "tray.full",
                    iconColor: .blue,
                    title: NSLocalizedString("长上下文状态", comment: "AI settings: session context stats title"),
                    subtitle: String(
                        format: NSLocalizedString("活跃 %d 条，待整理 %d 条", comment: "AI settings: session context stats subtitle"),
                        sessionContextActiveCount,
                        sessionContextExpiredCount
                    ),
                    showDivider: true
                ) {
                    HStack(spacing: 10) {
                        if sessionContextIsCleaning {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Button(sessionContextIsCleaning
                               ? NSLocalizedString("整理中...", comment: "AI settings: session context cleanup in progress")
                               : NSLocalizedString("一键整理", comment: "AI settings: session context cleanup button")) {
                            runSessionContextCleanup()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(SettingsColors.surfaceVariant)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(SettingsColors.divider, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .buttonStyle(.plain)
                        .disabled(sessionContextIsCleaning)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                SettingsHintRow(
                    sessionContextCleanupHint.isEmpty
                        ? NSLocalizedString("每条为独立加密文件；标题与来源有长度规则，正文有上限。与「跨窗口记忆」互补：短事实用记忆，长项目态用此处。", comment: "AI settings: session context hint")
                        : sessionContextCleanupHint,
                    showDivider: false
                )
            }
        }
    }

    private var securityHintCard: some View {
        SettingsCard {
            SettingsInfoContent(
                icon: "lock.shield",
                iconColor: .green,
                title: NSLocalizedString("安全与隐私", comment: "AI settings: security and privacy title"),
                items: [
                    NSLocalizedString("API 密钥通过 macOS Keychain 安全存储，不会上传至任何服务器。", comment: "AI settings: keychain hint improved"),
                    NSLocalizedString("登录 ChatGPT 会打开系统浏览器完成 OAuth 授权，Deck 不会保存您的密码。", comment: "AI settings: OAuth browser hint improved"),
                    NSLocalizedString("对话记录和 AI 记忆仅保存在本地，不会与第三方共享。", comment: "AI settings: local history and memory hint improved")
                ]
            )
        }
    }

    private var disclaimerCard: some View {
        SettingsCard {
            SettingsInfoContent(
                icon: "exclamationmark.triangle",
                iconColor: .orange,
                title: NSLocalizedString("免责声明", comment: "AI settings: disclaimer title"),
                items: [
                    NSLocalizedString("AI 生成的内容可能存在错误或不准确之处，请自行核实。", comment: "AI settings: disclaimer accuracy"),
                    NSLocalizedString("使用第三方 API 时，您的数据将发送至对应服务商，请遵守其使用条款。", comment: "AI settings: disclaimer third party"),
                    NSLocalizedString("Deck 不对 AI 生成内容的准确性、完整性或适用性承担任何责任。", comment: "AI settings: disclaimer liability")
                ]
            )
        }
    }

    private func loadSettingsIfNeeded() {
        guard !hasLoaded else { return }

        let config = AIProviderConfiguration.fromUserDefaults()
        selectedProvider = config.providerType
        chatGPTModel = config.chatGPTModel.isEmpty ? AIProviderType.chatgpt.defaultModel : config.chatGPTModel
        openAIBaseURL = config.openAIBaseURL
        openAIModel = config.openAIModel.isEmpty ? AIProviderType.openaiAPI.defaultModel : config.openAIModel
        anthropicBaseURL = config.anthropicBaseURL
        anthropicModel = config.anthropicModel.isEmpty ? AIProviderType.anthropic.defaultModel : config.anthropicModel
        ollamaBaseURL = config.ollamaBaseURL
        ollamaModel = config.ollamaModel
        localAIClient = config.localAIClient
        localAPIKey = AIKeychainService.shared.getAPIKey(for: .ollama) ?? ""

        openAIAPIKey = AIKeychainService.shared.getAPIKey(for: .openaiAPI) ?? ""
        anthropicAPIKey = AIKeychainService.shared.getAPIKey(for: .anthropic) ?? ""

        aiChatShortcut = DeckUserDefaults.aiChatShortcut
        memoryEnabled = DeckUserDefaults.aiMemoryEnabled
        sessionContextEnabled = DeckUserDefaults.aiSessionContextEnabled

        refreshChatGPTAccountState()
        refreshMemoryStats()
        refreshSessionContextStats()
        hasLoaded = true
    }

    private func persistConfigurationIfNeeded() {
        guard hasLoaded else { return }
        let config = AIProviderConfiguration(
            providerType: selectedProvider,
            chatGPTModel: normalized(chatGPTModel, fallback: AIProviderType.chatgpt.defaultModel),
            openAIBaseURL: normalized(openAIBaseURL, fallback: "https://api.openai.com/v1"),
            openAIModel: normalized(openAIModel, fallback: AIProviderType.openaiAPI.defaultModel),
            anthropicBaseURL: normalized(anthropicBaseURL, fallback: "https://api.anthropic.com/v1"),
            anthropicModel: normalized(anthropicModel, fallback: AIProviderType.anthropic.defaultModel),
            ollamaBaseURL: normalized(ollamaBaseURL, fallback: localAIClient.defaultBaseURL),
            ollamaModel: ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines),
            localAIClient: localAIClient
        )
        config.persistToUserDefaults()
    }

    private func handleChatGPTLoginButtonTapped() {
        if chatGPTLoggedIn {
            chatGPTLoginTask?.cancel()
            chatGPTLoginTask = nil
            AIOAuthService.shared.logout()
            chatGPTLoginError = ""
            refreshChatGPTAccountState()
            return
        }

        chatGPTLoginTask?.cancel()
        chatGPTLoginInProgress = true
        chatGPTLoginError = ""

        chatGPTLoginTask = Task {
            do {
                let tokens = try await AIOAuthService.shared.startBrowserLogin(openBrowser: true)
                await MainActor.run {
                    selectedProvider = .chatgpt
                    chatGPTAccount = tokens.userEmail ?? tokens.accountId ?? NSLocalizedString("已登录", comment: "AI settings: signed in generic")
                    chatGPTLoggedIn = true
                    persistConfigurationIfNeeded()
                }
            } catch is CancellationError {
                await MainActor.run {
                    chatGPTLoginError = ""
                }
            } catch AIOAuthError.loginCancelled {
                await MainActor.run {
                    chatGPTLoginError = ""
                }
            } catch {
                await MainActor.run {
                    chatGPTLoginError = error.localizedDescription.isEmpty
                        ? NSLocalizedString("登录失败，请稍后重试。", comment: "AI settings: login failed generic")
                        : error.localizedDescription
                }
            }

            await MainActor.run {
                chatGPTLoginInProgress = false
                refreshChatGPTAccountState()
                chatGPTLoginTask = nil
            }
        }
    }

    private func cancelChatGPTLogin() {
        AIOAuthService.shared.cancelCurrentLogin()
        chatGPTLoginTask?.cancel()
    }

    private func refreshChatGPTAccountState() {
        let service = AIOAuthService.shared
        let loggedIn = service.isLoggedIn()
        chatGPTLoggedIn = loggedIn

        guard loggedIn else {
            chatGPTAccount = NSLocalizedString("未登录", comment: "AI settings: not signed in")
            return
        }

        if let email = service.currentUserEmail()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !email.isEmpty {
            chatGPTAccount = email
            return
        }
        if let accountId = service.currentAccountId()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !accountId.isEmpty {
            chatGPTAccount = accountId
            return
        }
        chatGPTAccount = NSLocalizedString("已登录", comment: "AI settings: signed in generic")
    }

    private func normalized(_ value: String, fallback: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private func refreshMemoryStats() {
        Task {
            let stats = await AIMemoryService.shared.memoryStats()
            await MainActor.run {
                memoryActiveCount = stats.activeCount
                memoryExpiredCount = stats.expiredCount
            }
        }
    }

    private func runMemoryCleanup() {
        guard !memoryIsCleaning else { return }
        memoryIsCleaning = true
        memoryCleanupHint = ""

        Task {
            let result = await AIMemoryService.shared.cleanupExpiredMemories()
            let stats = await AIMemoryService.shared.memoryStats()
            await MainActor.run {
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
    }

    private func refreshSessionContextStats() {
        Task {
            let stats = await AIContextNoteService.shared.contextNoteStats()
            await MainActor.run {
                sessionContextActiveCount = stats.activeCount
                sessionContextExpiredCount = stats.expiredCount
            }
        }
    }

    private func runSessionContextCleanup() {
        guard !sessionContextIsCleaning else { return }
        sessionContextIsCleaning = true
        sessionContextCleanupHint = ""

        Task {
            let result = await AIContextNoteService.shared.cleanupExpiredNotes()
            let stats = await AIContextNoteService.shared.contextNoteStats()
            await MainActor.run {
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
}

private struct AIInlineTextField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(SettingsColors.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(SettingsColors.surfaceVariant)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct AIInlineSecureField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        SecureField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(SettingsColors.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(SettingsColors.surfaceVariant)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct AIConfigRow<Trailing: View>: View {
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String?
    let showDivider: Bool
    let trailingAlignment: Alignment
    let trailing: Trailing

    init(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String? = nil,
        showDivider: Bool = true,
        trailingAlignment: Alignment = .leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.showDivider = showDivider
        self.trailingAlignment = trailingAlignment
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: SettingsMetrics.titleFontSize))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: SettingsMetrics.subtitleFontSize))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.top, 11)
            .settingsAnchor(title, cornerRadius: SettingsMetrics.groupRadius - 4)

            trailing
                .frame(maxWidth: .infinity, alignment: trailingAlignment)
                .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                .padding(.top, 7)
                .padding(.bottom, 11)

            if showDivider {
                SettingsDivider()
            }
        }
    }
}

#Preview {
    AISettingsView()
}
