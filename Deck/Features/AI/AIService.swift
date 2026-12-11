// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// AI service orchestration (provider routing + conversation persistence)

import Foundation

@MainActor
final class AIService {
    static let shared = AIService()

    struct ContextUsageSnapshot: Sendable, Equatable {
        let estimatedTokens: Int
        let contextWindowSize: Int

        var usageRatio: Double {
            guard contextWindowSize > 0 else { return 0 }
            return min(max(Double(estimatedTokens) / Double(contextWindowSize), 0), 1)
        }
    }

    let conversationStore: AIConversationStore
    let toolService: AIToolService
    let skillRuntimeService: AISkillRuntimeService
    let memoryService: AIMemoryService
    private var providerCache: [AIProviderType: AIProviderProtocol] = [:]
    private var cachedLocalAIClient: LocalAIClient = .ollama
    private var lastPreparation = Date.distantPast
    private var preparedChat: UUID?
    /// The answer being written in each chat. Chats answer side by side; a new message in a chat ends its answer.
    private var answers: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    /// Chats that got a message and have no answer yet, each with a task that ends when its start has.
    /// Deck and deckclip can write in the same chat.
    private var starting: [UUID: Task<Void, Never>] = [:]

    private init() {
        self.conversationStore = .shared
        self.toolService = .shared
        self.skillRuntimeService = .shared
        self.memoryService = .shared
    }

    /// Gets the model ready while a message is being written in `chat`, nil for a new one. Can be called
    /// again and again.
    func prepareAnswer(in chat: AIConversation?) {
        guard -lastPreparation.timeIntervalSinceNow > 15 || preparedChat != chat?.id else { return }
        (lastPreparation, preparedChat) = (Date(), chat?.id)
        let provider = configuredProvider()
        guard provider.isConfigured, chat.map({ !isAnswering($0.id) }) ?? true else { return }
        if let agent = provider as? AgentCLIProvider {
            agent.prepare(chat: chat, standingInstructions: standingInstructions(for: agent.providerType), tools: tools(for: agent, in: chat))
        } else {
            Task(priority: .userInitiated) { await provider.prepare() }
        }
    }

    /// The tools a model gets in `chat`. An agent asks for them once, and a folder may come later.
    func tools(_ names: Set<String>? = nil, for provider: AIProviderProtocol, in chat: AIConversation?) -> [AIToolDefinition] {
        defaultTools(names, hasFolders: provider is AgentCLIProvider || chat?.folders.isEmpty == false)
    }

    func defaultTools(_ names: Set<String>? = nil, hasFolders: Bool = false) -> [AIToolDefinition] {
        toolService.toolDefinitions(named: names, hasFolders: hasFolders)
    }

    func listConversations(
        query: String,
        cursor: AIConversationCursor?,
        limit: Int = 30
    ) async -> AIConversationPage {
        await conversationStore.listSummaries(query: query, cursor: cursor, limit: limit)
    }

    func createConversation() async throws -> AIConversation {
        let config = AIProviderConfiguration.fromUserDefaults()
        return try await conversationStore.createConversation(provider: config.providerType, model: config.selectedModel)
    }

    func loadConversation(id: UUID) async throws -> AIConversation {
        var conversation = try await conversationStore.loadConversation(id: id)
        conversation.messages = await Self.normalizedConversationMessagesAsync(conversation.messages)
        return conversation
    }

    func deleteConversation(id: UUID) async throws {
        // An answer still being written would save the chat again.
        await cancelAnswer(in: id)?.value
        try await conversationStore.delete(id: id)
        await AgentSessionPool.shared.forget(conversation: id)
        CursorWorkspace.remove(id)
        toolService.forgetChat(id)
    }

    func renameConversation(id: UUID, newTitle: String) async throws {
        try await conversationStore.rename(id: id, newTitle: newTitle)
    }

    /// Summarizes the older part of a chat now, with what to pay attention to if the person said so;
    /// nil when there is nothing to summarize. The model of the chat writes the summary: a chat with a local model stays on
    /// the Mac.
    func compactConversation(id: UUID, focus: String? = nil) async throws -> AIConversation? {
        try Task.checkCancellation()
        var (conversation, revision) = try await conversationStore.loadConversationForCompaction(id: id)
        let provider = provider(for: conversation.provider)
        guard provider.isConfigured else {
            throw AIProviderError.notConfigured(NSLocalizedString("未连接 AI 账户。请在 AI 设置中添加账户。", comment: "Smart Rule error: provider not configured"))
        }
        conversation.messages = await Self.normalizedConversationMessagesAsync(conversation.messages)
        let chat = conversation
        return try await AIModelOverride.$current.withValue(AIModelChoice(provider: chat.provider, model: chat.model)) {
            let compactor = compactor(for: provider, instructions: standingInstructions(for: provider.providerType), tools: defaultTools())
            guard let compacted = try await compactor.summarized(chat, focus: focus ?? "") else { return nil }
            try await conversationStore.saveConversation(compacted, replacing: revision)
            return compacted
        }
    }

    /// How much of what fits into the model's context a chat takes.
    func estimateContextUsageSnapshot(for conversation: AIConversation?) async -> ContextUsageSnapshot {
        let provider = configuredProvider()
        let budget = AIContextBudget(window: provider.contextWindowSize)
        guard let conversation, !conversation.messages.isEmpty else {
            return ContextUsageSnapshot(estimatedTokens: 0, contextWindowSize: budget.limit)
        }
        let compactor = compactor(for: provider, instructions: standingInstructions(for: provider.providerType), tools: tools(for: provider, in: conversation))
        let size = await Task.detached { compactor.size(of: conversation) }.value
        return ContextUsageSnapshot(estimatedTokens: size, contextWindowSize: budget.limit)
    }

    private func compactor(for provider: AIProviderProtocol, instructions: String, tools: [AIToolDefinition], window: Int? = nil) -> AICompactService {
        AICompactService(
            budget: AIContextBudget(window: window ?? provider.contextWindowSize),
            overhead: AITokenEstimator.estimateTokenCount(for: instructions) + AITokenEstimator.estimateTokenCount(for: tools)
        ) { instructions, request in
            try await Self.answer(to: request, instructions: instructions, provider: provider)
        }
    }

    private static func answer(to request: String, instructions: String, provider: AIProviderProtocol) async throws -> String {
        let events = provider.sendMessage(
            messages: [.system(instructions), .user(text: request)], tools: [], stream: false, context: AIProviderCallContext(codexSessionID: UUID()))
        var written = ""
        for try await event in events {
            switch event {
            case .textDelta(let text): written += text
            case .done(let message) where !message.content.text.isEmpty: written = message.content.text
            default: continue
            }
        }
        return written
    }

    /// Shortens the chat when it has become too long for the model, and puts together what the model
    /// is sent. `window` is for when the model turned out to take less than it is known for.
    func prepare(
        _ conversation: AIConversation,
        prompt: (standing: String, turnContext: String),
        provider: AIProviderProtocol,
        tools: [AIToolDefinition],
        window: Int? = nil,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> (conversation: AIConversation, messages: [AIMessage]) {
        // A provider that keeps the conversation itself also shortens it.
        guard !provider.managesOwnContext else {
            let (sent, kept) = await showingPictures(of: conversation, to: provider)
            let currentSavedFacts = await savedFacts()
            return (
                kept,
                AICompactService.messages(
                    forAgent: sent,
                    instructions: Self.systemPrompt(prompt),
                    activeSavedFacts: currentSavedFacts
                )
            )
        }
        let compactor = compactor(for: provider, instructions: prompt.standing + prompt.turnContext, tools: tools, window: window)
        var conversation = conversation
        let shortened = try await compactor.shortened(conversation) { continuation.yield(.compacting(attempt: 1)) }
        try Task.checkCancellation()
        if let shortened {
            let boundary = shortened.latestCompactBoundary
            let isNew = boundary != nil && boundary?.id != conversation.latestCompactBoundary?.id
            conversation = shortened
            if isNew, let last = conversation.messages.lastIndex(where: { $0.role == .user }) {
                // Context that was attached to the removed messages.
                conversation.messages[last].content.context = nil
                conversation.messages[last].content.context = await messageContext(in: conversation)
            }
            try await conversationStore.saveConversation(conversation)
            continuation.yield(.conversationUpdated(conversation))
            if let boundary, isNew { continuation.yield(.compactCompleted(boundary)) }
        }
        let (sent, kept) = await showingPictures(of: conversation, to: provider)
        let currentSavedFacts = await savedFacts()
        let messages = AICompactService.messages(
            for: sent,
            instructions: prompt.standing,
            activeSavedFacts: currentSavedFacts
        )
        return (kept, await Task.detached { compactor.fitted(messages) }.value)
    }

    /// Whether the chat is being answered.
    func isAnswering(_ conversation: UUID) -> Bool {
        answers[conversation] != nil || starting[conversation] != nil
    }

    /// Keeps other messages out of a chat until the answer to this one begins. Stopping the answer
    /// meanwhile cancels the start, or, once the message is saved, the answer it begins.
    func whileStarting<T: Sendable>(_ conversation: UUID?, _ body: @escaping () async throws -> T) async throws -> T {
        guard let conversation else { return try await body() }
        guard starting[conversation] == nil else {
            throw AIProviderError.service(NSLocalizedString("正在生成回复。请等待完成，然后重试。", comment: "DeckClip: the chat is being answered"))
        }
        // In a task of its own, which stopping can cancel; the caller's is out of reach.
        let start = Task { try await body() }
        starting[conversation] = Task {
            await withTaskCancellationHandler { _ = await start.result } onCancel: { start.cancel() }
            await self.answerEnd(in: conversation)
        }
        defer { starting[conversation] = nil }
        return try await withTaskCancellationHandler { try await start.value } onCancel: { start.cancel() }
    }

    /// Waits until the answer being written in the chat, if any, has ended and is saved.
    func answerEnd(in conversation: UUID) async {
        await answers[conversation]?.task.value
    }

    func beginAnswer(in conversation: UUID, id: UUID, task: Task<Void, Never>) {
        answers[conversation]?.task.cancel()
        answers[conversation] = (id, task)
    }

    func endAnswer(in conversation: UUID, id: UUID) {
        guard isAnswer(id, in: conversation) else { return }
        answers[conversation] = nil
    }

    /// Whether the answer `id` is the one the chat is being given now.
    func isAnswer(_ id: UUID, in conversation: UUID) -> Bool {
        answers[conversation]?.id == id
    }

    /// Stops the answer in the chat, or its start, and returns what ends when it has stopped.
    func cancelAnswer(in conversation: UUID) -> Task<Void, Never>? {
        let task = answers[conversation]?.task ?? starting[conversation]
        task?.cancel()
        return task
    }

    private func cancelAnswers() {
        for answer in answers.values { answer.task.cancel() }
        answers.removeAll()
    }

    #if DEBUG
    func setProviderForTesting(_ provider: AIProviderProtocol, for type: AIProviderType) {
        cancelAnswers()
        if type == .ollama { cachedLocalAIClient = AIProviderConfiguration.fromUserDefaults().localAIClient }
        providerCache[type] = provider
    }

    func resetProvidersForTesting() {
        cancelAnswers()
        providerCache.removeAll()
    }
    #endif

    func configuredProvider() -> AIProviderProtocol {
        provider(for: AIProviderConfiguration.fromUserDefaults().providerType)
    }

    func provider(for type: AIProviderType) -> AIProviderProtocol {
        let config = AIProviderConfiguration.fromUserDefaults()
        // Local clients can change protocol without changing the persisted provider ID.
        if type == .ollama && cachedLocalAIClient != config.localAIClient {
            providerCache[.ollama] = nil
            cachedLocalAIClient = config.localAIClient
        }
        if let cached = providerCache[type] {
            return cached
        }

        let provider: AIProviderProtocol
        switch type {
        case .chatgpt:
            provider = ChatGPTProvider.shared
        case .openaiAPI:
            provider = OpenAIAPIProvider.shared
        case .anthropic:
            provider = AnthropicProvider.shared
        case .openRouter:
            provider = OpenAIAPIProvider.openRouter
        case .compatible:
            provider = OpenAIAPIProvider.compatible
        case .ollama:
            provider = config.localAIClient == .ollama ? OllamaProvider.shared : OpenAIAPIProvider.local
        case .claude:
            provider = AgentCLIProvider.claude
        case .cursor:
            provider = AgentCLIProvider.cursor
        case .gemini:
            provider = AgentCLIProvider.gemini
        }
        providerCache[type] = provider
        return provider
    }
}
