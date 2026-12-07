// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// One turn of a chat: the person's message, the model's answer with the tools it used, and saving
// both. An answer that is stopped or fails halfway is saved as far as it got.

import Foundation

extension AIService {
    /// Answers `text` in `conversation`; nil starts a new one. Returns the conversation with the
    /// message in it, and the answer as it is written.
    func sendUserMessage(
        text: String,
        attachments: [AIMessageAttachment] = [],
        in conversation: AIConversation?,
        options: AITurnOptions = AITurnOptions(),
        approvalHandler: AIToolApprovalHandler? = nil
    ) async throws -> (conversation: AIConversation, stream: AsyncThrowingStream<AIStreamEvent, Error>) {
        try Task.checkCancellation()
        let choice = options.choice ?? AIProviderConfiguration.fromUserDefaults().selectedChoice
        let provider = provider(for: choice.provider)
        return try await AIModelOverride.$current.withValue(choice) {
            guard provider.isConfigured else {
                throw AIProviderError.notConfigured(NSLocalizedString("当前提供商未完成配置，请先在 AI 设置中检查。", comment: "Smart Rule error: provider not configured"))
            }

            var conversation = conversation ?? AIConversation(provider: choice.provider, model: provider.currentModel)
            conversation.messages = await Self.normalizedConversationMessagesAsync(conversation.messages)
            try Task.checkCancellation()
            conversation.provider = choice.provider
            conversation.model = provider.currentModel
            conversation.append(AIMessage.user(text: text, attachments: attachments))
            try await conversationStore.saveConversation(conversation)
            conversation.releasePictures()

            var prompt = await makeSystemPromptParts(for: choice.provider)
            if let instructions = options.instructions?.trimmingCharacters(in: .whitespacesAndNewlines), !instructions.isEmpty {
                prompt.standing += "\n\n<instructions_for_this_chat>\n\(instructions)\n</instructions_for_this_chat>"
            }
            try Task.checkCancellation()
            return (conversation, answer(conversation, prompt: prompt, provider: provider, options: options, approvalHandler: approvalHandler))
        }
    }

    /// Stops the answer being written in the chat and returns the chat as it was saved, the part
    /// already written included.
    @discardableResult
    func stopAnswer(in conversation: UUID) async -> AIConversation? {
        await cancelAnswer(in: conversation)?.value
        return try? await loadConversation(id: conversation)
    }

    private func answer(
        _ conversation: AIConversation,
        prompt: (standing: String, turnContext: String),
        provider: AIProviderProtocol,
        options: AITurnOptions,
        approvalHandler: AIToolApprovalHandler?
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let id = UUID()
        let turnID = UUID()
        let toolContext = AIToolExecutionContext.chatContext(
            permissions: options.permissions ?? DeckUserDefaults.aiPermissionMode,
            conversationID: conversation.id,
            memoryTurnID: turnID,
            approvalHandler: approvalHandler
        )
        return AsyncThrowingStream { continuation in
            let task = Task(priority: .userInitiated) {
                defer { self.endAnswer(in: conversation.id, id: id) }
                var draft = AIAnswerDraft(conversation: conversation)
                do {
                    try Task.checkCancellation()
                    await self.memoryService.beginTurn(turnID)
                    await AIContextNoteService.shared.beginTurn(turnID)
                    defer {
                        Task.detached(priority: .utility) {
                            await AIMemoryService.shared.endTurn(turnID)
                            await AIContextNoteService.shared.endTurn(turnID)
                        }
                    }
                    let turn = Turn(prompt: prompt, provider: provider, tools: self.defaultTools(options.tools), toolContext: toolContext)
                    do {
                        try await self.write(&draft, turn: turn, window: nil, continuation: continuation)
                    } catch where draft.isEmpty && self.learnsBlindness(from: error, in: draft.conversation, of: provider) {
                        // The model gets the text in the pictures instead.
                        try await self.write(&draft, turn: turn, window: nil, continuation: continuation)
                    } catch let error as AIProviderError {
                        // The model reads less than it is known for. The chat is shortened to that and sent again.
                        let (type, model) = (provider.providerType, provider.currentModel)
                        guard draft.isEmpty, !provider.managesOwnContext, let window = error.window(assumed: provider.contextWindowSize) else { throw error }
                        AIModelLimits.learn(window: window, of: type, model: model)
                        try await self.write(&draft, turn: turn, window: window, continuation: continuation)
                    }
                } catch {
                    let wasCancelled = Task.isCancelled
                    // Saving must outlive the cancelled task. A newer answer in the chat has its own copy.
                    if self.isAnswer(id, in: conversation.id), let saved = draft.interrupted() {
                        await Task.detached { try? await self.conversationStore.saveConversation(saved) }.value
                        continuation.yield(.conversationUpdated(saved))
                    }
                    continuation.finish(throwing: wasCancelled ? AIProviderError.cancelled : error)
                }
            }
            self.beginAnswer(in: conversation.id, id: id, task: task)
            continuation.onTermination = { termination in
                if case .cancelled = termination { task.cancel() }
            }
        }
    }

    /// What an answer is written with.
    private struct Turn {
        let prompt: (standing: String, turnContext: String)
        let provider: AIProviderProtocol
        let tools: [AIToolDefinition]
        let toolContext: AIToolExecutionContext
    }

    /// Has the model answer, and saves the chat with the finished answer.
    private func write(
        _ draft: inout AIAnswerDraft, turn: Turn, window: Int?, continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws {
        let prepared = try await prepare(
            draft.conversation, prompt: turn.prompt, provider: turn.provider, tools: turn.tools, window: window, continuation: continuation)
        draft.conversation = prepared.conversation
        let chat = draft.conversation.id
        let events = try await toolService.withExecutionContext(turn.toolContext) {
            try Task.checkCancellation()
            return turn.provider.sendMessage(
                messages: prepared.messages, tools: turn.tools, stream: true,
                context: AIProviderCallContext(
                    codexSessionID: chat, conversationID: chat,
                    standingInstructions: turn.prompt.standing, turnContext: turn.prompt.turnContext))
        }
        var isComplete = false
        for try await event in events {
            guard !Task.isCancelled else { throw AIProviderError.cancelled }
            switch event {
            case .textDelta(let delta):
                draft.text += delta
                continuation.yield(.textDelta(delta))
            case .toolCall(let call) where call.result != nil || call.approved != nil:
                draft.add(call, output: Self.toolResultText(from: call))
                continuation.yield(.toolCall(call))
            case .toolCall(let call):
                continuation.yield(.toolCall(call))
                let execution = try await toolService.withExecutionContext(turn.toolContext) {
                    try Task.checkCancellation()
                    return await toolService.execute(call)
                }
                draft.add(execution.toolCall, output: execution.outputText)
                try Task.checkCancellation()
                continuation.yield(.toolCall(execution.toolCall))
            case .done(let message):
                let (saved, final) = draft.finished(with: message)
                try await conversationStore.saveConversation(saved)
                continuation.yield(.conversationUpdated(saved))
                continuation.yield(.done(final))
                continuation.finish()
                isComplete = true
            case .error, .conversationUpdated, .compacting, .compactCompleted:
                continue // An error also ends the stream.
            }
            await Task.yield()
        }
        // The loop also ends when the task is cancelled, as if there were nothing more to come.
        guard isComplete else { throw AIProviderError.incomplete }
    }
}

/// What an answer has produced so far.
private struct AIAnswerDraft {
    var conversation: AIConversation
    var text = ""
    private var toolCalls: [AIToolCall] = []
    private var toolMessages: [AIMessage] = []

    init(conversation: AIConversation) {
        self.conversation = conversation
    }

    var isEmpty: Bool {
        text.isEmpty && toolCalls.isEmpty
    }

    mutating func add(_ call: AIToolCall, output: String?) {
        toolCalls.append(call)
        if let output {
            toolMessages.append(AIMessage.tool(toolCallId: call.id, text: output))
        }
    }

    /// The conversation with the finished answer, and the answer as the person sees it.
    func finished(with message: AIMessage) -> (conversation: AIConversation, message: AIMessage) {
        var final = message
        let streamed = Self.visible(text)
        final.content.text = streamed.isEmpty ? Self.visible(message.content.text) : streamed
        final.content.toolCalls = nil
        let saved = ending(with: final)
        if !toolCalls.isEmpty { final.content.toolCalls = toolCalls }
        return (saved, final)
    }

    /// The conversation with the part of the answer that was written; nil when there is none.
    func interrupted() -> AIConversation? {
        let streamed = Self.visible(text)
        guard !streamed.isEmpty else { return toolCalls.isEmpty ? nil : ending(with: nil) }
        var message = AIMessage.assistant(text: streamed)
        message.content.interrupted = true
        return ending(with: message)
    }

    private func ending(with message: AIMessage?) -> AIConversation {
        var result = conversation
        if !toolCalls.isEmpty {
            // Tool calls are a message of their own, followed by their results, as providers want them.
            result.messages.append(AIMessage.assistant(text: "", toolCalls: toolCalls))
            result.messages.append(contentsOf: toolMessages)
        }
        // A chat without words of the person is named now.
        if let message { result.append(message) }
        result.updatedAt = Date()
        return result
    }

    private static func visible(_ text: String) -> String {
        AIHiddenTagFilter.strip(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
