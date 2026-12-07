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

        var usagePercent: Int {
            Int((usageRatio * 100).rounded())
        }

        var usagePercentText: String {
            let percentValue = usageRatio * 100
            if percentValue < 0.05 {
                return "0%"
            }
            if percentValue < 10 {
                return String(format: "%.1f%%", percentValue)
            }
            return "\(usagePercent)%"
        }
    }

    private let conversationStore: AIConversationStore
    let toolService: AIToolService
    let skillRuntimeService: AISkillRuntimeService
    let memoryService: AIMemoryService
    private var providerCache: [AIProviderType: AIProviderProtocol] = [:]
    private var cachedLocalAIClient: LocalAIClient = .ollama
    private var activeStreamTask: Task<Void, Never>?
    private var activeStreamID: UUID?

    private init() {
        self.conversationStore = .shared
        self.toolService = .shared
        self.skillRuntimeService = .shared
        self.memoryService = .shared
    }

    var hasActiveRequest: Bool {
        activeStreamTask != nil
    }

    /// Gets the agent of a plan that runs through a command-line tool ready before a new chat's
    /// first message.
    func prepareAgentForNewChat() {
        guard let agent = configuredProvider() as? AgentCLIProvider else { return }
        agent.prepareForNewChat(standingInstructions: standingInstructions(for: agent.providerType), tools: defaultTools())
    }

    func defaultTools() -> [AIToolDefinition] {
        toolService.defaultToolDefinitions()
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
        try await conversationStore.delete(id: id)
        await AgentSessionPool.shared.forget(conversation: id)
        CursorWorkspace.remove(id)
    }

    func renameConversation(id: UUID, newTitle: String) async throws {
        try await conversationStore.rename(id: id, newTitle: newTitle)
    }

    func compactConversationForDeckClip(
        id: UUID,
        validateBeforeSave: () throws -> Void
    ) async throws -> AIConversation? {
        try Task.checkCancellation()
        let provider = configuredProvider()
        guard provider.isConfigured else {
            throw AIProviderError.notConfigured("当前提供商未完成配置，请先在 AI 设置中检查。")
        }

        let (storedConversation, revision) = try await conversationStore.loadConversationForCompaction(id: id)
        var workingConversation = storedConversation
        workingConversation.messages = await Self.normalizedConversationMessagesAsync(
            workingConversation.messages
        )
        try Task.checkCancellation()
        workingConversation.provider = provider.providerType
        workingConversation.model = provider.currentModel

        let promptSeed = workingConversation.lastUserBodyText ?? workingConversation.title
        let systemPrompt = await makeSystemPrompt(
            for: promptSeed,
            providerType: provider.providerType
        )
        try Task.checkCancellation()

        guard let result = try await AICompactService.shared.compactConversation(
            workingConversation,
            systemPrompt: systemPrompt,
            provider: provider
        ) else {
            return nil
        }

        workingConversation.appendCompactBoundary(result.boundary)
        try validateBeforeSave()
        try await conversationStore.saveConversation(workingConversation, replacing: revision)
        return workingConversation
    }

    func estimateContextUsageSnapshot(for conversation: AIConversation?) async -> ContextUsageSnapshot {
        let provider = configuredProvider()
        var workingConversation = conversation
            ?? AIConversation(
                provider: provider.providerType,
                model: provider.currentModel,
                messages: []
            )

        workingConversation.provider = provider.providerType
        workingConversation.model = provider.currentModel

        let emptySnapshot = ContextUsageSnapshot(
            estimatedTokens: 0,
            contextWindowSize: provider.contextWindowSize
        )
        guard !workingConversation.messages.isEmpty, !Task.isCancelled else { return emptySnapshot }

        let promptSeed = workingConversation.lastUserBodyText ?? ""
        let systemPrompt = await makeSystemPrompt(for: promptSeed, providerType: provider.providerType)
        guard !Task.isCancelled else { return emptySnapshot }
        let outboundMessages = AICompactService.shared.buildOutboundMessages(
            for: workingConversation,
            systemPrompt: systemPrompt
        )
        let totalEstimatedTokens = await AITokenEstimator.estimateContextTokens(for: outboundMessages)
        guard !Task.isCancelled else { return emptySnapshot }

        return ContextUsageSnapshot(
            estimatedTokens: totalEstimatedTokens,
            contextWindowSize: provider.contextWindowSize
        )
    }

    func sendUserMessage(
        text: String,
        attachment: AIMessageAttachment? = nil,
        in conversation: AIConversation?,
        approvalHandler: (@Sendable (AIToolCall) async -> Bool)? = nil
    ) async throws -> (conversation: AIConversation, stream: AsyncThrowingStream<AIStreamEvent, Error>) {
        try await sendUserMessage(
            text: text,
            attachments: attachment.map { [$0] } ?? [],
            in: conversation,
            approvalHandler: approvalHandler
        )
    }

    func sendUserMessage(
        text: String,
        attachments: [AIMessageAttachment],
        in conversation: AIConversation?,
        approvalHandler: (@Sendable (AIToolCall) async -> Bool)? = nil
    ) async throws -> (conversation: AIConversation, stream: AsyncThrowingStream<AIStreamEvent, Error>) {
        try Task.checkCancellation()
        let provider = configuredProvider()
        guard provider.isConfigured else {
            throw AIProviderError.notConfigured("当前提供商未完成配置，请先在 AI 设置中检查。")
        }

        var conversation = conversation
            ?? AIConversation(
                provider: provider.providerType,
                model: provider.currentModel,
                messages: []
            )
        conversation.messages = await Self.normalizedConversationMessagesAsync(conversation.messages)
        try Task.checkCancellation()

        let userMessage = AIMessage.user(text: text, attachments: attachments)
        conversation.provider = provider.providerType
        conversation.model = provider.currentModel
        conversation.append(userMessage)
        try await conversationStore.saveConversation(conversation)

        try Task.checkCancellation()
        let systemPromptParts = await makeSystemPromptParts(for: text, providerType: provider.providerType)
        let finalSystemPrompt = Self.systemPrompt(systemPromptParts)
        try Task.checkCancellation()

        let memoryTurnID = UUID()
        let executionContext = AIToolExecutionContext.chatContext(
            conversationID: conversation.id,
            memoryTurnID: memoryTurnID,
            approvalHandler: approvalHandler
        )
        let providerExecutionContext = AIToolExecutionContext.chatContext(approvalHandler: approvalHandler)

        let streamID = UUID()
        let wrappedStream = AsyncThrowingStream<AIStreamEvent, Error> { continuation in
            let seedConversation = conversation
            let provider = provider
            let finalSystemPrompt = finalSystemPrompt

            let streamTask = Task(priority: .userInitiated) {
                defer { self.clearActiveRequestIfCurrent(streamID) }
                var workingConversation = seedConversation
                var assistantText = ""
                var collectedToolCalls: [AIToolCall] = []
                var collectedToolMessages: [AIMessage] = []

                do {
                    try Task.checkCancellation()
                    await self.memoryService.beginTurn(memoryTurnID)
                    await AIContextNoteService.shared.beginTurn(memoryTurnID)
                    defer {
                        Task.detached(priority: .utility) {
                            await AIMemoryService.shared.endTurn(memoryTurnID)
                            await AIContextNoteService.shared.endTurn(memoryTurnID)
                        }
                    }
                    try Task.checkCancellation()
                    let prepared = try await self.prepareOutboundMessages(
                        for: workingConversation,
                        systemPrompt: finalSystemPrompt,
                        provider: provider,
                        continuation: continuation
                    )
                    try Task.checkCancellation()
                    workingConversation = prepared.conversation

                    let baseStream = try await self.toolService.withExecutionContext(providerExecutionContext) {
                        try Task.checkCancellation()
                        return provider.sendMessage(
                            messages: prepared.outboundMessages,
                            tools: self.defaultTools(),
                            stream: true,
                            context: AIProviderCallContext(
                                codexSessionID: workingConversation.id,
                                conversationID: workingConversation.id,
                                standingInstructions: systemPromptParts.standing,
                                turnContext: systemPromptParts.turnContext
                            )
                        )
                    }

                    for try await event in baseStream {
                        if Task.isCancelled {
                            throw AIProviderError.cancelled
                        }

                        switch event {
                        case .textDelta(let delta):
                            assistantText.append(contentsOf: delta)
                            continuation.yield(.textDelta(delta))
                            await Task.yield()

                        case .toolCall(let call):
                            if call.result != nil || call.approved != nil {
                                collectedToolCalls.append(call)
                                if let outputText = Self.toolResultText(from: call) {
                                    collectedToolMessages.append(
                                        AIMessage.tool(toolCallId: call.id, text: outputText)
                                    )
                                }
                                continuation.yield(.toolCall(call))
                                await Task.yield()
                            } else {
                                continuation.yield(.toolCall(call))
                                await Task.yield()

                                let execution = try await self.toolService.withExecutionContext(executionContext) {
                                    try Task.checkCancellation()
                                    return await self.toolService.execute(call)
                                }
                                try Task.checkCancellation()
                                collectedToolCalls.append(execution.toolCall)
                                collectedToolMessages.append(
                                    AIMessage.tool(toolCallId: execution.toolCall.id, text: execution.outputText)
                                )
                                continuation.yield(.toolCall(execution.toolCall))
                                await Task.yield()
                            }

                        case .done(let doneMessage):
                            var finalMessage = doneMessage
                            let visibleAssistantText = AIHiddenTagFilter.strip(assistantText)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            finalMessage.content.text = visibleAssistantText.isEmpty
                                ? AIHiddenTagFilter.strip(finalMessage.content.text)
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                : visibleAssistantText
                            if !collectedToolCalls.isEmpty {
                                finalMessage.content.toolCalls = collectedToolCalls
                            }

                            var updatedConversation = workingConversation
                            if collectedToolCalls.isEmpty {
                                updatedConversation.messages.append(finalMessage)
                            } else {
                                var toolDispatchMessage = AIMessage.assistant(text: "", format: finalMessage.content.format ?? .markdown)
                                toolDispatchMessage.content.toolCalls = collectedToolCalls
                                updatedConversation.messages.append(toolDispatchMessage)
                                if !collectedToolMessages.isEmpty {
                                    updatedConversation.messages.append(contentsOf: collectedToolMessages)
                                }

                                var visibleAssistantMessage = finalMessage
                                visibleAssistantMessage.content.toolCalls = nil
                                updatedConversation.messages.append(visibleAssistantMessage)
                            }
                            updatedConversation.updatedAt = Date()
                            try await self.conversationStore.saveConversation(updatedConversation)
                            continuation.yield(.conversationUpdated(updatedConversation))
                            continuation.yield(.done(finalMessage))
                            continuation.finish()

                        case .error(let error):
                            continuation.yield(.error(error))
                            await Task.yield()
                        case .conversationUpdated, .compacting, .compactCompleted:
                            continue
                        }
                    }
                    continuation.finish(throwing: Task.isCancelled ? AIProviderError.cancelled : nil)
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? AIProviderError.cancelled : error)
                }
            }

            self.activeStreamTask?.cancel()
            self.activeStreamID = streamID
            self.activeStreamTask = streamTask
            continuation.onTermination = { termination in
                if case .cancelled = termination { streamTask.cancel() }
            }
        }

        return (conversation, wrappedStream)
    }

    private func prepareOutboundMessages(
        for conversation: AIConversation,
        systemPrompt: String,
        provider: AIProviderProtocol,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> (conversation: AIConversation, outboundMessages: [AIMessage]) {
        let compactService = AICompactService.shared
        let originalOutboundMessages = compactService.buildOutboundMessages(
            for: conversation,
            systemPrompt: systemPrompt
        )
        // A provider that keeps the conversation itself compacts it too.
        guard !provider.managesOwnContext else {
            return (conversation, originalOutboundMessages)
        }
        let estimatedTokens = await AITokenEstimator.estimateContextTokens(for: originalOutboundMessages)
        try Task.checkCancellation()

        guard compactService.shouldCompact(estimatedTokens: estimatedTokens, provider: provider) else {
            return (conversation, originalOutboundMessages)
        }

        var currentConversation = conversation
        let maxAttempts = 2
        var attempt = 1

        while attempt <= maxAttempts {
            try Task.checkCancellation()
            continuation.yield(.compacting(attempt: attempt))
            do {
                guard let result = try await compactService.compactConversation(
                    currentConversation,
                    systemPrompt: systemPrompt,
                    provider: provider
                ) else {
                    continuation.yield(.compacting(attempt: 0))
                    return (currentConversation, originalOutboundMessages)
                }

                try Task.checkCancellation()
                currentConversation.appendCompactBoundary(result.boundary)
                try await conversationStore.saveConversation(currentConversation)
                continuation.yield(.conversationUpdated(currentConversation))
                continuation.yield(.compactCompleted(result.boundary))
                return (currentConversation, result.outboundMessages)
            } catch AIProviderError.cancelled {
                throw AIProviderError.cancelled
            } catch is CancellationError {
                throw AIProviderError.cancelled
            } catch {
                try Task.checkCancellation()
                attempt += 1
            }
        }

        continuation.yield(.compacting(attempt: 0))
        return (currentConversation, originalOutboundMessages)
    }

    func cancelCurrentRequest() {
        activeStreamTask?.cancel()
        activeStreamTask = nil
        activeStreamID = nil
    }

    private func clearActiveRequestIfCurrent(_ streamID: UUID) {
        guard activeStreamID == streamID else { return }
        activeStreamTask = nil
        activeStreamID = nil
    }

    #if DEBUG
    func setProviderForTesting(_ provider: AIProviderProtocol, for type: AIProviderType) {
        cancelCurrentRequest()
        if type == .ollama { cachedLocalAIClient = AIProviderConfiguration.fromUserDefaults().localAIClient }
        providerCache[type] = provider
    }

    func resetProvidersForTesting() {
        cancelCurrentRequest()
        providerCache.removeAll()
    }
    #endif

    private func configuredProvider() -> AIProviderProtocol {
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
