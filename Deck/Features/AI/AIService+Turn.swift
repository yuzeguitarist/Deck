// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        try await whileStarting(conversation?.id) { [self] in
            try await start(text: text, attachments: attachments, in: conversation, options: options, approvalHandler: approvalHandler)
        }
    }

    private func start(
        text: String,
        attachments: [AIMessageAttachment],
        in conversation: AIConversation?,
        options: AITurnOptions,
        approvalHandler: AIToolApprovalHandler?
    ) async throws -> (conversation: AIConversation, stream: AsyncThrowingStream<AIStreamEvent, Error>) {
        try Task.checkCancellation()
        let choice = options.choice ?? AIProviderConfiguration.fromUserDefaults().selectedChoice
        let provider = provider(for: choice.provider)
        return try await AIModelOverride.$current.withValue(choice) {
            guard provider.isConfigured else {
                throw AIProviderError.notConfigured(NSLocalizedString("未连接 AI 账户。请在 AI 设置中添加账户。", comment: "Smart Rule error: provider not configured"))
            }

            var conversation = conversation ?? AIConversation(provider: choice.provider, model: provider.currentModel)
            conversation.messages = await Self.normalizedConversationMessagesAsync(conversation.messages)
            try Task.checkCancellation()
            conversation.provider = choice.provider
            conversation.model = provider.currentModel
            var message = AIMessage.user(text: text, attachments: attachments)
            message.content.context = await messageContext(in: conversation)
            conversation.append(message)
            conversation = try await conversationStore.saveConversation(conversation)
            conversation.releasePictures()

            var prompt = await makeSystemPromptParts(for: choice.provider)
            if let instructions = options.instructions?.trimmingCharacters(in: .whitespacesAndNewlines), !instructions.isEmpty {
                prompt.standing += "\n\n<instructions_for_this_chat>\n\(instructions)\n</instructions_for_this_chat>"
            }
            // The message is saved, so the start goes on: stopping now ends the answer as soon as it begins.
            let stream = answer(conversation, prompt: prompt, provider: provider, options: options, approvalHandler: approvalHandler)
            if Task.isCancelled { _ = cancelAnswer(in: conversation.id) }
            return (conversation, stream)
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
        var toolContext = AIToolExecutionContext.chatContext(
            permissions: options.permissions ?? DeckUserDefaults.aiPermissionMode,
            conversationID: conversation.id,
            memoryTurnID: turnID,
            approvalHandler: approvalHandler
        )
        toolContext.asksEveryTime = options.asksEveryTime
        toolContext.tools = options.tools
        toolContext.folders = conversation.folders
        toolContext.history = conversation.messages
        return AsyncThrowingStream { continuation in
            let reply = Diagnostics.begin(.aiReply)
            let scripts = AIRunningScripts()
            toolContext.progress = { scripts.note($0) }
            let toolContext = toolContext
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
                    let turn = Turn(prompt: prompt, provider: provider, tools: self.tools(options.tools, for: provider, in: conversation), toolContext: toolContext)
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
                    reply?.finish()
                } catch {
                    let wasCancelled = Task.isCancelled
                    if wasCancelled || error is CancellationError {
                        reply?.finish(.cancelled)
                    } else {
                        switch error {
                        case AIProviderError.cancelled: reply?.finish(.cancelled)
                        case AIProviderError.network: reply?.finish(.networkFailed)
                        case AIProviderError.invalidResponse, AIProviderError.incomplete: reply?.finish(.invalidResponse)
                        default: reply?.finish(.failed)
                        }
                    }
                    if !wasCancelled, case AIProviderError.invalidResponse(let reason) = error {
                        await log.error("AI service: invalid provider response (length=\(reason.count))")
                    }
                    for script in scripts.stopped(except: draft.callIDs) {
                        draft.add(script, output: script.resultText)
                        continuation.yield(.toolCall(script))
                    }
                    // Saving must outlive the cancelled task. A newer answer in the chat has its own copy.
                    if self.isAnswer(id, in: conversation.id), let partial = draft.interrupted(),
                       let saved = await Task.detached(operation: { try? await self.conversationStore.saveConversation(partial) }).value {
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
                draft.write(delta)
                continuation.yield(.textDelta(delta))
            case .toolRound:
                draft.beginRound()
            case .toolCall(let call) where call.result != nil || call.approved != nil:
                draft.add(call, output: call.resultText)
                continuation.yield(.toolCall(call))
            case .toolCall(let call):
                continuation.yield(.toolCall(call))
                let context = turn.toolContext.reporting { continuation.yield(.toolProgress($0)) }
                let execution = try await toolService.withExecutionContext(context) {
                    try Task.checkCancellation()
                    return await toolService.execute(call)
                }
                draft.add(execution.toolCall, output: execution.outputText)
                try Task.checkCancellation()
                continuation.yield(.toolCall(execution.toolCall))
            case .done(let message):
                let (completed, final) = draft.finished(with: message)
                let saved = try await conversationStore.saveConversation(completed)
                continuation.yield(.conversationUpdated(saved))
                continuation.yield(.done(final))
                continuation.finish()
                isComplete = true
            case .toolProgress(let call):
                continuation.yield(.toolProgress(call))
            case .error, .conversationUpdated, .compacting, .compactCompleted:
                continue // An error also ends the stream.
            }
            await Task.yield()
        }
        // The loop also ends when the task is cancelled, as if there were nothing more to come.
        guard isComplete else { throw AIProviderError.incomplete }
    }
}

/// What an answer has produced so far, as it is saved: what was said, the tools called after that and
/// what they returned, and so on. A service that is sent the chat again finds it as it was.
private struct AIAnswerDraft {
    var conversation: AIConversation
    private var messages: [AIMessage] = []
    /// Text of the current round that is not saved yet.
    private var text = ""
    /// The current or most recent round of tool calls.
    private var calls: [AIToolCall] = []
    private var results: [AIMessage] = []

    init(conversation: AIConversation) {
        self.conversation = conversation
    }

    var isEmpty: Bool {
        messages.isEmpty && text.isEmpty && calls.isEmpty
    }

    var callIDs: Set<String> {
        Set((messages.flatMap { $0.content.toolCalls ?? [] } + calls).map(\.id))
    }

    mutating func write(_ delta: String) {
        endRound()
        text += delta
    }

    mutating func beginRound() {
        endRound()
        endText()
    }

    mutating func add(_ call: AIToolCall, output: String?) {
        endText()
        calls.append(call)
        if let output { results.append(.tool(toolCallId: call.id, text: output)) }
    }

    private mutating func endText() {
        let said = AIHiddenTagFilter.strip(text)
        if !Self.trimmed(said).isEmpty { messages.append(.assistant(text: said)) }
        text = ""
    }

    private mutating func endRound() {
        guard !calls.isEmpty else { return }
        // Tool calls are a message of their own, followed by their results, as providers want them.
        messages.append(.assistant(text: "", toolCalls: calls))
        messages += results
        (calls, results) = ([], [])
    }

    /// The conversation with the finished answer, and the whole answer as the person sees it.
    func finished(with message: AIMessage) -> (conversation: AIConversation, message: AIMessage) {
        var draft = self
        let last = Self.trimmed(AIHiddenTagFilter.strip(text))
        draft.endRound()
        let calls = draft.messages.flatMap { $0.content.toolCalls ?? [] }
        let said = (draft.messages.filter { $0.role == .assistant }.map { Self.trimmed($0.content.text) } + [last]).filter { !$0.isEmpty }
        var whole = message
        whole.content.text = said.isEmpty ? Self.trimmed(AIHiddenTagFilter.strip(message.content.text)) : said.joined(separator: "\n\n")
        whole.content.toolCalls = calls.isEmpty ? nil : calls
        var end = message
        end.content.text = said.isEmpty ? whole.content.text : last
        end.content.toolCalls = nil
        return (saved(draft.messages + (end.content.text.isEmpty ? [] : [end])), whole)
    }

    /// The conversation with the part of the answer that was written; nil when there is none.
    func interrupted() -> AIConversation? {
        var draft = self
        draft.endRound()
        draft.endText()
        guard let last = draft.messages.lastIndex(where: { $0.role == .assistant }) else { return nil }
        draft.messages[last].content.text = Self.trimmed(draft.messages[last].content.text)
        draft.messages[last].content.interrupted = true
        return saved(draft.messages)
    }

    private func saved(_ messages: [AIMessage]) -> AIConversation {
        var result = conversation
        // A chat without words of the person is named now.
        for message in messages { result.append(message) }
        result.updatedAt = Date()
        return result
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
